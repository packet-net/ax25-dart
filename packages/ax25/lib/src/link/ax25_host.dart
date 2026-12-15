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
import 'link_tuner.dart';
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
    for (final state in modem.snapshot()) {
      if (!state.address.isEveryone && state.address.key == link._remoteAddressKey) {
        link._onLinkState(state);
      }
    }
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
        final remoteKey = outstanding.link._remoteAddressKey;
        for (final link in List<Ax25Link>.of(_activeLinks)) {
          if (!identical(link, outstanding.link) && link._remoteAddressKey == remoteKey) {
            link._onPeerTransmitted(event);
          }
        }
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
        for (final link in List<Ax25Link>.of(_activeLinks)) {
          link._flushAckOnBurstFinished();
        }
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
      final frame = transient.context.isExtended ? (extended ?? normal!) : (normal ?? extended!);
      transient._onInboundFrame(frame);
      transient.dispose();
      return;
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
    _plainLink = !_host.modem.capabilities.adaptive;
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
      onLmSeizeRequest: _scheduleLmSeizeRequest,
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
      freezeT1V: _plainLink,
      initialT2Ms: options.t2.inMilliseconds,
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
  Duration? _perBurstT1;
  int _bracketHoldCount = 0;
  bool _plainLink = false;
  bool _disposed = false;

  String get state => _driver.state;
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
    _inner.cancel('T2');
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
    if (signal.type == DataLinkSignalType.connectConfirm || signal.type == DataLinkSignalType.connectIndication) {
      // Retune after the connect transition from the newest link state
      // (packet.net#1009, pdn-soundmodem#1056).
      _applyTuning(context.linkState);
    } else if (signal.type == DataLinkSignalType.disconnectConfirm ||
        signal.type == DataLinkSignalType.disconnectIndication) {
      _perBurstT1 = null;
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

  bool _scheduleLmSeizeRequest() {
    if (context.t2Ms <= 0) return true;
    if (!isRunning('T2')) {
      arm('T2', Duration(milliseconds: context.t2Ms.round()), () {
        if (!_disposed) _driver.postEvent(const SdlEvent(Ax25Event.lmSeizeConfirm));
      });
    }
    return false;
  }

  void _flushAckOnBurstFinished() {
    if (_disposed || !isRunning('T2')) return;
    cancel('T2');
    _driver.postEvent(const SdlEvent(Ax25Event.lmSeizeConfirm));
  }

  void _onTransmitted(int tag, TransmittedEvent event) {
    if (_disposed) return;
    if (!_plainLink) _applyT1FromBurst(event);
    if (_inFlightTag == tag) _inFlightTag = null;
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    }
    _driver.kick();
  }

  void _onPeerTransmitted(TransmittedEvent event) {
    if (_disposed || _plainLink) return;
    _applyT1FromBurst(event);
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
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    } else if (!_host._isOutstanding(pending.tag!)) {
      _pendingT1 = null;
      _lastSentTag = null;
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    }
  }

  void _onDropped(int tag, DropReason reason) {
    if (_disposed) return;
    if (_inFlightTag == tag) _inFlightTag = null;
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    }
    _driver.kick();
  }

  void _onLinkState(LinkStateEvent event) {
    if (_disposed) return;
    context.linkState = event;
    if (event.knowledge == LinkKnowledge.configured) _plainLink = true;
    _applyTuning(event);
  }

  void _applyTuning(LinkStateEvent? state) {
    final modulusClamp = modulusOf(context) - 1;
    if (_plainLink) {
      context.k = options.k > modulusClamp ? modulusClamp : options.k;
      context.t1vMs = options.t1.inMilliseconds.toDouble();
      context.srtMs = context.t1vMs / 2;
      return;
    }
    final tuning = LinkTuner.compute(
      state == null ? LinkView.firstContact : LinkView.fromLinkState(state),
    );
    var timer = tuning.t1v;
    final perBurst = _perBurstT1;
    if (perBurst != null && perBurst > timer) timer = perBurst;
    context.k = tuning.k > modulusClamp ? modulusClamp : tuning.k;
    context.t1vMs = timer.inMicroseconds / 1000.0;
    context.srtMs = context.t1vMs / 2;
  }

  void _applyT1FromBurst(TransmittedEvent event) {
    final latest = context.linkState;
    if (latest == null ||
        !latest.located ||
        latest.rateBitsPerSecond == null ||
        latest.rateBitsPerSecond! <= 0 ||
        latest.recommendedRateBitsPerSecond == null ||
        latest.recommendedRateBitsPerSecond! <= 0 ||
        latest.replyWaitUpper == null ||
        latest.replyWaitUpper! <= Duration.zero) {
      return;
    }
    final replyWait = event.replyWaitUpper ?? latest.replyWaitUpper!;
    if (replyWait <= Duration.zero) return;
    final t1 = LinkTuner.timer(
      replyWait.inMicroseconds / 1000000.0,
      latest.recommendedRateBitsPerSecond!,
    );
    _perBurstT1 = t1;
    context.t1vMs = t1.inMicroseconds / 1000.0;
    context.srtMs = context.t1vMs / 2;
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

  // --- LinkTimerScheduler -------------------------------------------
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
