part of 'ble_links.dart';

// KISS over BLE service and characteristic UUIDs.
//
// Primary sources:
// - hessu/aprs-specs, BLE-KISS-API.md, "Magic UUID constants": service
//   00000001-ba2a-46c9-ae49-01b0961f68bb, TX write 00000002-ba2a-46c9-ae49-01b0961f68bb,
//   RX notify/read 00000003-ba2a-46c9-ae49-01b0961f68bb.
// - Mobilinkd's own open-source firmware: mobilinkd/tnc3-firmware
//   TNC/bm78_eeprom.cpp and mobilinkd/tnc4-firmware Core/TNC/bm78_eeprom.cpp,
//   EEPROM records 0x0360, 0x0370 and 0x0380, which store the same three UUIDs.
// - Mobilinkd's iOS configuration app, mobilinkd/iosTncConfig
//   "Mobilinkd TNC Config/UUIDKey.swift", which names the same three UUIDs.

/// The KISS-over-BLE service advertised by Mobilinkd TNCs and other radios.
const String kissBleServiceUuid = '00000001-ba2a-46c9-ae49-01b0961f68bb';

/// KISS data from the TNC to the host, notifications on UUID 00000003.
const String kissBleRxCharacteristicUuid = '00000003-ba2a-46c9-ae49-01b0961f68bb';

/// KISS data from the host to the TNC, write on UUID 00000002.
const String kissBleTxCharacteristicUuid = '00000002-ba2a-46c9-ae49-01b0961f68bb';

/// A [ByteLink] over the generic KISS-over-BLE service.
///
/// The link scans for a peripheral advertising [kissBleServiceUuid], connects,
/// discovers that service, subscribes to the RX characteristic for incoming
/// KISS bytes and writes outgoing bytes to the TX characteristic in chunks of
/// the negotiated ATT payload (20 bytes by default).
///
/// Writes use write with response by default, as the BLE-KISS API describes
/// the TX characteristic ("Write KISS data, response"). Pass
/// `writeWithResponse: false` for a device that wants write without response.
final class KissBleByteLink extends BleByteLinkBase {
  KissBleByteLink._({
    required super.peripheral,
    required super.serviceUuid,
    required super.txCharacteristicUuid,
    required super.dataStream,
    required super.subscribedCharacteristics,
    required super.chunkSize,
    required super.writeWithResponse,
  });

  /// Scans, connects and discovers the KISS-over-BLE service.
  ///
  /// Throws [ArgumentError] for an invalid duration or MTU, [TimeoutException]
  /// if no device is seen before [scanTimeout], and [BleLinkException] if the
  /// service or one of its characteristics is missing.
  static Future<KissBleByteLink> connect(
    BleBackend central, {
    bool writeWithResponse = true,
    Duration scanTimeout = const Duration(seconds: 10),
    Duration connectTimeout = const Duration(seconds: 10),
    int preferredMtu = 517,
    Clock? clock,
  }) {
    _validateDuration(scanTimeout, 'scanTimeout');
    _validateDuration(connectTimeout, 'connectTimeout');
    _validateMtu(preferredMtu);
    return _connectKiss(
      central,
      writeWithResponse: writeWithResponse,
      scanTimeout: scanTimeout,
      connectTimeout: connectTimeout,
      preferredMtu: preferredMtu,
      clock: clock ?? SystemClock(),
    );
  }
}

Future<KissBleByteLink> _connectKiss(
  BleBackend central, {
  required bool writeWithResponse,
  required Duration scanTimeout,
  required Duration connectTimeout,
  required int preferredMtu,
  required Clock clock,
}) async {
  final device = await _scanFirst(
    central,
    withServices: const <String>[kissBleServiceUuid],
    matches: (BleScannedDevice device) => true,
    timeout: scanTimeout,
    clock: clock,
    what: 'KISS-over-BLE device',
  );
  final peripheral = await central.connect(device.deviceId, timeout: connectTimeout);
  final subscribed = <String>[];
  try {
    final services = await peripheral.discoverServices();
    final service = _requireService(services, kissBleServiceUuid, 'KISS over BLE');
    _requireCharacteristic(service, kissBleTxCharacteristicUuid, 'KISS over BLE data out');
    _requireCharacteristic(service, kissBleRxCharacteristicUuid, 'KISS over BLE data in');
    final dataStream = await peripheral.subscribeNotifications(kissBleServiceUuid, kissBleRxCharacteristicUuid);
    subscribed.add(kissBleRxCharacteristicUuid);
    var payloadSize = _defaultPayload;
    try {
      final mtu = await peripheral.requestMtu(preferredMtu);
      payloadSize = _payloadForMtu(mtu);
    } catch (_) {
      payloadSize = _defaultPayload;
    }
    return KissBleByteLink._(
      peripheral: peripheral,
      serviceUuid: kissBleServiceUuid,
      txCharacteristicUuid: kissBleTxCharacteristicUuid,
      dataStream: dataStream,
      subscribedCharacteristics: subscribed,
      chunkSize: payloadSize,
      writeWithResponse: writeWithResponse,
    );
  } catch (_) {
    await _disconnectPeripheral(peripheral, kissBleServiceUuid, subscribed);
    rethrow;
  }
}
