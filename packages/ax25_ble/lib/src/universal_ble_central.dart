/// `universal_ble` implementation of [BleBackend] and [BlePeripheral].
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:universal_ble/universal_ble.dart';

import 'ble_backend.dart';

/// A [BleBackend] backed by the `universal_ble` Flutter plugin.
///
/// Plugin choice and licence evidence are recorded in the package README.
/// Link logic talks only to [BleBackend] and [BlePeripheral], so tests never
/// load this class or the plugin.
final class UniversalBleCentral implements BleBackend {
  UniversalBleCentral();

  @override
  Stream<BleScannedDevice> get scanResults => UniversalBle.scanStream.map((BleDevice device) => BleScannedDevice(
        deviceId: device.deviceId,
        name: device.name,
        serviceUuids: List<String>.unmodifiable(device.services),
      ));

  @override
  Future<void> startScan({
    List<String> withServices = const <String>[],
    String? namePrefix,
  }) {
    return UniversalBle.startScan(
      scanFilter: ScanFilter(
        withServices: List<String>.of(withServices),
        withNamePrefix: namePrefix == null ? const <String>[] : <String>[namePrefix],
      ),
    );
  }

  @override
  Future<void> stopScan() => UniversalBle.stopScan();

  @override
  Future<BlePeripheral> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (timeout.isNegative) {
      throw ArgumentError.value(timeout, 'timeout', 'A connect timeout must not be negative.');
    }
    final peripheral = _UniversalBlePeripheral(deviceId);
    peripheral._listen();
    try {
      await UniversalBle.connect(deviceId, timeout: timeout);
    } catch (_) {
      await peripheral._discard();
      rethrow;
    }
    return peripheral;
  }
}

final class _UniversalBlePeripheral implements BlePeripheral {
  _UniversalBlePeripheral(this._deviceId);

  final String _deviceId;
  final StreamController<BleDisconnectEvent> _disconnects = StreamController<BleDisconnectEvent>.broadcast();
  StreamSubscription<BleConnectionChange>? _connectionSubscription;

  void _listen() {
    _connectionSubscription = UniversalBle.connectionChangeStream(_deviceId).listen(
      (BleConnectionChange change) {
        if (!change.isConnected) {
          _addDisconnect(BleDisconnectEvent(error: change.error ?? change.errorCode));
        }
      },
      onError: (Object error) {
        _addDisconnect(BleDisconnectEvent(error: error));
      },
    );
  }

  void _addDisconnect(BleDisconnectEvent event) {
    if (!_disconnects.isClosed) {
      _disconnects.add(event);
    }
  }

  Future<void> _discard() async {
    await _connectionSubscription?.cancel();
    _connectionSubscription = null;
    if (!_disconnects.isClosed) {
      await _disconnects.close();
    }
  }

  @override
  String get deviceId => _deviceId;

  @override
  Future<List<BleGattService>> discoverServices() async {
    final services = await UniversalBle.discoverServices(_deviceId);
    return services
        .map(
          (BleService service) => BleGattService(
            uuid: service.uuid,
            characteristics: List<BleGattCharacteristic>.unmodifiable(
              service.characteristics.map(
                (BleCharacteristic characteristic) => BleGattCharacteristic(
                  uuid: characteristic.uuid,
                  write: characteristic.properties.contains(CharacteristicProperty.write),
                  writeWithoutResponse: characteristic.properties.contains(CharacteristicProperty.writeWithoutResponse),
                ),
              ),
            ),
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<Stream<Uint8List>> subscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  ) async {
    await UniversalBle.subscribeNotifications(_deviceId, serviceUuid, characteristicUuid);
    return UniversalBle.characteristicValueStream(
      _deviceId,
      characteristicUuid,
      serviceId: serviceUuid,
    );
  }

  @override
  Future<void> unsubscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  ) {
    return UniversalBle.unsubscribe(_deviceId, serviceUuid, characteristicUuid);
  }

  @override
  Future<void> write(
    String serviceUuid,
    String characteristicUuid,
    List<int> data, {
    required bool withResponse,
  }) {
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    return UniversalBle.write(
      _deviceId,
      serviceUuid,
      characteristicUuid,
      bytes,
      withoutResponse: !withResponse,
    );
  }

  @override
  Future<int> requestMtu(int expectedMtu) => UniversalBle.requestMtu(_deviceId, expectedMtu);

  @override
  Stream<BleDisconnectEvent> get disconnects => _disconnects.stream;

  @override
  Future<void> disconnect() async {
    try {
      await UniversalBle.disconnect(_deviceId);
    } finally {
      await _discard();
    }
  }
}
