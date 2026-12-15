part of 'ble_links.dart';

/// The advertised name of a TIDRADIO TD-BL-1.
const String tdBl1AdvertisedName = 'TIDRADIO KIT';

/// The TD-BL-1 GATT service UUID (16-bit 0xFF00 in base form).
const String tdBl1ServiceUuid = '0000ff00-0000-1000-8000-00805f9b34fb';

/// Radio data in, notifications on FF01.
const String tdBl1RxCharacteristicUuid = '0000ff01-0000-1000-8000-00805f9b34fb';

/// Radio data out, write without response on FF02.
const String tdBl1TxCharacteristicUuid = '0000ff02-0000-1000-8000-00805f9b34fb';

/// AT command replies, notifications on FF21.
const String tdBl1AtReplyCharacteristicUuid = '0000ff21-0000-1000-8000-00805f9b34fb';

/// AT commands, write with response on FF22.
const String tdBl1AtCommandCharacteristicUuid = '0000ff22-0000-1000-8000-00805f9b34fb';

/// Serial baud rates the TD-BL-1 takes, mapped to the code `AT+BAUD=<code>`.
///
/// From PACKET-P/tidradio-bl1 docs/PROTOCOL.md, "Baud rate codes": only codes
/// 2, 5, 6 and 7 change the rate.
const Map<int, int> tdBl1BaudCodes = <int, int>{
  9600: 2,
  38400: 5,
  57600: 6,
  115200: 7,
};

/// A [ByteLink] to a TIDRADIO TD-BL-1 wireless programming adapter.
///
/// The TD-BL-1 is a BLE-to-UART bridge that advertises as `TIDRADIO KIT`.
/// Radio data goes out on FF02 with write without response in 20-byte chunks
/// regardless of the negotiated MTU (the dongle has no flow control and its
/// maximum MTU is unknown). Radio data arrives as FF01 notifications. Data
/// arriving during the initial AT exchange is buffered and delivered on
/// `input` once the link is returned only when no baud change happens. When
/// the baud rate changes, that data is discarded with the old connection
/// before `AT+RST`.
///
/// AT commands go out on FF22 with write with response and replies arrive as
/// FF21 notifications; NUL bytes are stripped and a reply ends with `OK`.
///
/// On connect the link asks `AT+BAUD?`. When the dongle's rate differs from
/// [connect]'s `baudRate` (115200 by default), it sends `AT+BAUD=<code>`,
/// `AT+RST`, waits `resetDelay` (6 seconds by default) on the injected clock,
/// reconnects and confirms the rate with another `AT+BAUD?`. A reconnect that
/// fails raises `BleLinkException` with the one-line message
/// `TD-BL-1 did not come back after the baud change.`
///
/// Protocol: https://github.com/PACKET-P/tidradio-bl1, docs/PROTOCOL.md.
final class TdBl1ByteLink extends BleByteLinkBase {
  TdBl1ByteLink._({
    required super.peripheral,
    required super.dataStream,
    required super.subscribedCharacteristics,
    required super.chunkSize,
    required super.clock,
    required super.closeTimeout,
    required super.disposeData,
  }) : super(
          serviceUuid: tdBl1ServiceUuid,
          txCharacteristicUuid: tdBl1TxCharacteristicUuid,
          writeWithResponse: false,
        );

  /// Scans for a TD-BL-1 by advertised name, or connects to [deviceId] when
  /// one is chosen, then runs the baud check and reset sequence.
  ///
  /// Passing [deviceId] skips scanning and connects to that device directly,
  /// which picks a specific dongle when several advertise the same name.
  /// Scanning passes `namePrefix: TIDRADIO KIT` to the platform where it is
  /// supported and also matches the advertised name in Dart.
  ///
  /// Throws [ArgumentError] when [baudRate] has no TD-BL-1 baud code, or a
  /// duration, MTU or [deviceId] is invalid. Throws [BleLinkException] if the
  /// link drops during setup. The returned link is ready for radio data writes
  /// as soon as this future completes.
  static Future<TdBl1ByteLink> connect(
    BleBackend central, {
    String? deviceId,
    int baudRate = 115200,
    Duration scanTimeout = const Duration(seconds: 10),
    Duration connectTimeout = const Duration(seconds: 10),
    Duration closeTimeout = const Duration(seconds: 5),
    Duration atTimeout = const Duration(seconds: 3),
    Duration resetDelay = const Duration(seconds: 6),
    Duration baudApplyDelay = const Duration(milliseconds: 300),
    int preferredMtu = 517,
    Clock? clock,
  }) {
    final baudCode = tdBl1BaudCodes[baudRate];
    if (baudCode == null) {
      throw ArgumentError.value(baudRate, 'baudRate', 'A TD-BL-1 baud rate must have a code.');
    }
    if (deviceId != null && deviceId.isEmpty) {
      throw ArgumentError.value(deviceId, 'deviceId', 'A device id must not be empty.');
    }
    _validateDuration(scanTimeout, 'scanTimeout');
    _validateDuration(connectTimeout, 'connectTimeout');
    _validateDuration(closeTimeout, 'closeTimeout');
    _validateDuration(atTimeout, 'atTimeout');
    _validateDuration(resetDelay, 'resetDelay');
    _validateDuration(baudApplyDelay, 'baudApplyDelay');
    _validateMtu(preferredMtu);
    return _connectTd(
      central,
      deviceId: deviceId,
      baudRate: baudRate,
      baudCode: baudCode,
      scanTimeout: scanTimeout,
      connectTimeout: connectTimeout,
      closeTimeout: closeTimeout,
      atTimeout: atTimeout,
      resetDelay: resetDelay,
      baudApplyDelay: baudApplyDelay,
      preferredMtu: preferredMtu,
      clock: clock ?? SystemClock(),
    );
  }
}

Future<TdBl1ByteLink> _connectTd(
  BleBackend central, {
  required String? deviceId,
  required int baudRate,
  required int baudCode,
  required Duration scanTimeout,
  required Duration connectTimeout,
  required Duration closeTimeout,
  required Duration atTimeout,
  required Duration resetDelay,
  required Duration baudApplyDelay,
  required int preferredMtu,
  required Clock clock,
}) async {
  final String targetDeviceId;
  if (deviceId != null) {
    targetDeviceId = deviceId;
  } else {
    final device = await _scanFirst(
      central,
      namePrefix: tdBl1AdvertisedName,
      matches: (BleScannedDevice device) => device.name == tdBl1AdvertisedName,
      timeout: scanTimeout,
      clock: clock,
      what: 'TD-BL-1 advertising "$tdBl1AdvertisedName"',
    );
    targetDeviceId = device.deviceId;
  }
  _TdConnection? current;
  _AtChannel? channel;
  try {
    current = await _openTdConnection(
      central,
      targetDeviceId,
      connectTimeout: connectTimeout,
      preferredMtu: preferredMtu,
    );
    channel = _AtChannel(
      current.atReplies,
      current.peripheral,
      tdBl1ServiceUuid,
      tdBl1AtCommandCharacteristicUuid,
      clock,
      atTimeout,
      current.watch,
    );
    final reportedRate = _parseBaudRate(await channel.command('AT+BAUD?'));
    if (reportedRate != baudRate) {
      await current.peripheral.write(
        tdBl1ServiceUuid,
        tdBl1AtCommandCharacteristicUuid,
        _asciiBytes('AT+BAUD=$baudCode\r\n'),
        withResponse: true,
      );
      if (baudApplyDelay > Duration.zero) {
        await _delay(clock, baudApplyDelay);
      }
      try {
        await current.peripheral.write(
          tdBl1ServiceUuid,
          tdBl1AtCommandCharacteristicUuid,
          _asciiBytes('AT+RST\r\n'),
          withResponse: true,
        );
      } catch (_) {
        // The dongle resets and drops the link; a failed reset write is expected.
      }
      await channel.stop();
      channel = null;
      final old = current;
      current = null;
      await old.dispose();
      await _disconnectPeripheral(
        old.peripheral,
        tdBl1ServiceUuid,
        old.subscribed,
        unsubscribe: false,
      );
      if (resetDelay > Duration.zero) {
        await _delay(clock, resetDelay);
      }
      try {
        current = await _openTdConnection(
          central,
          targetDeviceId,
          connectTimeout: connectTimeout,
          preferredMtu: preferredMtu,
        );
      } catch (_) {
        throw const BleLinkException('TD-BL-1 did not come back after the baud change.');
      }
      channel = _AtChannel(
        current.atReplies,
        current.peripheral,
        tdBl1ServiceUuid,
        tdBl1AtCommandCharacteristicUuid,
        clock,
        atTimeout,
        current.watch,
      );
      final confirmedRate = _parseBaudRate(await channel.command('AT+BAUD?'));
      if (confirmedRate != baudRate) {
        throw BleLinkException('TD-BL-1 baud rate is $confirmedRate after reset, wanted $baudRate.');
      }
    }
    await channel.stop();
    channel = null;
    current.watch.check();
    final ready = current;
    current = null;
    final link = TdBl1ByteLink._(
      peripheral: ready.peripheral,
      dataStream: ready.data.stream,
      subscribedCharacteristics: ready.subscribed,
      chunkSize: _defaultPayload,
      clock: clock,
      closeTimeout: closeTimeout,
      disposeData: ready.data.dispose,
    );
    unawaited(ready.watch.dispose());
    return link;
  } catch (_) {
    if (channel != null) {
      await channel.stop();
    }
    final pending = current;
    var dropped = false;
    var dropError = const BleLinkException('TD-BL-1 disconnected during setup.');
    if (pending != null) {
      dropped = pending.watch.hasDropped;
      if (dropped) {
        dropError = pending.watch.dropException;
      }
      await pending.dispose();
      await _disconnectPeripheral(pending.peripheral, tdBl1ServiceUuid, pending.subscribed);
    }
    if (dropped) {
      throw dropError;
    }
    rethrow;
  }
}

final class _TdConnection {
  _TdConnection({
    required this.peripheral,
    required this.data,
    required this.atReplies,
    required this.payloadSize,
    required this.subscribed,
    required this.watch,
  });

  final BlePeripheral peripheral;
  final _DataBuffer data;
  final Stream<Uint8List> atReplies;
  final int payloadSize;
  final List<String> subscribed;
  final _SetupWatch watch;

  Future<void> dispose() async {
    await watch.dispose();
    await data.dispose();
  }
}

Future<_TdConnection> _openTdConnection(
  BleBackend central,
  String deviceId, {
  required Duration connectTimeout,
  required int preferredMtu,
}) async {
  final peripheral = await central.connect(deviceId, timeout: connectTimeout);
  final watch = _SetupWatch(peripheral, 'TD-BL-1');
  final subscribed = <String>[];
  _DataBuffer? data;
  try {
    final services = await peripheral.discoverServices();
    watch.check();
    final service = _requireService(services, tdBl1ServiceUuid, 'TD-BL-1');
    _requireCharacteristic(service, tdBl1RxCharacteristicUuid, 'TD-BL-1 radio data in');
    _requireCharacteristic(service, tdBl1TxCharacteristicUuid, 'TD-BL-1 radio data out');
    _requireCharacteristic(service, tdBl1AtReplyCharacteristicUuid, 'TD-BL-1 AT reply');
    _requireCharacteristic(service, tdBl1AtCommandCharacteristicUuid, 'TD-BL-1 AT command');
    final rawData = await peripheral.subscribeNotifications(tdBl1ServiceUuid, tdBl1RxCharacteristicUuid);
    subscribed.add(tdBl1RxCharacteristicUuid);
    watch.check();
    data = _DataBuffer(rawData);
    final atReplies = await peripheral.subscribeNotifications(tdBl1ServiceUuid, tdBl1AtReplyCharacteristicUuid);
    subscribed.add(tdBl1AtReplyCharacteristicUuid);
    watch.check();
    try {
      await peripheral.requestMtu(preferredMtu);
    } catch (_) {
      if (watch.hasDropped) {
        throw watch.dropException;
      }
    }
    watch.check();
    return _TdConnection(
      peripheral: peripheral,
      data: data,
      atReplies: atReplies,
      payloadSize: _defaultPayload,
      subscribed: subscribed,
      watch: watch,
    );
  } catch (_) {
    await watch.dispose();
    if (data != null) {
      await data.dispose();
    }
    await _disconnectPeripheral(peripheral, tdBl1ServiceUuid, subscribed);
    if (watch.hasDropped) {
      throw watch.dropException;
    }
    rethrow;
  }
}

final RegExp _baudReplyPattern = RegExp(r'\+BAUD:\s*(\d+)');
final RegExp _okSuffixPattern = RegExp(r'OK\s*$');

int _parseBaudRate(String reply) {
  final match = _baudReplyPattern.firstMatch(reply);
  if (match == null) {
    throw BleLinkException('Unexpected reply to AT+BAUD?: ${_oneLine(reply)}');
  }
  return int.parse(match.group(1)!);
}

String _oneLine(String text) => text.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();

Uint8List _asciiBytes(String text) => Uint8List.fromList(text.codeUnits);

final class _AtPending {
  _AtPending(this.completer, this.timer);

  final Completer<String> completer;
  final ClockTimer timer;
}

final class _AtChannel {
  _AtChannel(
    Stream<Uint8List> replies,
    this._peripheral,
    this._serviceUuid,
    this._characteristicUuid,
    this._clock,
    this._timeout,
    this._watch,
  ) {
    _subscription = replies.listen(_onBytes, onError: _onError, onDone: _onDone);
  }

  final BlePeripheral _peripheral;
  final String _serviceUuid;
  final String _characteristicUuid;
  final Clock _clock;
  final Duration _timeout;
  final _SetupWatch _watch;
  late final StreamSubscription<Uint8List> _subscription;
  String _text = '';
  _AtPending? _pending;
  bool _stopped = false;

  Future<String> command(String command) async {
    if (_stopped) {
      throw StateError('The AT channel is closed.');
    }
    _watch.check();
    if (_pending != null) {
      throw StateError('An AT command is already waiting for a reply.');
    }
    _text = '';
    final completer = Completer<String>();
    final timer = _clock.schedule(_timeout, () {
      final pending = _pending;
      if (pending == null || !identical(pending.completer, completer)) {
        return;
      }
      _pending = null;
      if (!completer.isCompleted) {
        completer
            .completeError(TimeoutException('No reply to $command within ${_timeout.inMilliseconds} ms.', _timeout));
      }
    });
    _pending = _AtPending(completer, timer);
    unawaited(_watch.dropped.then((_) {
      if (_stopped) {
        return;
      }
      final pending = _pending;
      if (pending == null || !identical(pending.completer, completer)) {
        return;
      }
      _pending = null;
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(_watch.dropException);
      }
    }));
    final replyFuture = completer.future;
    replyFuture.ignore();
    try {
      await _write(command);
    } catch (_) {
      final pending = _pending;
      if (pending != null && identical(pending.completer, completer)) {
        _pending = null;
        pending.timer.cancel();
      }
      if (_watch.hasDropped) {
        throw _watch.dropException;
      }
      rethrow;
    }
    return replyFuture;
  }

  Future<void> _write(String command) {
    return _peripheral.write(
      _serviceUuid,
      _characteristicUuid,
      _asciiBytes('$command\r\n'),
      withResponse: true,
    );
  }

  void _onBytes(Uint8List bytes) {
    if (_stopped) {
      return;
    }
    final filtered = <int>[];
    for (final byte in bytes) {
      if (byte != 0) {
        filtered.add(byte);
      }
    }
    if (filtered.isEmpty) {
      return;
    }
    _text += String.fromCharCodes(filtered);
    final pending = _pending;
    if (pending == null) {
      return;
    }
    if (!_okSuffixPattern.hasMatch(_text)) {
      return;
    }
    _pending = null;
    pending.timer.cancel();
    if (!pending.completer.isCompleted) {
      pending.completer.complete(_text.trim());
    }
  }

  void _onError(Object error, StackTrace stackTrace) {
    _failPending(error, stackTrace);
  }

  void _onDone() {
    final error = _watch.hasDropped
        ? _watch.dropException
        : const BleLinkException('AT reply stream closed before the reply arrived.');
    _failPending(error, null);
  }

  void _failPending(Object error, StackTrace? stackTrace) {
    final pending = _pending;
    if (pending == null) {
      return;
    }
    _pending = null;
    pending.timer.cancel();
    if (!pending.completer.isCompleted) {
      if (stackTrace != null) {
        pending.completer.completeError(error, stackTrace);
      } else {
        pending.completer.completeError(error);
      }
    }
  }

  Future<void> stop() async {
    if (_stopped) {
      return;
    }
    _stopped = true;
    final pending = _pending;
    _pending = null;
    if (pending != null) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(StateError('The AT channel was stopped.'));
      }
    }
    try {
      await _subscription.cancel();
    } catch (_) {
      // Already cancelled.
    }
  }
}
