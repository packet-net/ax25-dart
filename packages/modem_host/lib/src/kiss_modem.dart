/// A KISS shim implementing the reduced host interface over a KISS TNC.
library;

import 'dart:async';
import 'dart:typed_data';

import 'byte_link.dart';
import 'capabilities.dart';
import 'clock.dart';
import 'events.dart';
import 'kiss_codec.dart';
import 'link_address.dart';
import 'link_protocol.dart';
import 'packet_modem.dart';
import 'validation.dart';

/// Configuration for a KISS modem.
final class KissConfiguration {
  const KissConfiguration({
    this.port = 0,
    this.ackMode = false,
    this.ackTimeout = const Duration(minutes: 2),
    this.rateBitsPerSecond = 1200,
    this.format = 0,
    this.datagramRoom = 2048,
  });

  /// The KISS port nibble, 0 to 15.
  final int port;

  /// True when the TNC supports the G8BPQ ACKMODE command (0x0C).
  ///
  /// With ACKMODE the two-byte tag prefix is the ACKMODE id, Transmitted is
  /// raised on the TNC's echo, and [ModemCapabilities.exactTransmitted] is
  /// true. Without it Transmitted is raised when the write completes and the
  /// capability says it is approximate. ACKMODE is off by default because not
  /// every TNC implements it.
  final bool ackMode;

  /// How long an ACKMODE send waits for the TNC echo before the datagram ends
  /// in [DroppedEvent] with [DropReason.expired].
  ///
  /// Measured on the injected clock. Two minutes by default. Dire Wolf does
  /// not support ACKMODE (it treats command 0x0C as XKISS and does not
  /// transmit such frames), so leave [ackMode] off with it.
  final Duration ackTimeout;

  /// The fixed rate reported in link state and transmitted events, bits per
  /// second.
  final double rateBitsPerSecond;

  /// The fixed format number reported in link state and transmitted events.
  final int format;

  /// The largest datagram accepted for one KISS frame, bytes.
  final int datagramRoom;

  void _validate() {
    if (port < 0 || port > 15) {
      throw ArgumentError.value(port, 'port', 'A KISS port is 0 to 15.');
    }
    if (!rateBitsPerSecond.isFinite || rateBitsPerSecond <= 0) {
      throw ArgumentError.value(rateBitsPerSecond, 'rateBitsPerSecond', 'A rate must be positive and finite.');
    }
    if (format < 0 || format > 255) {
      throw ArgumentError.value(format, 'format', 'A format is 0 to 255.');
    }
    if (datagramRoom < 1) {
      throw ArgumentError.value(datagramRoom, 'datagramRoom', 'Datagram room must be at least 1.');
    }
    if (ackTimeout.isNegative) {
      throw ArgumentError.value(ackTimeout, 'ackTimeout', 'ACKMODE timeout must not be negative.');
    }
  }
}

/// A KISS TNC behind the host interface.
///
/// Reports [ModemCapabilities.plainModem], with
/// [ModemCapabilities.exactTransmitted] true only when ACKMODE is on. KISS
/// runs over any [ByteLink]. There is no cancel, no ChannelBusy, no
/// PathReport, no receiving bracket, no congestion and no occupancy, and one
/// fixed [LinkStateEvent] built from the configuration. Addresses are
/// accepted and ignored. Expedited datagrams go ahead of queued ordinary ones
/// in this shim's own queue only.
///
/// The callsign given to [setIdentity] is validated and stored but is not put
/// on the air: a KISS TNC does its own identification or none.
final class KissModem implements PacketModem {
  KissModem({
    required ByteLink link,
    this.configuration = const KissConfiguration(),
    Clock? clock,
  })  : _link = link,
        _clock = clock ?? SystemClock() {
    configuration._validate();
    _inputSubscription = _link.input.listen(
      _onBytes,
      onError: (Object _) => _handleLinkClosed(),
      onDone: _handleLinkClosed,
    );
    _link.closed.then<void>(
      (_) => _handleLinkClosed(),
      onError: (Object _) => _handleLinkClosed(),
    );
  }

  /// The byte link this modem runs over.
  final ByteLink _link;

  /// The configuration this modem was built with.
  final KissConfiguration configuration;

  final Clock _clock;
  final StreamController<ModemEvent> _events = StreamController<ModemEvent>.broadcast();
  final KissDecoder _decoder = KissDecoder();
  late final StreamSubscription<Uint8List> _inputSubscription;

  final List<_KissDatagram> _expedited = <_KissDatagram>[];
  final List<_KissDatagram> _ordinary = <_KissDatagram>[];
  final Map<int, List<_KissPendingAck>> _pendingAcks = <int, List<_KissPendingAck>>{};
  final Map<int, LinkAddress> _sentToByKey = <int, LinkAddress>{};

  Future<void> _writeTail = Future<void>.value();
  Future<void>? _linkCloseFuture;
  _KissDatagram? _inFlight;
  bool _draining = false;
  bool _closed = false;
  bool _closedHandled = false;
  Future<void>? _streamCloseFuture;
  int _nextBurst = 0;
  String? _callsign;

  /// The fixed capabilities of a KISS shim: plain modem capabilities, with
  /// exact transmitted only with ACKMODE.
  @override
  late final ModemCapabilities capabilities = ModemCapabilities(
    adaptive: false,
    exactTransmitted: configuration.ackMode,
    cancel: false,
    channelBusy: false,
    receivingBracket: false,
    replyWait: false,
    pathReport: false,
    burstNotDecoded: false,
    congestion: false,
    occupancy: false,
    expeditedFirstSlot: false,
    senderAddress: false,
    quality: false,
  );

  @override
  Duration get now => _clock.now;

  @override
  Stream<ModemEvent> get events => _events.stream;

  /// True once the byte link has closed.
  bool get isClosed => _closed;

  /// The callsign given by the host, or null before [setIdentity].
  String? get callsign => _callsign;

  void _emit(ModemEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  @override
  IdentityResult setIdentity(String callsign) {
    if (!isValidCallsign(callsign)) {
      return IdentityResult.invalid;
    }
    final current = _callsign;
    if (current == null) {
      _callsign = callsign;
      return IdentityResult.accepted;
    }
    return current == callsign ? IdentityResult.accepted : IdentityResult.different;
  }

  LinkStateEvent _fixedLinkState(LinkAddress address) => LinkStateEvent(
        address: address,
        located: true,
        format: configuration.format,
        rateBitsPerSecond: configuration.rateBitsPerSecond,
        recommendedRateBitsPerSecond: configuration.rateBitsPerSecond,
        datagramRoom: configuration.datagramRoom,
        knowledge: LinkKnowledge.configured,
        age: Duration.zero,
        gone: false,
        burstRoom: configuration.datagramRoom,
      );

  @override
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  }) {
    final bytes = copyDatagram(datagram);
    validateSendArguments(from: from, protocol: protocol);
    if (_closed) {
      throw StateError('The byte link is closed.');
    }
    if (_callsign == null) {
      return const SendNoIdentity();
    }
    if (bytes.length > configuration.datagramRoom) {
      return SendTooLarge(size: bytes.length, maximumRoom: configuration.datagramRoom);
    }
    var resolved = to;
    if (!to.isEveryone) {
      final existing = _sentToByKey[to.key];
      if (existing == null) {
        _sentToByKey[to.key] = to;
        resolved = to;
        _emit(_fixedLinkState(to));
      } else {
        resolved = existing;
      }
    }
    final item = _KissDatagram(
      datagram: bytes,
      to: resolved,
      tag: tag,
      expedited: priority == SendPriority.expedited,
    );
    (item.expedited ? _expedited : _ordinary).add(item);
    _ensureDrain();
    return const SendAccepted();
  }

  @override
  int cancelTag(int tag) => 0;

  @override
  int cancelAddress(LinkAddress address) => 0;

  @override
  List<LinkStateEvent> snapshot() {
    final result = <LinkStateEvent>[];
    for (final address in _sentToByKey.values) {
      result.add(_fixedLinkState(address));
    }
    return result;
  }

  void _ensureDrain() {
    if (_draining) {
      return;
    }
    _draining = true;
    unawaited(_drainLoop());
  }

  Future<void> _drainLoop() async {
    try {
      while (!_closed && (_expedited.isNotEmpty || _ordinary.isNotEmpty)) {
        final item = _expedited.isNotEmpty ? _expedited.removeAt(0) : _ordinary.removeAt(0);
        await _writeDatagram(item);
      }
    } finally {
      _draining = false;
      if (!_closed && (_expedited.isNotEmpty || _ordinary.isNotEmpty)) {
        _ensureDrain();
      }
    }
  }

  Future<void> _writeDatagram(_KissDatagram item) async {
    final burst = _nextBurst;
    _nextBurst = (_nextBurst + 1) & 0x0F;
    _KissPendingAck? pending;
    late final Uint8List wire;
    if (configuration.ackMode) {
      final id = item.tag & 0xFFFF;
      final payload = <int>[(id >> 8) & 0xFF, id & 0xFF, ...item.datagram];
      wire = KissCodec.encode(
        KissFrame(port: configuration.port, command: KissCommand.ackMode, payload: payload),
      );
      final ackPending = _KissPendingAck(id, item, burst);
      pending = ackPending;
      _pendingAcks.putIfAbsent(id, () => <_KissPendingAck>[]).add(ackPending);
      ackPending.timer = _clock.schedule(configuration.ackTimeout, () {
        if (ackPending.item.settled) {
          return;
        }
        _removePending(ackPending);
        _settleDropped(ackPending.item, DropReason.expired);
      });
    } else {
      wire = KissCodec.encode(
        KissFrame(port: configuration.port, command: KissCommand.data, payload: item.datagram),
      );
    }
    _inFlight = item;
    var failed = false;
    try {
      await _serialWrite(wire);
    } catch (_) {
      failed = true;
    }
    if (identical(_inFlight, item)) {
      _inFlight = null;
    }
    if (failed) {
      if (pending != null) {
        _removePending(pending);
      }
      if (!_closed) {
        _settleDropped(item, DropReason.linkClosed);
        _handleLinkClosed();
      }
      return;
    }
    if (_closed) {
      if (pending != null) {
        _removePending(pending);
      }
      _settleDropped(item, DropReason.linkClosed);
      return;
    }
    if (!configuration.ackMode) {
      _settleTransmitted(item, burst);
    }
  }

  Future<void> _serialWrite(Uint8List bytes) {
    final completer = Completer<void>();
    final previous = _writeTail;
    _writeTail = previous.then<void>((_) async {
      try {
        await _link.write(bytes);
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _removePending(_KissPendingAck pending) {
    pending.timer?.cancel();
    final list = _pendingAcks[pending.id];
    if (list == null) {
      return;
    }
    list.remove(pending);
    if (list.isEmpty) {
      _pendingAcks.remove(pending.id);
    }
  }

  Duration _airtimeFor(int datagramLength) {
    final microseconds = ((datagramLength * 8 * 1000000) / configuration.rateBitsPerSecond).ceil();
    return Duration(microseconds: microseconds);
  }

  void _settleDropped(_KissDatagram item, DropReason reason) {
    if (item.settled) {
      return;
    }
    item.settled = true;
    _emit(DroppedEvent(tag: item.tag, reason: reason));
  }

  void _settleTransmitted(_KissDatagram item, int burst) {
    if (item.settled) {
      return;
    }
    item.settled = true;
    _emit(
      TransmittedEvent(
        tag: item.tag,
        address: item.to,
        burst: burst,
        format: configuration.format,
        rateBitsPerSecond: configuration.rateBitsPerSecond,
        airtime: _airtimeFor(item.datagram.length),
        time: _clock.now,
        replyWaitTypical: Duration.zero,
        replyWaitUpper: Duration.zero,
      ),
    );
  }

  void _onBytes(Uint8List bytes) {
    if (_closed) {
      return;
    }
    for (final frame in _decoder.push(bytes)) {
      _onFrame(frame);
    }
  }

  void _onFrame(KissFrame frame) {
    if (_closed || frame.port != configuration.port) {
      return;
    }
    if (configuration.ackMode && frame.command == KissCommand.ackMode) {
      if (frame.payload.length != 2) {
        return;
      }
      final id = (frame.payload[0] << 8) | frame.payload[1];
      final list = _pendingAcks[id];
      if (list == null || list.isEmpty) {
        return;
      }
      final pending = list.removeAt(0);
      if (list.isEmpty) {
        _pendingAcks.remove(id);
      }
      pending.timer?.cancel();
      _settleTransmitted(pending.item, pending.burst);
      return;
    }
    if (frame.command == KissCommand.data) {
      if (frame.payload.isEmpty) {
        return;
      }
      _emit(
        ReceivedEvent(
          datagram: Uint8List.fromList(frame.payload),
          from: null,
          protocol: LinkProtocol.ax25Frame,
          addressing: Addressing.unknown,
          forAddress: null,
          qualityDb: null,
        ),
      );
    }
  }

  /// Sends the optional KISS TXDELAY command, in 10 ms units, 0 to 255.
  ///
  /// Nothing is sent unless the host calls this.
  Future<void> setTxDelay(int units) => _writeParameter(KissCommand.txDelay, units, 'units');

  /// Sends the optional KISS persistence command, 0 to 255.
  ///
  /// Nothing is sent unless the host calls this.
  Future<void> setPersistence(int value) => _writeParameter(KissCommand.persistence, value, 'value');

  /// Sends the optional KISS slot time command, in 10 ms units, 0 to 255.
  ///
  /// Nothing is sent unless the host calls this.
  Future<void> setSlotTime(int units) => _writeParameter(KissCommand.slotTime, units, 'units');

  Future<void> _writeParameter(int command, int value, String name) async {
    if (value < 0 || value > 255) {
      throw ArgumentError.value(value, name, 'A KISS parameter is 0 to 255.');
    }
    if (_closed) {
      throw StateError('The byte link is closed.');
    }
    final wire = KissCodec.encode(
      KissFrame(port: configuration.port, command: command, payload: <int>[value]),
    );
    try {
      await _serialWrite(wire);
    } catch (_) {
      if (!_closed) {
        _handleLinkClosed();
      }
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    final streamClosed = _handleLinkClosed();
    await streamClosed;
    await _closeLink();
  }

  Future<void> _closeLink() {
    final existing = _linkCloseFuture;
    if (existing != null) {
      return existing;
    }
    final future = _link.close().then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _linkCloseFuture = future;
    return future;
  }

  Future<void> _handleLinkClosed() {
    if (_closedHandled) {
      return _streamCloseFuture ?? Future<void>.value();
    }
    _closedHandled = true;
    _closed = true;
    final toDrop = <_KissDatagram>[];
    while (_expedited.isNotEmpty) {
      toDrop.add(_expedited.removeAt(0));
    }
    while (_ordinary.isNotEmpty) {
      toDrop.add(_ordinary.removeAt(0));
    }
    for (final list in _pendingAcks.values) {
      for (final pending in list) {
        pending.timer?.cancel();
        toDrop.add(pending.item);
      }
    }
    _pendingAcks.clear();
    final inFlight = _inFlight;
    _inFlight = null;
    if (inFlight != null) {
      toDrop.add(inFlight);
    }
    for (final item in toDrop) {
      _settleDropped(item, DropReason.linkClosed);
    }
    unawaited(_inputSubscription.cancel());
    final closeFuture = _events.isClosed ? Future<void>.value() : _events.close();
    _streamCloseFuture = closeFuture;
    unawaited(_closeLink());
    return closeFuture;
  }
}

final class _KissDatagram {
  _KissDatagram({
    required this.datagram,
    required this.to,
    required this.tag,
    required this.expedited,
  });

  final Uint8List datagram;
  final LinkAddress to;
  final int tag;
  final bool expedited;
  bool settled = false;
}

final class _KissPendingAck {
  _KissPendingAck(this.id, this.item, this.burst);

  final int id;
  final _KissDatagram item;
  final int burst;
  ClockTimer? timer;
}
