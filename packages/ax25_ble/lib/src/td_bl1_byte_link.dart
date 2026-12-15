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
/// Radio data goes out on FF02 with write without response, split to the
/// negotiated ATT payload (20 bytes by default). Radio data arrives as FF01
/// notifications. AT commands go out on FF22 with write with response and
/// replies arrive as FF21 notifications; NUL bytes are stripped and a reply
/// ends with `OK`.
///
/// On connect the link asks `AT+BAUD?`. When the dongle's rate differs from
/// [connect]'s `baudRate` (115200 by default), it sends `AT+BAUD=<code>`,
/// `AT+RST`, waits `resetDelay` (6 seconds by default) on the injected clock,
/// reconnects and confirms the rate with another `AT+BAUD?`.
///
/// Protocol: https://github.com/PACKET-P/tidradio-bl1, docs/PROTOCOL.md.
final class TdBl1ByteLink extends BleByteLinkBase {
  TdBl1ByteLink._({
    required super.peripheral,
    required super.dataStream,
    required super.subscribedCharacteristics,
    required super.chunkSize,
  }) : super(
          serviceUuid: tdBl1ServiceUuid,
          txCharacteristicUuid: tdBl1TxCharacteristicUuid,
          writeWithResponse: false,
        );

  /// Scans for a TD-BL-1 by advertised name, connects, and runs the baud
  /// check and reset sequence.
  ///
  /// Throws [ArgumentError] when [baudRate] has no TD-BL-1 baud code or a
  /// duration or MTU is invalid. The returned link is ready for radio data
  /// writes as soon as this future completes.
  static Future<TdBl1ByteLink> connect(
    BleBackend central, {
    int baudRate = 115200,
    Duration scanTimeout = const Duration(seconds: 10),
    Duration connectTimeout = const Duration(seconds: 10),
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
    _validateDuration(scanTimeout, 'scanTimeout');
    _validateDuration(connectTimeout, 'connectTimeout');
    _validateDuration(atTimeout, 'atTimeout');
    _validateDuration(resetDelay, 'resetDelay');
    _validateDuration(baudApplyDelay, 'baudApplyDelay');
    _validateMtu(preferredMtu);
    return _connectTd(
      central,
      baudRate: baudRate,
      baudCode: baudCode,
      scanTimeout: scanTimeout,
      connectTimeout: connectTimeout,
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
  required int baudRate,
  required int baudCode,
  required Duration scanTimeout,
  required Duration connectTimeout,
  required Duration atTimeout,
  required Duration resetDelay,
  required Duration baudApplyDelay,
  required int preferredMtu,
  required Clock clock,
}) async {
  final device = await _scanFirst(
    central,
    matches: (BleScannedDevice device) => device.name == tdBl1AdvertisedName,
    timeout: scanTimeout,
    clock: clock,
    what: 'TD-BL-1 advertising "$tdBl1AdvertisedName"',
  );
  _TdConnection? current;
  _AtChannel? channel;
  try {
    current = await _openTdConnection(
      central,
      device.deviceId,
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
      await _disconnectPeripheral(
        old.peripheral,
        tdBl1ServiceUuid,
        old.subscribed,
        unsubscribe: false,
      );
      if (resetDelay > Duration.zero) {
        await _delay(clock, resetDelay);
      }
      current = await _openTdConnection(
        central,
        device.deviceId,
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
      );
      final confirmedRate = _parseBaudRate(await channel.command('AT+BAUD?'));
      if (confirmedRate != baudRate) {
        throw BleLinkException('TD-BL-1 baud rate is $confirmedRate after reset, wanted $baudRate.');
      }
    }
    await channel.stop();
    channel = null;
    final ready = current;
    current = null;
    return TdBl1ByteLink._(
      peripheral: ready.peripheral,
      dataStream: ready.dataStream,
      subscribedCharacteristics: ready.subscribed,
      chunkSize: ready.payloadSize,
    );
  } catch (_) {
    if (channel != null) {
      await channel.stop();
    }
    final pending = current;
    if (pending != null) {
      await _disconnectPeripheral(pending.peripheral, tdBl1ServiceUuid, pending.subscribed);
    }
    rethrow;
  }
}

final class _TdConnection {
  _TdConnection({
    required this.peripheral,
    required this.dataStream,
    required this.atReplies,
    required this.payloadSize,
    required this.subscribed,
  });

  final BlePeripheral peripheral;
  final Stream<Uint8List> dataStream;
  final Stream<Uint8List> atReplies;
  final int payloadSize;
  final List<String> subscribed;
}

Future<_TdConnection> _openTdConnection(
  BleBackend central,
  String deviceId, {
  required Duration connectTimeout,
  required int preferredMtu,
}) async {
  final peripheral = await central.connect(deviceId, timeout: connectTimeout);
  final subscribed = <String>[];
  try {
    final services = await peripheral.discoverServices();
    final service = _requireService(services, tdBl1ServiceUuid, 'TD-BL-1');
    _requireCharacteristic(service, tdBl1RxCharacteristicUuid, 'TD-BL-1 radio data in');
    _requireCharacteristic(service, tdBl1TxCharacteristicUuid, 'TD-BL-1 radio data out');
    _requireCharacteristic(service, tdBl1AtReplyCharacteristicUuid, 'TD-BL-1 AT reply');
    _requireCharacteristic(service, tdBl1AtCommandCharacteristicUuid, 'TD-BL-1 AT command');
    final dataStream = await peripheral.subscribeNotifications(tdBl1ServiceUuid, tdBl1RxCharacteristicUuid);
    subscribed.add(tdBl1RxCharacteristicUuid);
    final atReplies = await peripheral.subscribeNotifications(tdBl1ServiceUuid, tdBl1AtReplyCharacteristicUuid);
    subscribed.add(tdBl1AtReplyCharacteristicUuid);
    var payloadSize = _defaultPayload;
    try {
      final mtu = await peripheral.requestMtu(preferredMtu);
      payloadSize = _payloadForMtu(mtu);
    } catch (_) {
      payloadSize = _defaultPayload;
    }
    return _TdConnection(
      peripheral: peripheral,
      dataStream: dataStream,
      atReplies: atReplies,
      payloadSize: payloadSize,
      subscribed: subscribed,
    );
  } catch (_) {
    await _disconnectPeripheral(peripheral, tdBl1ServiceUuid, subscribed);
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
  ) {
    _subscription = replies.listen(_onBytes, onError: _onError, onDone: _onDone);
  }

  final BlePeripheral _peripheral;
  final String _serviceUuid;
  final String _characteristicUuid;
  final Clock _clock;
  final Duration _timeout;
  late final StreamSubscription<Uint8List> _subscription;
  String _text = '';
  _AtPending? _pending;
  bool _stopped = false;

  Future<String> command(String command) async {
    if (_stopped) {
      throw StateError('The AT channel is closed.');
    }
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
        completer.completeError(TimeoutException('No reply to $command within $_timeout.'));
      }
    });
    _pending = _AtPending(completer, timer);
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
    _failPending(const BleLinkException('AT reply stream closed before the reply arrived.'), null);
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
