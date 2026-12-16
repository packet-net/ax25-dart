/// Friendly connected-mode sessions, listening and UI frames over [Ax25Host].
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';

import 'callsign.dart';
import 'frame.dart';
import 'link/ax25_host.dart';
import 'link/signals.dart';
import 'pid.dart';

/// Why an [Ax25Station.connect] call failed.
///
/// Every error is one plain line in [message].
sealed class Ax25ConnectException implements Exception {
  const Ax25ConnectException(this.message);

  /// One-line description of what failed.
  final String message;

  @override
  String toString() => '${runtimeType.toString()}: $message';
}

/// The far end answered the connection request with DM.
final class Ax25ConnectRefused extends Ax25ConnectException {
  const Ax25ConnectRefused(super.message);
}

/// The connection attempt reached the N2 retry limit without an answer.
final class Ax25ConnectTimedOut extends Ax25ConnectException {
  const Ax25ConnectTimedOut(super.message);
}

/// The station or modem closed before the connection completed.
final class Ax25ConnectClosed extends Ax25ConnectException {
  const Ax25ConnectClosed(super.message);
}

/// Why an [Ax25Session] ended.
enum Ax25CloseReason {
  /// This end asked for the disconnect and the peer acknowledged it.
  localDisconnect,

  /// The peer sent DISC.
  remoteDisconnect,

  /// A retry limit (N2) was reached.
  timeout,

  /// The link was reset by a peer DM or a protocol error.
  reset,

  /// The station or modem closed.
  linkClosed,
}

/// A UI frame received by an [Ax25Station].
///
/// UI frames are connectionless, so this carries the callsigns from the
/// frame itself rather than session addresses.
final class Ax25UiFrame {
  Ax25UiFrame({
    required this.source,
    required this.destination,
    required this.pid,
    required List<int> info,
    List<Callsign> via = const <Callsign>[],
  })  : info = Uint8List.fromList(info),
        via = List<Callsign>.unmodifiable(via);

  /// The sending station's callsign.
  final Callsign source;

  /// The destination callsign in the frame.
  final Callsign destination;

  /// The Layer 3 PID.
  final int pid;

  /// The information field bytes.
  final Uint8List info;

  /// Digipeaters the frame passed through, in frame order.
  final List<Callsign> via;

  @override
  String toString() => 'Ax25UiFrame($source>$destination ${info.length} bytes pid $pid)';
}

/// One station: a modem, its callsigns, sessions, a listener and UI frames.
///
/// [callsign] is the modem's identity and the default local address.
/// Additional [callsigns] are other addresses this station answers as.
/// All clocks, timers and retries live in [Ax25Host] and [Ax25Link]; this
/// class only maps their signals to futures and streams.
final class Ax25Station {
  Ax25Station(
    this.modem, {
    required Callsign callsign,
    Iterable<Callsign> callsigns = const <Callsign>[],
    Clock? clock,
    Ax25LinkOptions options = const Ax25LinkOptions(),
  }) {
    _callsigns = <Callsign>[callsign];
    for (final extra in callsigns) {
      if (!_callsigns.contains(extra)) _callsigns.add(extra);
    }
    _sessionOptions = options.copyWith(acceptIncoming: true);
    _host = Ax25Host(
      modem,
      identity: callsign,
      clock: clock ?? SystemClock(),
      localCallsigns: _callsigns.skip(1),
      onInboundFrame: _onInboundFrame,
      onModemError: (Object error, StackTrace _) => _reportModemError(error),
      onModemClosed: _onModemClosed,
    );
  }

  /// The modem this station owns and closes.
  final PacketModem modem;
  late final Ax25LinkOptions _sessionOptions;

  late final List<Callsign> _callsigns;
  late final Ax25Host _host;

  final Set<Callsign> _listening = <Callsign>{};
  final Map<String, Ax25Session> _sessions = <String, Ax25Session>{};
  final Map<Ax25Link, Ax25Session> _sessionsByLink = <Ax25Link, Ax25Session>{};
  final StreamController<Ax25Session> _incoming = StreamController<Ax25Session>.broadcast();
  final StreamController<Ax25UiFrame> _ui = StreamController<Ax25UiFrame>.broadcast();
  final StreamController<Object> _errors = StreamController<Object>.broadcast();

  bool _closed = false;

  /// This station's callsigns. The first is the modem identity.
  List<Callsign> get callsigns => List<Callsign>.unmodifiable(_callsigns);

  /// The modem identity callsign (the first of [callsigns]).
  Callsign get callsign => _callsigns.first;

  /// True once [close] has been called or the modem has closed.
  bool get isClosed => _closed;

  /// Accepted inbound sessions.
  ///
  /// Broadcast; every listener receives every accepted session. Sessions
  /// accepted before a listener subscribes are not kept. It closes when the
  /// station closes.
  Stream<Ax25Session> get incoming => _incoming.stream;

  /// Received UI commands heard by the modem.
  ///
  /// Broadcast; frames heard before a listener subscribes are not kept. It
  /// closes when the station closes.
  Stream<Ax25UiFrame> get ui => _ui.stream;

  /// Errors raised by the modem's event stream.
  ///
  /// Broadcast; errors before a listener subscribes are not kept. A modem
  /// event stream error is reported here and does not close the station; the
  /// station closes when the modem's event stream ends.
  Stream<Object> get errors => _errors.stream;

  /// The callsigns currently accepting inbound connections.
  Set<Callsign> get listeningCallsigns => Set<Callsign>.unmodifiable(_listening);

  /// True when this station accepts inbound connections for [callsign].
  bool isListening(Callsign callsign) => _listening.contains(callsign);

  /// Start accepting inbound connections for [callsigns], or for every
  /// station callsign when omitted, and return the [incoming] broadcast
  /// stream.
  ///
  /// Calling this again for other callsigns adds them to the listening set;
  /// every subscriber sees every accepted session. A callsign that is not
  /// listening draws DM on an inbound SABM/SABME, exactly as the link layer's
  /// transient Disconnected link does.
  Stream<Ax25Session> listen({Iterable<Callsign>? callsigns}) {
    if (_closed) throw StateError('The station is closed.');
    final selected = callsigns == null ? _callsigns : callsigns.toList();
    for (final callsign in selected) {
      if (!_callsigns.contains(callsign)) {
        throw ArgumentError.value(callsign.toString(), 'callsigns', 'Not one of this station\'s callsigns');
      }
      _listening.add(callsign);
    }
    return incoming;
  }

  /// Stop accepting new inbound connections for [callsigns], or for every
  /// callsign when omitted. Existing sessions continue.
  void stopListening({Iterable<Callsign>? callsigns}) {
    if (callsigns == null) {
      _listening.clear();
      return;
    }
    for (final callsign in callsigns) {
      _listening.remove(callsign);
    }
  }

  /// Connect from [from] (or the identity callsign) to [to] through [via].
  ///
  /// Completes with the connected session when the UA arrives, or throws an
  /// [Ax25ConnectException] if the peer refused with DM, the N2 retry limit
  /// was reached, or the station or modem closed.
  Future<Ax25Session> connect(
    Callsign to, {
    Callsign? from,
    List<Callsign> via = const <Callsign>[],
    bool? extended,
  }) async {
    if (_closed) {
      throw Ax25ConnectClosed('The station is closed.');
    }
    final local = from ?? _callsigns.first;
    if (!_callsigns.contains(local)) {
      throw ArgumentError.value(local.toString(), 'from', 'Not one of this station\'s callsigns');
    }
    final key = _pairKey(local, to);
    if (_sessions.containsKey(key)) {
      throw StateError('A session between $local and $to already exists.');
    }
    final link = _host.addLink(to, local: local, options: _sessionOptions);
    final session = Ax25Session._(this, link, local, to, inbound: false);
    _sessions[key] = session;
    _sessionsByLink[link] = session;
    try {
      link.connect(extended: extended, digipeaters: via);
    } catch (_) {
      if (!session._finished) {
        session._forceClose(
          Ax25CloseReason.reset,
          Ax25ConnectClosed('Connection to $to closed before it completed.'),
        );
      }
      rethrow;
    }
    await session._ready!.future;
    return session;
  }

  /// Send a connectionless UI command from [from] (or the identity callsign)
  /// to [to] through [via].
  ///
  /// The frame is handed to the modem; UI frames are unacknowledged, so this
  /// does not report on-air delivery.
  Future<void> sendUi(
    Callsign to,
    List<int> info, {
    Callsign? from,
    int pid = Ax25Pid.noLayer3,
    List<Callsign> via = const <Callsign>[],
  }) async {
    if (_closed) throw StateError('The station is closed.');
    final local = from ?? _callsigns.first;
    if (!_callsigns.contains(local)) {
      throw ArgumentError.value(local.toString(), 'from', 'Not one of this station\'s callsigns');
    }
    final session = _sessions[_pairKey(local, to)];
    if (session != null && !session._finished) {
      session._link.sendUnitData(info, pid: pid, digipeaters: via);
      return;
    }
    final link = _host.addLink(to, local: local, options: _sessionOptions);
    try {
      link.sendUnitData(info, pid: pid, digipeaters: via);
    } finally {
      link.dispose();
    }
  }

  void _onInboundFrame(Callsign local, Callsign remote, Ax25Frame frame) {
    if (_closed) return;
    if (frame.type == Ax25FrameType.ui && frame.isCommand) {
      _ui.add(
        Ax25UiFrame(
          source: frame.source.callsign,
          destination: frame.destination.callsign,
          pid: frame.pid ?? Ax25Pid.noLayer3,
          info: frame.info,
          via: <Callsign>[for (final digipeater in frame.digipeaters) digipeater.callsign],
        ),
      );
      return;
    }
    if (frame.type != Ax25FrameType.sabm && frame.type != Ax25FrameType.sabme) return;
    if (!_listening.contains(local)) return;
    final key = _pairKey(local, remote);
    if (_sessions.containsKey(key)) return;
    final link = _host.addLink(remote, local: local, options: _sessionOptions);
    final session = Ax25Session._(this, link, local, remote, inbound: true);
    _sessions[key] = session;
    _sessionsByLink[link] = session;
  }

  void _onInboundSessionAccepted(Ax25Session session) {
    if (_closed || _incoming.isClosed) return;
    _incoming.add(session);
  }

  void _reportModemError(Object error) {
    if (_closed || _errors.isClosed) return;
    _errors.add(error);
  }

  void _onSessionFinished(Ax25Session session) {
    final key = _pairKey(session.local, session.remote);
    if (identical(_sessions[key], session)) _sessions.remove(key);
    if (identical(_sessionsByLink[session._link], session)) {
      _sessionsByLink.remove(session._link);
      session._link.dispose();
    }
  }

  void _onModemClosed() {
    if (_closed) return;
    unawaited(_shutdown(closeModem: false));
  }

  Future<void> close() async {
    if (_closed) return;
    await _shutdown(closeModem: true);
  }

  Future<void> _shutdown({required bool closeModem}) async {
    if (_closed) return;
    _closed = true;
    for (final session in List<Ax25Session>.of(_sessions.values)) {
      if (!session._finished) {
        session._forceClose(
          Ax25CloseReason.linkClosed,
          Ax25ConnectClosed('Connection to ${session.remote} closed before it completed.'),
        );
      }
    }
    _sessions.clear();
    _sessionsByLink.clear();
    _listening.clear();
    await _host.close();
    if (closeModem) await modem.close();
    if (!_incoming.isClosed) unawaited(_incoming.close());
    if (!_ui.isClosed) unawaited(_ui.close());
    if (!_errors.isClosed) unawaited(_errors.close());
  }

  static String _pairKey(Callsign local, Callsign remote) => '$local|$remote';
}

/// One connected AX.25 session.
final class Ax25Session {
  Ax25Session._(
    this._station,
    this._link,
    this.local,
    this.remote, {
    required bool inbound,
  })  : _inbound = inbound,
        _ready = inbound ? null : Completer<void>() {
    _data = StreamController<Uint8List>(
      onPause: _onDataPaused,
      onResume: _onDataResumed,
    );
    _signalSubscription = _link.signals.listen(_onSignal);
  }

  final Ax25Station _station;
  final Ax25Link _link;

  /// This end's callsign.
  final Callsign local;

  /// The far end's callsign.
  final Callsign remote;

  final bool _inbound;
  final Completer<void>? _ready;
  late final StreamController<Uint8List> _data;
  final Completer<Ax25CloseReason> _done = Completer<Ax25CloseReason>();
  late final StreamSubscription<DataLinkSignal> _signalSubscription;

  bool _connected = false;
  bool _finished = false;
  bool _dataPaused = false;
  bool _disconnectRequested = false;
  String? _lastError;
  Ax25CloseReason? _closeReason;

  /// Inbound I-frame payloads.
  ///
  /// Single subscription; data received before a listener attaches is
  /// buffered. Pausing the subscription sends flow-off (RNR) through the link
  /// layer and resuming sends flow-on; frames already in flight while paused
  /// are buffered. It closes when the session ends. Each I-frame arrives as
  /// one chunk, without reassembly beyond the sender's N1 segmentation.
  Stream<Uint8List> get data => _data.stream;

  /// Completes when the session has ended, with the reason it ended.
  Future<Ax25CloseReason> get done => _done.future;

  /// The reason the session ended, or null while it is still up.
  Ax25CloseReason? get closeReason => _closeReason;

  /// True once the session has ended.
  bool get isClosed => _finished;

  /// Send information bytes to the peer.
  ///
  /// The bytes are split into chunks of at most the link's current N1 and
  /// queued as I-frames. Completes when the chunks are in the local transmit
  /// queue, not when the peer has acknowledged them.
  Future<void> write(List<int> bytes, {int pid = Ax25Pid.noLayer3}) async {
    if (_finished || !_connected) {
      throw StateError('The session is not connected.');
    }
    if (bytes.isEmpty) return;
    final n1 = _link.context.n1 > 0 ? _link.context.n1 : 1;
    for (var offset = 0; offset < bytes.length; offset += n1) {
      final end = math.min(offset + n1, bytes.length);
      _link.sendData(bytes.sublist(offset, end), pid: pid);
    }
  }

  /// Ask the peer to disconnect and wait for the session to end.
  ///
  /// Completes when [done] does, whatever the reason.
  Future<void> disconnect() async {
    if (_finished) return;
    if (_link.state == 'Disconnected') {
      _finish(Ax25CloseReason.localDisconnect);
      return;
    }
    if (!_disconnectRequested) {
      _disconnectRequested = true;
      _link.disconnect();
    }
    await _done.future;
  }

  void _onSignal(DataLinkSignal signal) {
    if (_finished) return;
    if (signal.type == DataLinkSignalType.errorIndication) {
      _lastError = signal.code;
      return;
    }
    final error = _lastError;
    _lastError = null;
    switch (signal.type) {
      case DataLinkSignalType.connectConfirm:
      case DataLinkSignalType.connectIndication:
        if (_connected) return;
        _connected = true;
        if (_dataPaused) _link.flowOff();
        if (_inbound) {
          _station._onInboundSessionAccepted(this);
        } else if (_ready != null && !_ready.isCompleted) {
          _ready.complete();
        }
        return;
      case DataLinkSignalType.dataIndication:
        if (!_connected || _finished) return;
        final bytes = signal.data;
        if (bytes != null && !_data.isClosed) {
          _data.add(Uint8List.fromList(bytes));
        }
        return;
      case DataLinkSignalType.disconnectConfirm:
        _finish(Ax25CloseReason.localDisconnect);
        return;
      case DataLinkSignalType.disconnectIndication:
        if (!_connected) {
          final timedOut = error == 'G';
          final failure = timedOut
              ? Ax25ConnectTimedOut('Connection to $remote timed out (retry limit reached).')
              : Ax25ConnectRefused('$remote refused the connection (DM).');
          if (_ready != null && !_ready.isCompleted) _ready.completeError(failure);
          _finish(timedOut ? Ax25CloseReason.timeout : Ax25CloseReason.reset);
          return;
        }
        final reason = switch (error) {
          'G' || 'U' || 'T' || 'I' => Ax25CloseReason.timeout,
          'E' || 'K' || 'L' || 'M' || 'N' => Ax25CloseReason.reset,
          _ => Ax25CloseReason.remoteDisconnect,
        };
        _finish(reason);
        return;
      case DataLinkSignalType.unitDataIndication:
        return;
      case DataLinkSignalType.errorIndication:
        return;
    }
  }

  void _onDataPaused() {
    if (_dataPaused) return;
    _dataPaused = true;
    if (_connected && !_finished) _link.flowOff();
  }

  void _onDataResumed() {
    if (!_dataPaused) return;
    _dataPaused = false;
    if (_connected && !_finished) _link.flowOn();
  }

  void _forceClose(Ax25CloseReason reason, Ax25ConnectException error) {
    if (_finished) return;
    if (!_connected && _ready != null && !_ready.isCompleted) {
      _ready.completeError(error);
    }
    _finish(reason);
  }

  void _finish(Ax25CloseReason reason) {
    if (_finished) return;
    _finished = true;
    _closeReason = reason;
    unawaited(_signalSubscription.cancel());
    _station._onSessionFinished(this);
    if (!_done.isCompleted) _done.complete(reason);
    if (!_data.isClosed) unawaited(_data.close());
  }
}
