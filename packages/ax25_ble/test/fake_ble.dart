import 'dart:async';
import 'dart:typed_data';

import 'package:ax25_ble/ax25_ble.dart';

final class FakeWrite {
  FakeWrite({
    required this.serviceUuid,
    required this.characteristicUuid,
    required this.data,
    required this.withResponse,
  });

  final String serviceUuid;
  final String characteristicUuid;
  final List<int> data;
  final bool withResponse;

  String get text => String.fromCharCodes(data);
}

typedef FakeWriteHook = FutureOr<void> Function(FakeBlePeripheral peripheral, FakeWrite write);

class FakeBlePeripheral implements BlePeripheral {
  FakeBlePeripheral({
    this.deviceId = 'device-1',
    List<BleGattService>? services,
    this.negotiatedMtu = 23,
    this.mtuError,
    this.discoverError,
    this.writeHook,
  }) : services = services ?? const <BleGattService>[];

  @override
  final String deviceId;

  final List<BleGattService> services;
  int negotiatedMtu;
  Object? mtuError;
  Object? discoverError;
  FakeWriteHook? writeHook;

  final List<FakeWrite> writes = <FakeWrite>[];
  final List<String> subscribed = <String>[];
  final List<String> unsubscribed = <String>[];
  final List<String> lifecycle = <String>[];
  int discoverCalls = 0;
  int requestMtuCalls = 0;
  int? lastRequestedMtu;
  int disconnectCalls = 0;
  bool _connected = true;
  bool _droppedReported = false;

  bool holdWrites = false;
  bool failNextWrite = false;
  final List<Completer<void>> _heldWrites = <Completer<void>>[];

  final Map<String, StreamController<Uint8List>> _notifications = <String, StreamController<Uint8List>>{};
  final StreamController<BleDisconnectEvent> _disconnects = StreamController<BleDisconnectEvent>.broadcast();

  bool get isConnected => _connected;

  int get heldWriteCount => _heldWrites.length;

  String _key(String serviceUuid, String characteristicUuid) => '$serviceUuid|$characteristicUuid';

  StreamController<Uint8List> _controllerFor(String serviceUuid, String characteristicUuid) {
    return _notifications.putIfAbsent(
      _key(serviceUuid, characteristicUuid),
      () => StreamController<Uint8List>.broadcast(),
    );
  }

  bool _hasCharacteristic(String serviceUuid, String characteristicUuid) {
    for (final service in services) {
      if (service.uuid == serviceUuid && service.characteristicUuids.contains(characteristicUuid)) {
        return true;
      }
    }
    return false;
  }

  @override
  Stream<BleDisconnectEvent> get disconnects => _disconnects.stream;

  @override
  Future<List<BleGattService>> discoverServices() async {
    discoverCalls++;
    final error = discoverError;
    if (error != null) {
      throw error;
    }
    return List<BleGattService>.of(services);
  }

  @override
  Future<Stream<Uint8List>> subscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  ) async {
    if (!_connected) {
      throw StateError('Not connected.');
    }
    if (!_hasCharacteristic(serviceUuid, characteristicUuid)) {
      throw StateError('No characteristic $characteristicUuid in $serviceUuid.');
    }
    subscribed.add(characteristicUuid);
    lifecycle.add('subscribe:$characteristicUuid');
    return _controllerFor(serviceUuid, characteristicUuid).stream;
  }

  @override
  Future<void> unsubscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  ) async {
    unsubscribed.add(characteristicUuid);
    lifecycle.add('unsubscribe:$characteristicUuid');
  }

  @override
  Future<void> write(
    String serviceUuid,
    String characteristicUuid,
    List<int> data, {
    required bool withResponse,
  }) async {
    if (!_connected) {
      throw StateError('Not connected.');
    }
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Simulated write failure.');
    }
    final write = FakeWrite(
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid,
      data: List<int>.of(data),
      withResponse: withResponse,
    );
    writes.add(write);
    if (holdWrites) {
      final completer = Completer<void>();
      _heldWrites.add(completer);
      await completer.future;
      if (!_connected) {
        throw StateError('Not connected.');
      }
    }
    final hook = writeHook;
    if (hook != null) {
      await hook(this, write);
    }
  }

  @override
  Future<int> requestMtu(int expectedMtu) async {
    if (!_connected) {
      throw StateError('Not connected.');
    }
    requestMtuCalls++;
    lastRequestedMtu = expectedMtu;
    final error = mtuError;
    if (error != null) {
      throw error;
    }
    return negotiatedMtu;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    lifecycle.add('disconnect');
    final wasConnected = _connected;
    _connected = false;
    for (final held in List<Completer<void>>.of(_heldWrites)) {
      if (!held.isCompleted) {
        held.completeError(StateError('The BLE link disconnected.'));
      }
    }
    _heldWrites.clear();
    if (wasConnected && !_droppedReported && !_disconnects.isClosed) {
      _droppedReported = true;
      _disconnects.add(const BleDisconnectEvent());
    }
  }

  void releaseNextWrite() {
    if (_heldWrites.isEmpty) {
      throw StateError('No held write.');
    }
    final completer = _heldWrites.removeAt(0);
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void releaseAllWrites() {
    while (_heldWrites.isNotEmpty) {
      releaseNextWrite();
    }
  }

  void notify(String serviceUuid, String characteristicUuid, List<int> bytes) {
    final controller = _notifications[_key(serviceUuid, characteristicUuid)];
    if (controller != null && !controller.isClosed) {
      controller.add(Uint8List.fromList(bytes));
    }
  }

  void dropLink({Object? error}) {
    _connected = false;
    _droppedReported = true;
    if (!_disconnects.isClosed) {
      _disconnects.add(BleDisconnectEvent(error: error));
    }
    for (final held in List<Completer<void>>.of(_heldWrites)) {
      if (!held.isCompleted) {
        held.completeError(StateError('The BLE link was lost.'));
      }
    }
    _heldWrites.clear();
  }
}

class FakeBleCentral implements BleBackend {
  FakeBleCentral({
    List<BleScannedDevice>? scanDevices,
    List<FakeBlePeripheral>? connections,
    this.startScanError,
    this.connectError,
    this.stopScanError,
  })  : scanDevices = scanDevices ?? <BleScannedDevice>[],
        _connections = connections ?? <FakeBlePeripheral>[];

  final List<BleScannedDevice> scanDevices;
  final List<FakeBlePeripheral> _connections;

  final StreamController<BleScannedDevice> _scanResults = StreamController<BleScannedDevice>.broadcast();

  final List<List<String>> scanServiceFilters = <List<String>>[];
  final List<String?> scanNamePrefixes = <String?>[];
  final List<String> connectDeviceIds = <String>[];
  int startScanCalls = 0;
  int stopScanCalls = 0;
  Object? startScanError;
  Object? connectError;
  Object? stopScanError;

  @override
  Stream<BleScannedDevice> get scanResults => _scanResults.stream;

  @override
  Future<void> startScan({
    List<String> withServices = const <String>[],
    String? namePrefix,
  }) async {
    startScanCalls++;
    scanServiceFilters.add(List<String>.of(withServices));
    scanNamePrefixes.add(namePrefix);
    final error = startScanError;
    if (error != null) {
      throw error;
    }
    for (final device in scanDevices) {
      if (withServices.isNotEmpty && !withServices.any(device.serviceUuids.contains)) {
        continue;
      }
      if (namePrefix != null && !(device.name ?? '').startsWith(namePrefix)) {
        continue;
      }
      _scanResults.add(device);
    }
  }

  @override
  Future<void> stopScan() async {
    stopScanCalls++;
    final error = stopScanError;
    if (error != null) {
      throw error;
    }
  }

  void emitScan(BleScannedDevice device) {
    _scanResults.add(device);
  }

  @override
  Future<BlePeripheral> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    connectDeviceIds.add(deviceId);
    final error = connectError;
    if (error != null) {
      throw error;
    }
    if (_connections.isEmpty) {
      throw StateError('No fake peripheral queued for $deviceId.');
    }
    return _connections.removeAt(0);
  }
}

BleGattService tdBl1FakeService() => const BleGattService(
      uuid: tdBl1ServiceUuid,
      characteristicUuids: <String>[
        tdBl1RxCharacteristicUuid,
        tdBl1TxCharacteristicUuid,
        tdBl1AtReplyCharacteristicUuid,
        tdBl1AtCommandCharacteristicUuid,
      ],
    );

BleGattService kissBleFakeService() => const BleGattService(
      uuid: kissBleServiceUuid,
      characteristicUuids: <String>[
        kissBleRxCharacteristicUuid,
        kissBleTxCharacteristicUuid,
      ],
    );

const BleScannedDevice tdBl1Advert = BleScannedDevice(
  deviceId: 'td-bl1-mac',
  name: tdBl1AdvertisedName,
  serviceUuids: <String>[tdBl1ServiceUuid],
);

const BleScannedDevice kissBleAdvert = BleScannedDevice(
  deviceId: 'kiss-ble-id',
  name: 'TNC4 Mobilinkd',
  serviceUuids: <String>[kissBleServiceUuid],
);

typedef FakeReplyChunker = List<List<int>> Function(String reply);

final class FakeTdBl1Device {
  FakeTdBl1Device({
    this.baudRate = 115200,
    this.replyChunker,
    this.ignoreBaudSet = false,
    this.resetDropsLink = true,
    this.rstWriteFails = false,
    this.replyToBaudQuery = true,
  });

  int baudRate;
  int? _pendingBaudRate;
  final List<String> commands = <String>[];
  FakeReplyChunker? replyChunker;
  bool ignoreBaudSet;
  bool resetDropsLink;
  bool rstWriteFails;
  bool replyToBaudQuery;

  static const Map<int, int> _rateForCode = <int, int>{
    2: 9600,
    5: 38400,
    6: 57600,
    7: 115200,
  };

  FakeBlePeripheral newPeripheral({String deviceId = 'td-bl1-mac'}) {
    late final FakeBlePeripheral peripheral;
    peripheral = FakeBlePeripheral(
      deviceId: deviceId,
      services: <BleGattService>[tdBl1FakeService()],
      writeHook: (FakeBlePeripheral p, FakeWrite write) {
        if (write.characteristicUuid != tdBl1AtCommandCharacteristicUuid) {
          return;
        }
        final raw = write.text;
        commands.add(raw);
        final command = raw.trim();
        if (command == 'AT+BAUD?') {
          if (!replyToBaudQuery) {
            return;
          }
          _sendAtReply(peripheral, '+BAUD: ${baudRate}bps\r\nOK');
          return;
        }
        if (command.startsWith('AT+BAUD=')) {
          final code = int.tryParse(command.substring('AT+BAUD='.length));
          if (code != null && _rateForCode.containsKey(code)) {
            _pendingBaudRate = _rateForCode[code];
          }
          return;
        }
        if (command == 'AT+RST') {
          if (!ignoreBaudSet && _pendingBaudRate != null) {
            baudRate = _pendingBaudRate!;
            _pendingBaudRate = null;
          }
          if (resetDropsLink) {
            peripheral.dropLink();
          }
          if (rstWriteFails) {
            throw StateError('Write failed as the dongle reset.');
          }
        }
      },
    );
    return peripheral;
  }

  void _sendAtReply(FakeBlePeripheral peripheral, String reply) {
    final chunks = replyChunker?.call(reply) ?? <List<int>>[reply.codeUnits];
    for (final chunk in chunks) {
      peripheral.notify(tdBl1ServiceUuid, tdBl1AtReplyCharacteristicUuid, chunk);
    }
  }
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
