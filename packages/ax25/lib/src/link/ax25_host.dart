import 'dart:async';
import 'dart:convert';

import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';

import '../callsign.dart';
import '../frame.dart';
import '../pid.dart';
import '../xid.dart';
import 'context.dart';
import 'event.dart';
import 'frame_classifier.dart';
import 'link_tuning.dart';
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
    this.tuningPolicy,
  });

  /// Configured T1 and the initial SRT/T1V seed when no tuning policy is
  /// selected.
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

  /// Optional link tuning policy. Null (the default) leaves the configured K
  /// and T1 alone and lets the tables' SRT smoothing and backoff run.
  final LinkTuningPolicy? tuningPolicy;

  /// Returns a copy with the named fields replaced.
  ///
  /// A non-null [tuningPolicy] replaces the policy; [clearTuningPolicy] set
  /// to true removes it.
  Ax25LinkOptions copyWith({
    Duration? t1,
    Duration? t2,
    Duration? t3,
    Duration? tm201,
    int? n1,
    int? n2,
    int? k,
    bool? halfDuplex,
    bool? acceptIncoming,
    bool? segmenterReassembler,
    Ax25SessionQuirks? quirks,
    LinkTuningPolicy? tuningPolicy,
    bool clearTuningPolicy = false,
  }) =>
      Ax25LinkOptions(
        t1: t1 ?? this.t1,
        t2: t2 ?? this.t2,
        t3: t3 ?? this.t3,
        tm201: tm201 ?? this.tm201,
        n1: n1 ?? this.n1,
        n2: n2 ?? this.n2,
        k: k ?? this.k,
        halfDuplex: halfDuplex ?? this.halfDuplex,
        acceptIncoming: acceptIncoming ?? this.acceptIncoming,
        segmenterReassembler: segmenterReassembler ?? this.segmenterReassembler,
        quirks: quirks ?? this.quirks,
        tuningPolicy: clearTuningPolicy ? null : (tuningPolicy ?? this.tuningPolicy),
      );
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
    Iterable<Callsign> localCallsigns = const <Callsign>[],
    this.onInboundFrame,
    this.onModemError,
    this.onModemClosed,
  }) : identity = identity {
    final result = modem.setIdentity(identity.toString());
    if (result == IdentityResult.invalid) {
      throw ArgumentError.value(identity.toString(), 'identity', 'Not a valid modem identity callsign');
    }
    if (result == IdentityResult.different) {
      throw StateError('The modem already has a different identity callsign');
    }
    _localCallsigns.add(identity);
    _localCallsigns.addAll(localCallsigns);
    _subscription = modem.events.listen(
      _onModemEvent,
      onError: (Object error, StackTrace stackTrace) => onModemError?.call(error, stackTrace),
      onDone: () => onModemClosed?.call(),
    );
  }

  /// Host-interface receive bracket bound: how long after a burst's stated
  /// end the host gives the burst to decode and deliver its frames before
  /// dropping the receive bracket. Ported from packet.net's
  /// OfdmFmAx25Transport.DecodeLimit.
  static const Duration decodeLimit = Duration(seconds: 15);

  final Modem modem;
  final Clock clock;
  final Callsign identity;

  /// Called for every decoded inbound frame before it is routed to a link.
  ///
  /// [local] is the frame's destination callsign and [remote] its source.
  /// A frame that arrives before the link it needs exists may use this hook
  /// to add the link synchronously with [addLink], in which case routing finds
  /// it afterwards.
  void Function(Callsign local, Callsign remote, Ax25Frame frame)? onInboundFrame;

  /// Called when the modem's event stream raises an error. The stream stays
  /// open; only its end closes the host.
  final void Function(Object error, StackTrace stackTrace)? onModemError;

  /// Called when the modem's event stream ends.
  final void Function()? onModemClosed;

  final Set<Callsign> _localCallsigns = <Callsign>{};
  late final StreamSubscription<ModemEvent> _subscription;
  final Map<String, Ax25Link> _links = <String, Ax25Link>{};
  final List<Ax25Link> _activeLinks = <Ax25Link>[];
  final Map<int, _OutstandingSend> _outstanding = <int, _OutstandingSend>{};
  final Map<String, _OutstandingSend> _outstandingByFrame = <String, _OutstandingSend>{};
  final Map<int, LinkAddress> _ordinaryTo = <int, LinkAddress>{};
  final Map<LinkAddress, int> _ordinaryAhead = <LinkAddress, int>{};
  int _nextTag = 1;
  bool _channelBusy = false;
  bool _disposed = false;

  // Host-interface receive brackets and their 15 s bound, ported from
  // packet.net's OfdmFmAx25Transport bracket tracking.
  final List<_OpenBracket> _openBrackets = <_OpenBracket>[];
  int _brackets = 0;
  int _nextBracketSeq = 0;
  int _droppedBracketThrough = -1;
  Duration? _bracketDeadline;
  ClockTimer? _bracketBoundTimer;

  bool get _busy => _channelBusy || _brackets > 0;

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
    link._applyBusy(_busy);
    return link;
  }

  void _removeLink(Ax25Link link) {
    _links.remove(_linkKey(link.local, link.remote));
    _activeLinks.remove(link);
  }

  static String _linkKey(Callsign local, Callsign remote) => '$local|$remote';

  bool _isOutstanding(int tag) => _outstanding.containsKey(tag);

  _OutstandingSend? _takeOutstanding(int tag) {
    final outstanding = _outstanding.remove(tag);
    if (outstanding == null) return null;
    if (identical(_outstandingByFrame[outstanding.key], outstanding)) {
      _outstandingByFrame.remove(outstanding.key);
    }
    _releaseOrdinary(tag);
    return outstanding;
  }

  void _releaseOrdinary(int tag) {
    final to = _ordinaryTo.remove(tag);
    if (to == null) return;
    final count = _ordinaryAhead[to] ?? 0;
    if (count <= 1) {
      _ordinaryAhead.remove(to);
    } else {
      _ordinaryAhead[to] = count - 1;
    }
  }

  void _forgetTag(int tag) {
    _takeOutstanding(tag);
  }

  void _sendFrameForLink(Ax25Link link, Ax25Frame frame) {
    if (_disposed) return;
    final bytes = frame.toBytes();
    // Host-interface duplicate-copy suppression (pdn-soundmodem
    // OfdmFmAx25Transport.cs:589-660, Submit, at fa5e5ac): suppress a second
    // copy of a frame whose first copy is still outstanding, attaching it to
    // the original completion rather than handing it to the modem again.
    final key = base64Encode(bytes);
    final original = _outstandingByFrame[key];
    if (original != null) {
      link._lastSentTag = original.tag;
      link._onFrameSent(original.tag);
      return;
    }
    final tag = _nextTag++;
    link._lastSentTag = tag;
    link._onFrameSent(tag);
    final to = LinkAddress.fromAscii(frame.nextHop.toString());
    final from = LinkAddress.fromAscii(frame.source.callsign.toString());
    var priority = frame.isExpedited ? SendPriority.expedited : SendPriority.ordinary;
    // Host-interface response downgrade (pdn-soundmodem OfdmFmFramePort.cs:
    // 152-164 at fa5e5ac): an expedited response goes ordinary while any
    // ordinary frame to the same station is still outstanding.
    if (priority == SendPriority.expedited && (_ordinaryAhead[to] ?? 0) > 0) {
      priority = SendPriority.ordinary;
    }
    // Registered before modem.send, so a synchronous DroppedEvent for this
    // tag is not lost.
    final entry = _OutstandingSend(link, frame, tag, key);
    _outstanding[tag] = entry;
    _outstandingByFrame[key] = entry;
    if (priority == SendPriority.ordinary) {
      _ordinaryTo[tag] = to;
      _ordinaryAhead[to] = (_ordinaryAhead[to] ?? 0) + 1;
    }
    final SendAnswer answer;
    try {
      answer = modem.send(
        bytes,
        to: to,
        from: from,
        protocol: 0,
        tag: tag,
        priority: priority,
      );
    } catch (_) {
      _forgetTag(tag);
      return;
    }
    if (answer is! SendAccepted) {
      _forgetTag(tag);
    }
  }

  void _onModemEvent(ModemEvent event) {
    if (_disposed) return;
    switch (event) {
      case TransmittedEvent():
        final outstanding = _takeOutstanding(event.tag);
        if (outstanding == null) return;
        outstanding.link._onTransmitted(event.tag, event);
        final remoteKey = outstanding.link._remoteAddressKey;
        for (final link in List<Ax25Link>.of(_activeLinks)) {
          if (!identical(link, outstanding.link) && link._remoteAddressKey == remoteKey) {
            link._onPeerTransmitted(event);
          }
        }
      case DroppedEvent():
        final outstanding = _takeOutstanding(event.tag);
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
        _openBracket(event);
      case BurstFinishedEvent():
        if (!modem.capabilities.receivingBracket) return;
        if (_closeBracket(event.from)) {
          for (final link in List<Ax25Link>.of(_activeLinks)) {
            link._flushAckOnBurstFinished();
          }
        }
      case ChannelBusyEvent():
        if (!modem.capabilities.channelBusy) return;
        if (event.busy != _channelBusy) {
          _channelBusy = event.busy;
          _applyBusyToLinks();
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

  void _openBracket(ReceivingEvent event) {
    final now = clock.now;
    final end = event.expectedEnd < now ? now : event.expectedEnd;
    final deadline = end + decodeLimit;
    _openBrackets.add(_OpenBracket(_nextBracketSeq++, event.from));
    _brackets++;
    if (_bracketDeadline == null || deadline > _bracketDeadline!) {
      _bracketDeadline = deadline;
    }
    _syncBracketBound();
    _applyBusyToLinks();
  }

  bool _closeBracket(LinkAddress? from) {
    // The host-interface contract is exactly one BurstFinished per Receiving,
    // in order per sender. Bound-dropped slots are deliberately left in place
    // so a late close consumes its own stale slot and is ignored by sequence,
    // instead of closing a newer bracket early (pdn-soundmodem
    // OfdmFmAx25Transport.cs:410-418 at fa5e5ac). Only a real close returns
    // true; an unmatched or stale close must not flush T2.
    final index = _openBrackets.indexWhere((bracket) => bracket.from == from);
    if (index < 0) return false;
    final bracket = _openBrackets.removeAt(index);
    if (bracket.seq <= _droppedBracketThrough) return false;
    if (_brackets > 0) _brackets--;
    if (_brackets == 0) _bracketDeadline = null;
    _syncBracketBound();
    _applyBusyToLinks();
    return true;
  }

  void _syncBracketBound() {
    _bracketBoundTimer?.cancel();
    _bracketBoundTimer = null;
    if (_disposed || _brackets == 0 || _bracketDeadline == null) return;
    var remaining = _bracketDeadline! - clock.now;
    if (remaining.isNegative) remaining = Duration.zero;
    if (remaining == Duration.zero) {
      _onBracketBound();
      return;
    }
    _bracketBoundTimer = clock.schedule(remaining, _onBracketBound);
  }

  void _onBracketBound() {
    _bracketBoundTimer = null;
    if (_disposed || _brackets == 0 || _bracketDeadline == null) return;
    if (clock.now < _bracketDeadline!) {
      _syncBracketBound();
      return;
    }
    _droppedBracketThrough = _nextBracketSeq - 1;
    _brackets = 0;
    _bracketDeadline = null;
    _applyBusyToLinks();
  }

  void _applyBusyToLinks() {
    final busy = _busy;
    for (final link in List<Ax25Link>.of(_activeLinks)) {
      link._applyBusy(busy);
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
    onInboundFrame?.call(local, remote, routing);
    var link = _links[_linkKey(local, remote)];
    if (link == null) {
      if (!_localCallsigns.contains(local)) return;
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
    _bracketBoundTimer?.cancel();
    _bracketBoundTimer = null;
    await _subscription.cancel();
    for (final link in List<Ax25Link>.of(_activeLinks)) {
      link.dispose();
    }
    _activeLinks.clear();
    _links.clear();
    _outstanding.clear();
    _outstandingByFrame.clear();
    _ordinaryTo.clear();
    _ordinaryAhead.clear();
    _openBrackets.clear();
  }
}

final class _OpenBracket {
  _OpenBracket(this.seq, this.from);

  final int seq;
  final LinkAddress? from;
}

final class _OutstandingSend {
  _OutstandingSend(this.link, this.frame, this.tag, this.key);

  final Ax25Link link;
  final Ax25Frame frame;
  final int tag;
  final String key;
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
    _tuning = options.tuningPolicy?.newLink();
    context.k = options.k;
    context.halfDuplex = options.halfDuplex;
    context.t2Ms = options.t2.inMilliseconds;
    context.srtMs = options.t1.inMilliseconds / 2;
    context.t1vMs = options.t1.inMilliseconds.toDouble();
    context.segmenterReassemblerEnabled = options.segmenterReassembler;
    context.rejectMode = RejectMode.implicit;
    final initialTuning = _tuning?.initial();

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
      onUnhandledEvent: _onDriverUnhandledEvent,
      quirks: options.quirks,
      tm201: options.tm201,
    );

    if (initialTuning != null) _applyTuning(initialTuning);

    final defaultSrtMs = (initialTuning?.t1 ?? options.t1).inMilliseconds / 2.0;
    final hooks = SdlHooks(
      sendFrame: (frame) => _host._sendFrameForLink(this, frame),
      emitUpward: _onUpwardSignal,
      emitMdlSignal: _onMdlSignal,
      onMdlNegotiateRequest: () => _mdl.negotiate(),
      onLmSeizeRequest: _scheduleLmSeizeRequest,
      onDispatchFinished: _onDispatchFinished,
      onIdle: _onDriverIdle,
      onUnhandledEvent: _onDriverUnhandledEvent,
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
      defaultSrtMs: defaultSrtMs,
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

  /// Called when an input has no transition in the current state and is
  /// discarded (TS session-driver.ts:351-353).
  void Function(SdlEvent event, String state)? onUnhandledEvent;

  int? _lastSentTag;
  _PendingT1? _pendingT1;
  int? _t1TransmitTag;
  void Function()? _t1TransmitOnExpiry;
  LinkTuningPolicy? _tuning;
  bool _disposed = false;
  bool _pendingConnectRetune = false;

  // LinkHolds from packet.net Ax25Listener.cs lines 272-345: busy holds
  // T1/T3/TM201, capped at 4*T1V from the start of the episode.
  bool _busy = false;
  bool _holdOverridden = false;
  ClockTimer? _holdCeiling;
  int _holdEpisode = 0;
  bool _heldT1 = false;
  bool _heldT3 = false;
  bool _heldTm201 = false;

  String get state => _driver.state;
  Stream<DataLinkSignal> get signals => _signals.stream;
  Stream<MdlSignal> get mdlSignals => _mdlSignals.stream;
  bool get isNegotiatingXid => _mdl.isNegotiating;

  void connect({bool? extended, List<Callsign>? digipeaters}) {
    if (_disposed) throw StateError('The link is disposed');
    if (state != 'Disconnected') {
      throw StateError('Cannot connect in state $state');
    }
    if (digipeaters != null) {
      context.digipeaters = List<Callsign>.unmodifiable(digipeaters);
    }
    if (extended != null) {
      context.isExtended = extended;
      context.version22 = extended;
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

  void sendData(List<int> data, {int pid = Ax25Pid.noLayer3, List<Callsign>? digipeaters}) {
    _driver.postEvent(SdlEvent.data(Ax25Event.dlDataRequest, data, pid: pid, digipeaters: digipeaters));
  }

  void sendUnitData(List<int> data, {int pid = Ax25Pid.noLayer3, List<Callsign>? digipeaters}) {
    _driver.postEvent(SdlEvent.data(Ax25Event.dlUnitDataRequest, data, pid: pid, digipeaters: digipeaters));
  }

  void flowOff() => _driver.postEvent(const SdlEvent(Ax25Event.dlFlowOffRequest));

  void flowOn() => _driver.postEvent(const SdlEvent(Ax25Event.dlFlowOnRequest));

  void postEvent(SdlEvent event) => _driver.postEvent(event);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _holdCeiling?.cancel();
    _holdCeiling = null;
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
      // Retune after the whole connect transition has finished: the table
      // still writes SRT/T1V after raising the indication (packet.net#1009,
      // pdn-soundmodem#1056).
      _pendingConnectRetune = true;
    } else if (signal.type == DataLinkSignalType.disconnectConfirm ||
        signal.type == DataLinkSignalType.disconnectIndication) {
      _tuning?.onDisconnected();
      _pendingConnectRetune = false;
    }
    onSignal?.call(signal);
    if (!_signals.isClosed) _signals.add(signal);
  }

  void _onMdlSignal(MdlSignal signal) {
    onMdlSignal?.call(signal);
    if (!_mdlSignals.isClosed) _mdlSignals.add(signal);
  }

  void _onDriverUnhandledEvent(SdlEvent event, String state) {
    onUnhandledEvent?.call(event, state);
  }

  void _onDispatchFinished() {
    _lastSentTag = null;
    if (_pendingConnectRetune) {
      _pendingConnectRetune = false;
      if (!_disposed && state == 'Connected' && _tuning != null) {
        final latest = context.linkState;
        _applyTuning(latest == null ? _tuning!.initial() : _tuning!.onLinkState(latest));
      }
    }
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
    // A tuning policy gets burst timing advice only when Transmitted reports
    // the burst leaving the transmitter, not an approximate transport write.
    if (_exactTransmitted && _tuning != null) {
      _applyTuning(_tuning!.onTransmitted(event, context.linkState));
    }
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    } else if (_t1TransmitTag == tag && _t1TransmitOnExpiry != null && _inner.isRunning('T1')) {
      // The ceiling armed T1 while this frame was still in flight. Restart
      // from TX-complete + T1V, as packet.net's RestartT1OnTxComplete does.
      final onExpiry = _t1TransmitOnExpiry!;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), onExpiry);
    }
    _driver.kick();
  }

  void _onPeerTransmitted(TransmittedEvent event) {
    if (_disposed || !_exactTransmitted || _tuning == null) return;
    _applyTuning(_tuning!.onTransmitted(event, context.linkState));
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
    if (pending.tag == null || !_host._isOutstanding(pending.tag!)) {
      _pendingT1 = null;
      _lastSentTag = null;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    }
  }

  void _onDropped(int tag, DropReason reason) {
    if (_disposed) return;
    final pending = _pendingT1;
    if (pending != null && pending.tag == tag) {
      _pendingT1 = null;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry);
    } else if (_t1TransmitTag == tag && _t1TransmitOnExpiry != null && _inner.isRunning('T1')) {
      final onExpiry = _t1TransmitOnExpiry!;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), onExpiry);
    }
    _driver.kick();
  }

  bool get _exactTransmitted => _host.modem.capabilities.exactTransmitted;

  void _onLinkState(LinkStateEvent event) {
    if (_disposed) return;
    context.linkState = event;
    if (event.knowledge == LinkKnowledge.configured) {
      // A configured link state describes a fixed link. A tuning policy does
      // not apply to it; restore the configured K and T1 once.
      if (_tuning != null) {
        _tuning = null;
        final modulusClamp = modulusOf(context) - 1;
        context.k = options.k > modulusClamp ? modulusClamp : options.k;
        context.t1vMs = options.t1.inMilliseconds.toDouble();
        context.srtMs = context.t1vMs / 2;
      }
      return;
    }
    if (_tuning != null) _applyTuning(_tuning!.onLinkState(event));
  }

  void _applyTuning(LinkTuning? update) {
    if (update == null) return;
    if (update.k != null) {
      final modulusClamp = modulusOf(context) - 1;
      context.k = update.k! > modulusClamp ? modulusClamp : update.k!;
    }
    if (update.t1 != null) {
      context.t1vMs = update.t1!.inMicroseconds / 1000.0;
      context.srtMs = context.t1vMs / 2;
    }
  }

  // --- LinkHolds ----------------------------------------------------
  void _applyBusy(bool busy) {
    if (_disposed) return;
    _busy = busy;
    _applyHolds();
  }

  void _applyHolds() {
    if (_disposed) return;
    // packet.net Ax25Listener.cs:313-331 LinkHolds: T1 is wanted by either
    // busy or a frame in flight; T3 and TM201 only by busy. Everything shares
    // the same 4*T1V ceiling from the first hold of the episode.
    final wanted = _busy || _pendingT1 != null;
    if (!wanted) {
      _holdOverridden = false;
      _holdCeiling?.cancel();
      _holdCeiling = null;
      _holdEpisode++;
    } else if (!_holdOverridden && _holdCeiling == null) {
      final mine = ++_holdEpisode;
      final delay = Duration(microseconds: (context.t1vMs * 4000).round());
      _holdCeiling = _host.clock.schedule(delay, () => _onHoldCeiling(mine));
    }
    _setHeld('T1', wanted && !_holdOverridden);
    _setHeld('T3', _busy && !_holdOverridden);
    _setHeld('TM201', _busy && !_holdOverridden);
  }

  void _onHoldCeiling(int mine) {
    if (_disposed || _holdOverridden || mine != _holdEpisode) return;
    _holdOverridden = true;
    _holdCeiling = null;
    _setHeld('T1', false);
    _setHeld('T3', false);
    _setHeld('TM201', false);
    final pending = _pendingT1;
    if (pending != null) {
      // A frame in flight held T1; when the ceiling passes, arm T1 now.
      _pendingT1 = null;
      _applyHolds();
      _armInnerT1(Duration(milliseconds: context.t1vMs.round()), pending.onExpiry, forTag: pending.tag);
    }
  }

  void _setHeld(String name, bool held) {
    final current = switch (name) {
      'T1' => _heldT1,
      'T3' => _heldT3,
      'TM201' => _heldTm201,
      _ => false,
    };
    if (current == held) return;
    switch (name) {
      case 'T1':
        _heldT1 = held;
      case 'T3':
        _heldT3 = held;
      case 'TM201':
        _heldTm201 = held;
      default:
        return;
    }
    if (held) {
      _inner.holdTimer(name);
    } else {
      _inner.releaseTimer(name);
    }
  }

  // --- LinkTimerScheduler -------------------------------------------
  @override
  void arm(String name, Duration duration, void Function() onExpiry) {
    if (_disposed) return;
    if (name == 'T1') {
      final tag = _lastSentTag;
      _inner.cancel('T1');
      _t1TransmitTag = null;
      _t1TransmitOnExpiry = null;
      _pendingT1 = _PendingT1(tag, onExpiry);
      _applyHolds();
      if (_pendingT1 != null && _holdOverridden) {
        // Once a hold episode is overridden T1 runs unheld; do not wait for
        // Transmitted/Dropped to start it.
        final pending = _pendingT1!;
        _pendingT1 = null;
        _applyHolds();
        _armInnerT1(duration, pending.onExpiry, forTag: pending.tag);
      }
      return;
    }
    _inner.arm(name, duration, onExpiry);
  }

  void _armInnerT1(Duration duration, void Function() onExpiry, {int? forTag}) {
    final track = forTag != null && _host._isOutstanding(forTag);
    _t1TransmitTag = track ? forTag : null;
    _t1TransmitOnExpiry = track ? onExpiry : null;
    _inner.arm('T1', duration, () {
      if (track && identical(_t1TransmitOnExpiry, onExpiry)) {
        _t1TransmitTag = null;
        _t1TransmitOnExpiry = null;
      }
      onExpiry();
    });
  }

  @override
  void cancel(String name) {
    if (name == 'T1') {
      _pendingT1 = null;
      _t1TransmitTag = null;
      _t1TransmitOnExpiry = null;
      _inner.cancel('T1');
      _applyHolds();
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
