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
/// the negotiated ATT payload (20 bytes by default, capped at the 512-byte ATT
/// value limit).
///
/// The BLE-KISS API specification labels the TX characteristic "Write KISS
/// data, response", while Mobilinkd's `iosTncConfig` comments it "(Property =
/// Write without response)" and its `BleWriteQueue` writes with
/// `.withoutResponse`; TNC3/TNC4 firmware advertises both write modes. This
/// link uses write without response when the TX characteristic advertises that
/// property, and write with response otherwise.
final class KissBleByteLink extends BleByteLinkBase {
  KissBleByteLink._({
    required super.peripheral,
    required super.serviceUuid,
    required super.txCharacteristicUuid,
    required super.dataStream,
    required super.subscribedCharacteristics,
    required super.chunkSize,
    required super.writeWithResponse,
    required super.clock,
    required super.closeTimeout,
    required super.disposeData,
  });

  /// Scans, connects and discovers the KISS-over-BLE service.
  ///
  /// Throws [ArgumentError] for an invalid duration or MTU,
  /// [TimeoutException] if no device is seen before [scanTimeout],
  /// [BleLinkException] if the service or a characteristic is missing or the
  /// link drops during setup.
  static Future<KissBleByteLink> connect(
    BleBackend central, {
    Duration scanTimeout = const Duration(seconds: 10),
    Duration connectTimeout = const Duration(seconds: 10),
    Duration closeTimeout = const Duration(seconds: 5),
    int preferredMtu = 517,
    Clock? clock,
  }) {
    _validateDuration(scanTimeout, 'scanTimeout');
    _validateDuration(connectTimeout, 'connectTimeout');
    _validateDuration(closeTimeout, 'closeTimeout');
    _validateMtu(preferredMtu);
    return _connectKiss(
      central,
      scanTimeout: scanTimeout,
      connectTimeout: connectTimeout,
      closeTimeout: closeTimeout,
      preferredMtu: preferredMtu,
      clock: clock ?? SystemClock(),
    );
  }
}

Future<KissBleByteLink> _connectKiss(
  BleBackend central, {
  required Duration scanTimeout,
  required Duration connectTimeout,
  required Duration closeTimeout,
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
  final watch = _SetupWatch(peripheral, 'KISS over BLE');
  final subscribed = <String>[];
  _DataBuffer? data;
  try {
    final services = await peripheral.discoverServices();
    watch.check();
    final service = _requireService(services, kissBleServiceUuid, 'KISS over BLE');
    final txCharacteristic = _requireCharacteristic(service, kissBleTxCharacteristicUuid, 'KISS over BLE data out');
    _requireCharacteristic(service, kissBleRxCharacteristicUuid, 'KISS over BLE data in');
    final rawData = await peripheral.subscribeNotifications(kissBleServiceUuid, kissBleRxCharacteristicUuid);
    subscribed.add(kissBleRxCharacteristicUuid);
    watch.check();
    data = _DataBuffer(rawData);
    var payloadSize = _defaultPayload;
    try {
      final mtu = await peripheral.requestMtu(preferredMtu);
      payloadSize = _payloadForMtu(mtu);
    } catch (_) {
      if (watch.hasDropped) {
        throw watch.dropException;
      }
      payloadSize = _defaultPayload;
    }
    watch.check();
    final link = KissBleByteLink._(
      peripheral: peripheral,
      serviceUuid: kissBleServiceUuid,
      txCharacteristicUuid: kissBleTxCharacteristicUuid,
      dataStream: data.stream,
      subscribedCharacteristics: subscribed,
      chunkSize: payloadSize,
      writeWithResponse: !txCharacteristic.writeWithoutResponse,
      clock: clock,
      closeTimeout: closeTimeout,
      disposeData: data.dispose,
    );
    unawaited(watch.dispose());
    return link;
  } catch (_) {
    await watch.dispose();
    if (data != null) {
      await data.dispose();
    }
    await _disconnectPeripheral(peripheral, kissBleServiceUuid, subscribed);
    if (watch.hasDropped) {
      throw watch.dropException;
    }
    rethrow;
  }
}
