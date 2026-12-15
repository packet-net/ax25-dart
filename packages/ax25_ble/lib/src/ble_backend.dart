/// The small Bluetooth LE interface the byte links are built on.
///
/// `UniversalBleCentral` in `universal_ble_central.dart` implements it with the
/// `universal_ble` plugin. Tests implement it with a fake peripheral, so link
/// logic runs with no plugin and no hardware.
library;

import 'dart:async';
import 'dart:typed_data';

/// A device reported by a BLE scan.
final class BleScannedDevice {
  const BleScannedDevice({
    required this.deviceId,
    this.name,
    this.serviceUuids = const <String>[],
  });

  /// The platform device identifier (MAC address on Android, UUID on iOS).
  final String deviceId;

  /// The advertised name, or null when the advertisement carries none.
  final String? name;

  /// Advertised service UUIDs in lower-case 128-bit form.
  final List<String> serviceUuids;
}

/// A GATT characteristic and the write properties the link needs.
final class BleGattCharacteristic {
  const BleGattCharacteristic({
    required this.uuid,
    this.write = false,
    this.writeWithoutResponse = false,
  });

  /// The characteristic UUID in lower-case 128-bit form.
  final String uuid;

  /// True when the characteristic advertises write with response.
  final bool write;

  /// True when the characteristic advertises write without response.
  final bool writeWithoutResponse;
}

/// A GATT service and its characteristics.
final class BleGattService {
  const BleGattService({
    required this.uuid,
    required this.characteristics,
  });

  /// The service UUID in lower-case 128-bit form.
  final String uuid;

  /// The characteristics in lower-case 128-bit form.
  final List<BleGattCharacteristic> characteristics;
}

/// A disconnection event from a connected peripheral.
final class BleDisconnectEvent {
  const BleDisconnectEvent({this.error});

  /// The platform error that caused the drop, or null when none was reported.
  final Object? error;
}

/// A BLE central: scanning and connecting.
abstract interface class BleBackend {
  /// Scan results, including devices seen before [startScan] was called.
  ///
  /// Broadcast stream. Subscribe before calling [startScan] so the first
  /// results are not missed.
  Stream<BleScannedDevice> get scanResults;

  /// Starts a scan, optionally filtered by advertised service UUIDs or a
  /// name prefix.
  Future<void> startScan({
    List<String> withServices = const <String>[],
    String? namePrefix,
  });

  /// Stops a running scan.
  Future<void> stopScan();

  /// Connects to [deviceId] and returns the connected peripheral.
  Future<BlePeripheral> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 10),
  });
}

/// One connected BLE peripheral.
abstract interface class BlePeripheral {
  /// The platform device identifier.
  String get deviceId;

  /// Discovers the primary GATT services and their characteristics.
  Future<List<BleGattService>> discoverServices();

  /// Enables notifications on a characteristic and returns the value stream.
  ///
  /// The stream emits raw characteristic values as they arrive. Call
  /// [unsubscribeNotifications] before [disconnect] to tear it down cleanly.
  Future<Stream<Uint8List>> subscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  );

  /// Stops notifications on a characteristic.
  Future<void> unsubscribeNotifications(
    String serviceUuid,
    String characteristicUuid,
  );

  /// Writes [data] to a characteristic, with or without an ATT response.
  Future<void> write(
    String serviceUuid,
    String characteristicUuid,
    List<int> data, {
    required bool withResponse,
  });

  /// Requests an ATT MTU and returns the negotiated MTU.
  Future<int> requestMtu(int expectedMtu);

  /// Emits when the connection drops.
  Stream<BleDisconnectEvent> get disconnects;

  /// Closes the connection.
  Future<void> disconnect();
}
