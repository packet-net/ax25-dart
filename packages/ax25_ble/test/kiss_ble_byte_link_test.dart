import 'dart:async';
import 'dart:typed_data';

import 'package:ax25_ble/ax25_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modem_host/modem_host.dart';

import 'fake_ble.dart';

Future<(KissBleByteLink, FakeBlePeripheral)> _connectedKiss({
  int negotiatedMtu = 23,
  Object? mtuError,
  bool writeWithResponse = true,
}) async {
  final peripheral = FakeBlePeripheral(
    deviceId: kissBleAdvert.deviceId,
    services: <BleGattService>[kissBleFakeService()],
    negotiatedMtu: negotiatedMtu,
    mtuError: mtuError,
  );
  final central = FakeBleCentral(
    scanDevices: <BleScannedDevice>[
      const BleScannedDevice(
          deviceId: 'other', name: 'Other', serviceUuids: <String>['00001800-0000-1000-8000-00805f9b34fb']),
      kissBleAdvert,
    ],
    connections: <FakeBlePeripheral>[peripheral],
  );
  final link = await KissBleByteLink.connect(
    central,
    writeWithResponse: writeWithResponse,
    clock: FakeClock(),
  );
  return (link, peripheral);
}

void main() {
  group('KISS-over-BLE connect', () {
    test('scans for the KISS service, discovers, subscribes RX and writes TX with response', () async {
      final peripheral = FakeBlePeripheral(
        deviceId: kissBleAdvert.deviceId,
        services: <BleGattService>[kissBleFakeService()],
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[kissBleAdvert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final link = await KissBleByteLink.connect(central, clock: clock);

      expect(link, isA<KissBleByteLink>());
      expect(central.scanServiceFilters.single, <String>[kissBleServiceUuid]);
      expect(central.connectDeviceIds, <String>[kissBleAdvert.deviceId]);
      expect(central.stopScanCalls, 1);
      expect(peripheral.discoverCalls, 1);
      expect(peripheral.subscribed, <String>[kissBleRxCharacteristicUuid]);
      expect(peripheral.requestMtuCalls, 1);
      expect(peripheral.lastRequestedMtu, 517);
      expect(clock.activeTimers, 0);

      await link.write(List<int>.generate(45, (int index) => index));
      expect(peripheral.writes.map((FakeWrite write) => write.data.length).toList(), <int>[20, 20, 5]);
      expect(peripheral.writes.every((FakeWrite write) => write.serviceUuid == kissBleServiceUuid), isTrue);
      expect(peripheral.writes.every((FakeWrite write) => write.characteristicUuid == kissBleTxCharacteristicUuid),
          isTrue);
      expect(peripheral.writes.every((FakeWrite write) => write.withResponse), isTrue);
      expect(
        peripheral.writes.expand((FakeWrite write) => write.data).toList(),
        List<int>.generate(45, (int index) => index),
      );
      await link.close();
    });

    test('writeWithoutResponse is used when requested', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) = await _connectedKiss(writeWithResponse: false);
      await link.write(<int>[1, 2, 3]);
      expect(peripheral.writes.single.withResponse, isFalse);
      await link.close();
    });

    test('chunks to the negotiated MTU payload', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) = await _connectedKiss(negotiatedMtu: 67);
      await link.write(List<int>.generate(130, (int index) => index));
      expect(peripheral.writes.map((FakeWrite write) => write.data.length).toList(), <int>[64, 64, 2]);
      await link.close();
    });

    test('MTU request failure falls back to 20-byte chunks', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) =
          await _connectedKiss(mtuError: UnsupportedError('MTU unsupported'));
      await link.write(List<int>.generate(25, (int index) => index));
      expect(peripheral.requestMtuCalls, 1);
      expect(peripheral.writes.map((FakeWrite write) => write.data.length).toList(), <int>[20, 5]);
      await link.close();
    });

    test('passes the scan filter and fails on scan timeout using the injected clock', () async {
      final central = FakeBleCentral();
      final clock = FakeClock();
      final future = KissBleByteLink.connect(
        central,
        scanTimeout: const Duration(seconds: 4),
        clock: clock,
      );
      final expectation = expectLater(future, throwsA(isA<TimeoutException>()));
      await settle();
      expect(central.scanServiceFilters.single, <String>[kissBleServiceUuid]);
      expect(clock.activeTimers, 1);
      clock.advance(const Duration(seconds: 4));
      await settle();
      await expectation;
      expect(central.stopScanCalls, 1);
      expect(central.connectDeviceIds, isEmpty);
      expect(clock.activeTimers, 0);
    });

    test('rejects invalid arguments before scanning', () {
      final central = FakeBleCentral();
      expect(
        () => KissBleByteLink.connect(central, scanTimeout: const Duration(milliseconds: -1)),
        throwsArgumentError,
      );
      expect(() => KissBleByteLink.connect(central, preferredMtu: 22), throwsArgumentError);
      expect(central.startScanCalls, 0);
    });

    test('missing characteristic fails and disconnects', () async {
      final peripheral = FakeBlePeripheral(
        deviceId: kissBleAdvert.deviceId,
        services: const <BleGattService>[
          BleGattService(
            uuid: kissBleServiceUuid,
            characteristicUuids: <String>[kissBleTxCharacteristicUuid],
          ),
        ],
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[kissBleAdvert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      await expectLater(
        KissBleByteLink.connect(central, clock: FakeClock()),
        throwsA(isA<BleLinkException>()),
      );
      expect(peripheral.disconnectCalls, 1);
      expect(peripheral.subscribed, isEmpty);
    });
  });

  group('KISS-over-BLE byte link', () {
    test('RX notifications feed input and are copied in order', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) = await _connectedKiss();
      final List<List<int>> received = <List<int>>[];
      final StreamSubscription<Uint8List> subscription = link.input.listen(
        (Uint8List chunk) => received.add(chunk.toList()),
      );
      final first = Uint8List.fromList(<int>[1, 2, 3]);
      peripheral.notify(kissBleServiceUuid, kissBleRxCharacteristicUuid, first);
      peripheral.notify(kissBleServiceUuid, kissBleRxCharacteristicUuid, <int>[4]);
      await settle();
      expect(received, <List<int>>[
        <int>[1, 2, 3],
        <int>[4],
      ]);
      await subscription.cancel();
      await link.close();
    });

    test('remote link loss closes input and reports closed once', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) = await _connectedKiss();
      final Completer<void> inputDone = Completer<void>();
      link.input.listen((_) {}, onDone: () => inputDone.complete());
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();

      peripheral.dropLink();
      peripheral.dropLink();
      await link.closed;
      await inputDone.future;
      await settle();

      expect(closedCount, 1);
      await expectLater(link.write(<int>[1]), throwsA(isA<StateError>()));
      await link.close();
      await settle();
      expect(closedCount, 1);
    });

    test('close is idempotent and unsubscribes RX before disconnecting', () async {
      final (KissBleByteLink link, FakeBlePeripheral peripheral) = await _connectedKiss();
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();

      await link.close();
      await link.close();
      await settle();

      expect(closedCount, 1);
      expect(peripheral.unsubscribed, <String>[kissBleRxCharacteristicUuid]);
      expect(peripheral.disconnectCalls, 1);
      expect(
        peripheral.lifecycle.sublist(peripheral.lifecycle.length - 2),
        <String>['unsubscribe:$kissBleRxCharacteristicUuid', 'disconnect'],
      );
      await expectLater(link.write(<int>[7]), throwsA(isA<StateError>()));
    });

    test('runs as the ByteLink under KissModem', () async {
      final peripheral = FakeBlePeripheral(
        deviceId: kissBleAdvert.deviceId,
        services: <BleGattService>[kissBleFakeService()],
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[kissBleAdvert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final link = await KissBleByteLink.connect(central, clock: FakeClock());
      final clock = FakeClock();
      final modem = KissModem(link: link, clock: clock);
      final List<ModemEvent> events = <ModemEvent>[];
      final subscription = modem.events.listen(events.add);
      await settle();

      expect(modem.setIdentity('M0LTE'), IdentityResult.accepted);
      final answer = modem.send(
        <int>[1, 2, 3],
        to: LinkAddress.fromAscii('BOB'),
        from: LinkAddress.fromAscii('M0LTE'),
        protocol: 0,
        tag: 7,
      );
      expect(answer, isA<SendAccepted>());
      await settle();

      final wire = peripheral.writes.expand((FakeWrite write) => write.data).toList();
      expect(
        wire,
        KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[1, 2, 3])),
      );
      final transmitted = events.whereType<TransmittedEvent>().single;
      expect(transmitted.tag, 7);

      peripheral.notify(
        kissBleServiceUuid,
        kissBleRxCharacteristicUuid,
        KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[9, 8, 7])),
      );
      await settle();
      final received = events.whereType<ReceivedEvent>().single;
      expect(received.datagram, <int>[9, 8, 7]);

      await modem.close();
      await settle();
      expect(peripheral.unsubscribed, <String>[kissBleRxCharacteristicUuid]);
      expect(peripheral.disconnectCalls, 1);
      await subscription.cancel();
    });
  });
}
