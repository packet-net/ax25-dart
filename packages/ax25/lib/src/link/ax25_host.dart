import 'dart:async';

import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';

import '../callsign.dart';
import '../frame.dart';
import '../pid.dart';
import '../xid.dart';
import 'context.dart';
import 'event.dart';
import 'frame_classifier.dart';
import 'management_data_link.dart';
import 'quirks.dart';
import 'sdl_driver.dart';
import 'signals.dart';
import 'subroutine_registry.dart';
import 'timer_scheduler.dart';
import 'transition_context.dart';

/// Options for a per-link data-link object.
final class Ax25LinkOptions {
  const Ax25LinkOptions({
    this.t1 = const Duration(seconds: 6),
    this.t2 = const Duration(seconds: 3),
    this.t3 = const Duration(seconds: 30),
    this.tm201 = const Duration(seconds: 3),
    this.n1 = 256,
    this.n2 = 10,
    this.k = 4,
    this.halfDuplex = true,
    this.acceptIncoming = true,
    this.segmenterReassembler = false,
    this.quirks = Ax25SessionQuirks.defaults,
  });

  /// Configured default T1, used when no modem advice supplies a seed.
  final Duration t1;
  final Duration t2;
  final Duration t3;
  final Duration tm201;
  final int n1;
  final int n2;
  final int k;
  final bool halfDuplex;
  final bool acceptIncoming;
  final bool segmenterReassembler;
  final Ax25SessionQuirks quirks;
}

/// A modem host plus its per-peer links.
///
/// The host calls [Modem.setIdentity] once at construction and owns the single
/// [Modem.events] subscription. It maps an AX.25 frame's next hop and source to
/// the modem's link addresses and gives each frame a unique tag.
final class Ax25Host {
  Ax25Host(
    this.modem, {
    required Callsign identity,
    required this.clock,
  }) : identity = identity {
    final result = modem.setIdentity(identity.toString());
    if (result == IdentityResult.invalid) {
      throw ArgumentError.value(identity.toString(), 'identity', 'Not a valid modem identity callsign');
    }
    if (result == IdentityResult.different) {
      throw StateError('The modem already has a different identity callsign');
    }
    _subscription = modem.events.listen(_onModemEvent);
  }

  final Modem modem;
  final Clock clock;
  final Callsign identity;

  late final StreamSubscription<ModemEvent> _subscription;
  final Map<String, Ax25Link> _links = <String, Ax25Link>{};
  final List<Ax25Link> _activeLinks = <Ax25Link>[];
  final Map<int, _OutstandingSend> _outstanding = <int, _OutstandingSend>{};
  int _nextTag = 1;
  bool _channelBusy = false;
  bool _disposed = false;

  /// Adds a per-link object for [remote]. If [local] is omitted the host's
  /// identity callsign is used.
  Ax25Link addLink(Callsign remote, {Callsign? local, Ax25LinkOptions options = const Ax25LinkOptions()}) {
    if (_disposed) throw StateError('The host is closed');
    final localCall = local ?? identity;
    final key = _linkKey(localCall, remote);
    final existing = _links[key];
    if (existing != null) return existing;
    final link = Ax25Link._(this, localCall, remote, options);
    _links[key] = link;
    _activeLinks.add(link);
    return link;
  }

  void _removeLink(Ax25Link link) {
    _links.remove(_linkKey(link.local, link.remote));
    _activeLinks.remove(link);
  }

  static String _linkKey(Callsign local, Callsign remote) => '$local|$remote';

  bool _isOutstanding(int tag) => _outstanding.containsKey(tag);

  void _sendFrameForLink(Ax25Link link, Ax25Frame frame) {
    if (_disposed) return;
    final tag = _nextTag++;
    link._lastSentTag = tag;
    link._onFrameSent(tag);
    final to = LinkAddress.fromAscii(frame.nextHop.toString());
    final from = LinkAddress.fromAscii(frame.source.callsign.toString());
    final SendAnswer answer;
    try {
      answer = modem.send(
        frame.toBytes(),
        to: to,
        from: from,
        protocol: 0,
        tag: tag,
        priority: frame.isExpeditedResponse ? SendPriority.expedited : SendPriority.ordinary,
      );
    } catch (_) {
      // A closed modem cannot take the frame. Treat it as dropped; T1 or
      // TM201 drives any retry.
      return;
    }
    if (answer is SendAccepted) {
      _outstanding[tag] = _OutstandingSend(link, frame);
      link._inFlightTag = tag;
    }
  }

  void _onModemEvent(ModemEvent event) {
    if (_disposed) return;
    switch (event) {
      case TransmittedEvent():
        final outstanding = _outstanding.remove(event.tag);
        if (outstanding == null) return;
        outstanding.link._onTransmitted(event.tag, event);
      case DroppedEvent():
        final outstanding = _outstanding.remove(event.tag);
        if (outstanding == null) return;
        outstanding.link._onDropped(event.tag, event.reason);
      case ReceivedEvent():
        _onReceived(event);
      case LinkStateEvent():
        if (event.address.isEveryone) return;
        final key = event.address.key;
        for (final link in List<Ax25Link>.of(_activeLinks)) {
          if (link._remoteAddressKey == key) {
            link._onLinkState(event);
          }
        }
      case ReceivingEvent():
        if (!modem.capabilities.receivingBracket) return;
        _forEachMatchingFrom(event.from, (link) => link._onBracketStart());
      case BurstFinishedEvent():
        if (!modem.capabilities.receivingBracket) return;
        _forEachMatchingFrom(event.from, (link) => link._onBracketEnd());
      case ChannelBusyEvent():
        if (!modem.capabilities.channelBusy) return;
        if (event.busy && !_channelBusy) {
          _channelBusy = true;
          for (final link in List<Ax25Link>.of(_activeLinks)) {
            link.suspendAll();
          }
        } else if (!event.busy && _channelBusy) {
          _channelBusy = false;
          for (final link in List<Ax25Link>.of(_activeLinks)) {
            link.resumeAll();
          }
        }
      case OverheardEvent():
      case PathReportEvent():
      case BurstNotDecodedEvent():
      case OccupancyEvent():
      case CongestionEvent():
      case ModemSentEvent():
      case IdentifiedEvent():
        return;
    }
  }

  void _forEachMatchingFrom(LinkAddress? from, void Function(Ax25Link link) action) {
    if (from == null || from.isEveryone) {
      for (final link in List<Ax25Link>.of(_activeLinks)) {
        action(link);
      }
      return;
    }
    final key = from.key;
    for (final link in List<Ax25Link>.of(_activeLinks)) {
      if (link._remoteAddressKey == key) action(link);
    }
  }

  void _onReceived(ReceivedEvent event) {
    final bytes = event.datagram;
    Ax25Frame? normal;
    Ax25Frame? extended;
    try {
      normal = decodeFrame(bytes);
    } catch (_) {
      normal = null;
    }
    try {
      extended = decodeFrame(bytes, extended: true);
    } catch (_) {
      extended = null;
    }
    if (normal == null && extended == null) return;
    final routing = normal ?? extended!;
    final local = routing.destination.callsign;
    final remote = routing.source.callsign;
    var link = _links[_linkKey(local, remote)];
    if (link == null) {
      if (local != identity) return;
      // No link has been added for this peer. Answer from Disconnected with
      // acceptIncoming false (a non-listening station).
      final transient = Ax25Link._(
        this,
        local,
        remote,
        const Ax25LinkOptions(acceptIncoming: false),
      );
      link = transient;
    }
    final frame = link.context.isExtended ? (extended ?? normal!) : (normal ?? extended!);
    link._onInboundFrame(frame);
  }

  /// Stops listening and cancels every link's timers. Does not close [modem].
  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription.cancel();
    for (final link in List<Ax25Link>.of(_activeLinks)) {
      link.dispose();
    }
    _activeLinks.clear();
    _links.clear();
    _outstanding.clear();
  }
}

final class _OutstandingSend {
  _OutstandingSend(this.link, this.frame);

  final Ax25Link link;
  final Ax25Frame frame;
}

final class _PendingT1 {
  _PendingT1(this.tag, this.onExpiry);

  final int? tag;
  final void Function() onExpiry;
}

/// One AX.25 data link over a shared [Ax25Host].
final class Ax25Link implements LinkTimerScheduler {
  Ax25Link._(this._host, this.local, this.remote, this.options) {
    _inner = ClockTimerScheduler(_host.clock);
    _remoteAddressKey = LinkAddress.fromAscii(remote.toString()).key;
    context = Ax25SessionContext(local: local, remote: remote, quirks: options.quirks);
    context.acceptIncoming = options.acceptIncoming;
    context.n1 = options.n1;
    context.n2 = options.n2;
    context.k = options.k;
    context.halfDuplex = options.halfDuplex;
    context.t2Ms = options.t2.inMilliseconds;
    context.srtMs = options.t1.inMilliseconds / 2;
    context.t1vMs = options.t1.inMilliseconds.toDouble();
    context.segmenterReassemblerEnabled = options.segmenterReassembler;
    context.rejectMode = RejectMode.implicit;

    final mdlHooks = SdlHooks(
      sendFrame: (frame) => _host._sendFrameForLink(this, frame),
      emitUpward: (_) {},
      emitMdlSignal: _onMdlSignal,
      onDispatchFinished: _onDispatchFinished,
    );
    // Construct the MDL driver using the link scheduler and frame sink.
    _mdl = ManagementDataLink(
      linkContext: context,
      scheduler: this,
      sendFrame: mdlHooks.sendFrame,
      onSignal: _onMdlSignal,
      onDispatchFinished: _onDispatchFinished,
      quirks: options.quirks,
      tm201: options.tm201,
    );

    final hooks = SdlHooks(
      sendFrame: (frame) => _host._sendFrameForLink(this, frame),
      emitUpward: _onUpwardSignal,
      emitMdlSignal: _onMdlSignal,
      onMdlNegotiateRequest: () => _mdl.negotiate(),
      onLmSeizeRequest: () => true,
      onDispatchFinished: _onDispatchFinished,
      onIdle: _onDriverIdle,
      canSendIFrame: () => _inFlightTag == null || _disposed,
    );
    _driver = SdlDriver(
      kind: SdlMachineKind.dataLink,
      context: context,
      statePages: dataLinkPages,
      initialState: 'Disconnected',
      scheduler: this,
      hooks: hooks,
      subroutines: DefaultSubroutineRegistry(pages: dataLinkSubroutinePages()),
      autoDrainIFrameQueue: true,
      t3: options.t3,
      tm201: options.tm201,
    );
  }

  final Ax25Host _host;
  final Callsign local;
  final Callsign remote;
  final Ax25LinkOptions options;

  late final ClockTimerScheduler _inner;
  late final int _remoteAddressKey;
  late final Ax25SessionContext context;
  late final ManagementDataLink _mdl;
  late final SdlDriver _driver;

  final StreamController<DataLinkSignal> _signals = StreamController<DataLinkSignal>.broadcast();
  final StreamController<MdlSignal> _mdlSignals = StreamController<MdlSignal>.broadcast();
  void Function(DataLinkSignal signal)? onSignal;
  void Function(MdlSignal signal)? onMdlSignal;

  int? _lastSentTag;
  int? _inFlightTag;
  _PendingT1? _pendingT1;
  Duration? _lastT1Seed;
  int _bracketHoldCount = 0;
  bool _disposed = false;

  String get state => _driver.state;
  Ax25SessionContext get contextOrNull => context;
  Stream<DataLinkSignal> get signals => _signals.stream;
  Stream<MdlSignal> get mdlSignals => _mdlSignals.stream;
  bool get isNegotiatingXid => _mdl.isNegotiating;

  void connect({bool? extended}) {
    if (_disposed) throw StateError('The link is disposed');
    if (state != 'Disconnected') {
      throw StateError('Cannot connect in state $state');
    }
    if (extended != null) {
      context.isExtended = extended;
      if (extended) {
        context.srejEnabled = true;
        context.implicitReject = false;
        context.rejectMode = RejectMode.selective;
      } else {
        context.srejEnabled = false;
        context.implicitReject = true;
        context.rejectMode = RejectMode.implicit;
      }
    }
    _driver.postEvent(const SdlEvent(Ax25Event.dlConnectRequest));
  }

  void disconnect() {
    if (_disposed) return;
    _driver.postEvent(const SdlEvent(Ax25Event.dlDisconnectRequest));
  }

  void sendData(List<int> data, {int pid = Ax25Pid.noLayer3}) {
    _driver.postEvent(SdlEvent.data(Ax25Event.dlDataRequest, data, pid: pid));
  }

  void sendUnitData(List<int> data, {int pid = Ax25Pid.noLayer3}) {
    _driver.postEvent(SdlEvent.data(Ax25Event.dlUnitDataRequest, data, pid: pid));
  }

  void flowOff() => _driver.postEvent(const SdlEvent(Ax25Event.dlFlowOffRequest));

  void flowOn() => _driver.postEvent(const SdlEvent(Ax25Event.dlFlowOnRequest));

  void postEvent(SdlEvent event) => _driver.postEvent(event);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _inner.cancel('T1');
    _inner.cancel('T3');
    _inner.cancel('TM201');
    _signals.close();
    _mdlSignals.close();
    _host._removeLink(this);
  }

  void _onInboundFrame(Ax25Frame frame) {
    if (_disposed) return;
    if (frame.type == Ax25FrameType.xid) {
      final XidParameters xid;
      try {
        xid = decodeXid(frame.info);
      } catch (_) {
        return;
      }
      if (frame.isCommand) {
        _mdl.onXidCommandReceived(frame, xid);
      } else {
        _mdl.onXidResponseReceived(frame, xid);
      }
      return;
    }
    if (frame.type == Ax25FrameType.frmr && _mdl.isNegotiating) {
      _mdl.onFrmrReceived(frame);
      return;
    }
    var event = classifyAx25Frame(frame);
    if (state == 'Disconnected') {
      event = reclassifyForDisconnected(event, frame);
    } else if (state == 'AwaitingRelease') {
      event = reclassifyForAwaitingRelease(event, frame);
    }
    _driver.postEvent(event);
  }

  void _onUpwardSignal(DataLinkSignal signal) {
    if (signal.type == DataLinkSignalType.errorIndication && signal.code == 'C_D') {
      // The table uses C_D for an unexpected UA in Disconnected; keep the
      // signal intact for callers and tests.
    }
    onSignal?.call(signal);
    if (!_signals.isClosed) _signals.add(signal);
  }

  void _onMdlSignal(MdlSignal signal) {
    onMdlSignal?.call(signal);
    if (!_mdlSignals.isClosed) _mdlSignals.add(signal);
  }

  void _onDispatchFinished() {
    _lastSentTag = null;
  }

  void _onTransmitted(int tag, TransmittedEvent event) {
    if (_disposed) return;
    final seed = _computeT1FromTransmitted(event);
    _lastT1Seed = seed;
    context.seededT1 = seed;
    if (_inFlightTag == tag) _inFlightTag = null;
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      _armInnerT1(seed, pending.onExpiry);
    }
    _driver.kick();
  }

  void _onFrameSent(int tag) {
    final pending = _pendingT1;
    if (pending != null && pending.tag == null) {
      _pendingT1 = _PendingT1(tag, pending.onExpiry);
    }
  }

  void _onDriverIdle() {
    final pending = _pendingT1;
    if (pending == null || _disposed) return;
    if (pending.tag == null) {
      _pendingT1 = null;
      _lastSentTag = null;
      final seed = _lastT1Seed ?? options.t1;
      _armInnerT1(seed, pending.onExpiry);
    } else if (!_host._isOutstanding(pending.tag!)) {
      _pendingT1 = null;
      _lastSentTag = null;
      final seed = _lastT1Seed ?? options.t1;
      _armInnerT1(seed, pending.onExpiry);
    }
  }

  void _onDropped(int tag, DropReason reason) {
    if (_disposed) return;
    if (_inFlightTag == tag) _inFlightTag = null;
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      final seed = _lastT1Seed ?? options.t1;
      _armInnerT1(seed, pending.onExpiry);
    }
    _driver.kick();
  }

  void _onLinkState(LinkStateEvent event) {
    if (_disposed) return;
    context.linkState = event;
    final seed = _seedFromLinkState(event);
    if (seed != null) {
      _lastT1Seed = seed;
      context.seededT1 = seed;
    }
    if (event.burstRoom != null && event.burstRoom! > 0) {
      final frameBytes = 2 * 7 + (context.isExtended ? 2 : 1) + 1 + context.n1;
      final fits = event.burstRoom! ~/ frameBytes;
      final bound = fits < 1 ? 1 : fits;
      if (context.k > bound) context.k = bound;
    }
  }

  void _onBracketStart() {
    _bracketHoldCount++;
    _inner.holdTimer('T1');
  }

  void _onBracketEnd() {
    if (_bracketHoldCount == 0) return;
    _bracketHoldCount--;
    _inner.releaseTimer('T1');
  }

  Duration _ackAirtime(double? rateBitsPerSecond) {
    if (rateBitsPerSecond == null || !rateBitsPerSecond.isFinite || rateBitsPerSecond <= 0) {
      return Duration.zero;
    }
    final octets = (2 * 7) + (context.isExtended ? 2 : 1) + 1;
    final micros = (octets * 8 * 1000000 / rateBitsPerSecond).round();
    return Duration(microseconds: micros);
  }

  Duration _computeT1FromTransmitted(TransmittedEvent event) {
    if (event.replyWaitUpper != null) {
      return event.replyWaitUpper! + _ackAirtime(event.rateBitsPerSecond);
    }
    final ls = context.linkState;
    if (ls != null && ls.located && !ls.gone && ls.replyWaitUpper != null) {
      final rate = ls.recommendedRateBitsPerSecond ?? ls.rateBitsPerSecond ?? event.rateBitsPerSecond;
      return ls.replyWaitUpper! + _ackAirtime(rate);
    }
    if (ls != null &&
        ls.knowledge != LinkKnowledge.configured &&
        event.airtime > Duration.zero &&
        event.rateBitsPerSecond > 0) {
      final two = event.airtime * 2;
      final ack = _ackAirtime(event.rateBitsPerSecond);
      return two > ack ? two : ack;
    }
    return options.t1;
  }

  Duration? _seedFromLinkState(LinkStateEvent event) {
    if (!event.located || event.gone) return null;
    final rate = event.recommendedRateBitsPerSecond ?? event.rateBitsPerSecond;
    if (event.replyWaitUpper != null) {
      return event.replyWaitUpper! + _ackAirtime(rate);
    }
    if (event.knowledge != LinkKnowledge.configured &&
        event.rateBitsPerSecond != null &&
        event.rateBitsPerSecond! > 0) {
      final bytes = context.n1 + 18;
      final airtime = Duration(microseconds: (bytes * 8 * 1000000 / event.rateBitsPerSecond!).round());
      final two = airtime * 2;
      final ack = _ackAirtime(rate);
      return two > ack ? two + ack : ack + two;
    }
    return options.t1;
  }

  // ─── LinkTimerScheduler ───────────────────────────────────────────
  @override
  void arm(String name, Duration duration, void Function() onExpiry) {
    if (_disposed) return;
    if (name == 'T1') {
      final tag = _lastSentTag;
      _inner.cancel('T1');
      if (tag != null) {
        _pendingT1 = _PendingT1(tag, onExpiry);
        return;
      }
      _pendingT1 = _PendingT1(null, onExpiry);
      return;
    }
    _inner.arm(name, duration, onExpiry);
  }

  void _armInnerT1(Duration duration, void Function() onExpiry) {
    _inner.arm('T1', duration, onExpiry);
    if (_bracketHoldCount > 0) {
      _inner.holdTimer('T1');
    }
  }

  @override
  void cancel(String name) {
    if (name == 'T1') {
      _pendingT1 = null;
      _inner.cancel('T1');
      return;
    }
    _inner.cancel(name);
  }

  @override
  bool isRunning(String name) {
    if (name == 'T1') {
      return _inner.isRunning('T1') || _pendingT1 != null;
    }
    return _inner.isRunning(name);
  }

  @override
  Duration timeRemaining(String name) => _inner.timeRemaining(name);

  @override
  void suspendAll() {
    if (_disposed) return;
    _inner.suspendAll();
  }

  @override
  void resumeAll() {
    if (_disposed) return;
    _inner.resumeAll();
  }

  @override
  void holdTimer(String name) {
    if (_disposed) return;
    _inner.holdTimer(name);
  }

  @override
  void releaseTimer(String name) {
    if (_disposed) return;
    _inner.releaseTimer(name);
  }
}
