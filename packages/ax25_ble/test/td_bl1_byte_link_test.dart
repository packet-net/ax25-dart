import 'dart:async';
import 'dart:typed_data';

import 'package:ax25_ble/ax25_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modem_host/modem_host.dart';

import 'fake_ble.dart';

Future<({TdBl1ByteLink link, FakeBlePeripheral peripheral, FakeClock clock})> _connectedTd({
  int negotiatedMtu = 23,
  Object? mtuError,
  Duration closeTimeout = const Duration(seconds: 5),
}) async {
  final device = FakeTdBl1Device();
  final peripheral = device.newPeripheral();
  peripheral.negotiatedMtu = negotiatedMtu;
  peripheral.mtuError = mtuError;
  final central = FakeBleCentral(
    scanDevices: <BleScannedDevice>[
      const BleScannedDevice(deviceId: 'other', name: 'EL30-KIT', serviceUuids: <String>[tdService]),
      tdBl1Advert,
    ],
    connections: <FakeBlePeripheral>[peripheral],
  );
  final clock = FakeClock();
  final link = await TdBl1ByteLink.connect(central, clock: clock, closeTimeout: closeTimeout);
  return (link: link, peripheral: peripheral, clock: clock);
}

List<FakeWrite> _dataWrites(FakeBlePeripheral peripheral) =>
    peripheral.writes.where((FakeWrite write) => write.characteristicUuid == tdTx).toList(growable: false);

void main() {
  group('TD-BL-1 connect', () {
    test('pins the service and characteristic UUIDs', () {
      expect(tdBl1ServiceUuid, '0000ff00-0000-1000-8000-00805f9b34fb');
      expect(tdBl1RxCharacteristicUuid, '0000ff01-0000-1000-8000-00805f9b34fb');
      expect(tdBl1TxCharacteristicUuid, '0000ff02-0000-1000-8000-00805f9b34fb');
      expect(tdBl1AtReplyCharacteristicUuid, '0000ff21-0000-1000-8000-00805f9b34fb');
      expect(tdBl1AtCommandCharacteristicUuid, '0000ff22-0000-1000-8000-00805f9b34fb');
    });

    test('scans by advertised name and skips the reset when the rate already matches', () async {
      final device = FakeTdBl1Device(baudRate: 115200);
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[
          const BleScannedDevice(deviceId: 'other', name: 'EL30-KIT', serviceUuids: <String>[tdService]),
          tdBl1Advert,
        ],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final link = await TdBl1ByteLink.connect(central, clock: clock);

      expect(link, isA<TdBl1ByteLink>());
      expect(central.startScanCalls, 1);
      expect(central.scanServiceFilters.single, isEmpty);
      expect(central.scanNamePrefixes.single, tdAdvertisedName);
      expect(central.stopScanCalls, 1);
      expect(central.connectDeviceIds, <String>[tdBl1Advert.deviceId]);
      expect(peripheral.discoverCalls, 1);
      expect(peripheral.subscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.requestMtuCalls, 1);
      expect(peripheral.lastRequestedMtu, 517);
      expect(peripheral.writes, hasLength(1));
      final atWrite = peripheral.writes.single;
      expect(atWrite.serviceUuid, tdService);
      expect(atWrite.characteristicUuid, tdAtCommand);
      expect(atWrite.withResponse, isTrue);
      expect(atWrite.text, 'AT+BAUD?\r\n');
      expect(peripheral.disconnectCalls, 0);
      expect(clock.activeTimers, 0);

      await link.close();
    });

    test('connects directly to a chosen device id without scanning', () async {
      final device = FakeTdBl1Device(baudRate: 115200);
      final peripheral = device.newPeripheral(deviceId: 'td-bl1-b');
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[
          const BleScannedDevice(deviceId: 'td-bl1-a', name: tdAdvertisedName, serviceUuids: <String>[tdService]),
          const BleScannedDevice(deviceId: 'td-bl1-b', name: tdAdvertisedName, serviceUuids: <String>[tdService]),
        ],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final link = await TdBl1ByteLink.connect(
        central,
        deviceId: 'td-bl1-b',
        clock: FakeClock(),
      );

      expect(central.startScanCalls, 0);
      expect(central.stopScanCalls, 0);
      expect(central.connectDeviceIds, <String>['td-bl1-b']);
      expect(peripheral.writes.single.text, 'AT+BAUD?\r\n');
      await link.close();
    });

    for (final MapEntry<int, int> entry in const <int, int>{9600: 2, 38400: 5, 57600: 6, 115200: 7}.entries) {
      test('sets baud ${entry.key} with code ${entry.value}, resets on the clock, reconnects and confirms', () async {
        final device = FakeTdBl1Device(baudRate: entry.key == 115200 ? 9600 : 115200);
        final first = device.newPeripheral();
        final second = device.newPeripheral();
        final central = FakeBleCentral(
          scanDevices: <BleScannedDevice>[tdBl1Advert],
          connections: <FakeBlePeripheral>[first, second],
        );
        final clock = FakeClock();
        final future = TdBl1ByteLink.connect(central, baudRate: entry.key, clock: clock);
        await settle();

        expect(device.commands, <String>['AT+BAUD?\r\n', 'AT+BAUD=${entry.value}\r\n']);
        expect(central.connectDeviceIds, <String>[tdBl1Advert.deviceId]);
        expect(clock.activeTimers, 1);

        clock.advance(const Duration(milliseconds: 299));
        await settle();
        expect(device.commands, isNot(contains('AT+RST\r\n')));

        clock.advance(const Duration(milliseconds: 1));
        await settle();
        expect(device.commands, <String>['AT+BAUD?\r\n', 'AT+BAUD=${entry.value}\r\n', 'AT+RST\r\n']);
        expect(first.disconnectCalls, 1);
        expect(central.connectDeviceIds, hasLength(1));
        expect(clock.activeTimers, 1);

        clock.advance(const Duration(seconds: 6) - const Duration(milliseconds: 1));
        await settle();
        expect(central.connectDeviceIds, hasLength(1));

        clock.advance(const Duration(milliseconds: 1));
        await settle();
        expect(central.connectDeviceIds, <String>[tdBl1Advert.deviceId, tdBl1Advert.deviceId]);
        final link = await future;
        expect(device.baudRate, entry.key);
        expect(device.commands, <String>[
          'AT+BAUD?\r\n',
          'AT+BAUD=${entry.value}\r\n',
          'AT+RST\r\n',
          'AT+BAUD?\r\n',
        ]);
        expect(
          first.writes
              .where((FakeWrite write) => write.characteristicUuid == tdAtCommand)
              .every((FakeWrite write) => write.withResponse),
          isTrue,
        );
        expect(second.subscribed, <String>[tdRx, tdAtReply]);
        expect(second.writes.single.characteristicUuid, tdAtCommand);
        expect(second.writes.single.text, 'AT+BAUD?\r\n');
        expect(second.writes.single.withResponse, isTrue);
        expect(first.unsubscribed, isEmpty);
        expect(second.disconnectCalls, 0);
        expect(clock.activeTimers, 0);

        await link.close();
      });
    }

    test('tolerates an AT+RST write failing because the dongle dropped the link', () async {
      final device = FakeTdBl1Device(baudRate: 115200, rstWriteFails: true);
      final first = device.newPeripheral();
      final second = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[first, second],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, baudRate: 9600, clock: clock);
      await settle();
      clock.advance(const Duration(milliseconds: 300));
      await settle();
      clock.advance(const Duration(seconds: 6));
      await settle();
      final link = await future;

      expect(device.commands, <String>['AT+BAUD?\r\n', 'AT+BAUD=2\r\n', 'AT+RST\r\n', 'AT+BAUD?\r\n']);
      expect(device.baudRate, 9600);
      expect(central.connectDeviceIds, hasLength(2));
      await link.close();
    });

    test('fails when the rate after reset does not confirm', () async {
      final device = FakeTdBl1Device(baudRate: 115200, ignoreBaudSet: true);
      final first = device.newPeripheral();
      final second = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[first, second],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, baudRate: 9600, clock: clock);
      final expectation = expectLater(future, throwsA(isA<BleLinkException>()));
      await settle();
      clock.advance(const Duration(milliseconds: 300));
      await settle();
      clock.advance(const Duration(seconds: 6));
      await settle();
      await expectation;

      expect(second.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(second.disconnectCalls, 1);
      expect(first.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
    });

    test('a failed reconnect after reset reports the plain did-not-come-back line', () async {
      final device = FakeTdBl1Device(baudRate: 115200);
      final first = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[first],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, baudRate: 9600, clock: clock);
      final expectation = expectLater(
        future,
        throwsA(
          isA<BleLinkException>().having(
            (BleLinkException error) => error.message,
            'message',
            'TD-BL-1 did not come back after the baud change.',
          ),
        ),
      );
      await settle();
      clock.advance(const Duration(milliseconds: 300));
      await settle();
      clock.advance(const Duration(seconds: 6));
      await settle();
      await expectation;

      expect(central.connectDeviceIds, <String>[tdBl1Advert.deviceId, tdBl1Advert.deviceId]);
      expect(first.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
    });

    test('a drop during the AT exchange is reported as a drop, not an AT timeout', () async {
      late final FakeBlePeripheral peripheral;
      peripheral = FakeBlePeripheral(
        deviceId: tdBl1Advert.deviceId,
        services: <BleGattService>[tdBl1FakeService()],
        writeHook: (FakeBlePeripheral p, FakeWrite write) {
          if (write.characteristicUuid == tdAtCommand) {
            p.dropLink();
          }
        },
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, clock: clock);
      await expectLater(
        future,
        throwsA(
          isA<BleLinkException>().having(
            (BleLinkException error) => error.message,
            'message',
            'TD-BL-1 disconnected during setup.',
          ),
        ),
      );
      await settle();
      expect(clock.activeTimers, 0);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
    });

    test('a drop while the AT channel stops before the link is built is reported as a drop', () async {
      final device = FakeTdBl1Device(baudRate: 115200);
      final peripheral = device.newPeripheral();
      peripheral.notificationCancelHook = (FakeBlePeripheral p, String characteristicUuid) async {
        if (characteristicUuid == tdAtReply) {
          p.dropLink();
          await Future<void>.delayed(Duration.zero);
        }
      };
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, clock: clock);
      await expectLater(
        future,
        throwsA(
          isA<BleLinkException>().having(
            (BleLinkException error) => error.message,
            'message',
            'TD-BL-1 disconnected during setup.',
          ),
        ),
      );
      await settle();
      expect(clock.activeTimers, 0);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
    });

    test('a drop during discovery is reported as a drop and cleans up', () async {
      final peripheral = FakeBlePeripheral(
        deviceId: tdBl1Advert.deviceId,
        services: <BleGattService>[tdBl1FakeService()],
        discoverHook: (FakeBlePeripheral p) async {
          p.dropLink();
          await Future<void>.delayed(Duration.zero);
        },
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      await expectLater(
        TdBl1ByteLink.connect(central, clock: FakeClock()),
        throwsA(
          isA<BleLinkException>().having(
            (BleLinkException error) => error.message,
            'message',
            'TD-BL-1 disconnected during setup.',
          ),
        ),
      );
      await settle();
      expect(peripheral.subscribed, isEmpty);
      expect(peripheral.disconnectCalls, 1);
    });

    test('buffers radio data arriving during the AT exchange until input is listened to', () async {
      final device = FakeTdBl1Device(
        baudRate: 115200,
        dataOnBaudQuery: <List<int>>[
          <int>[0x41, 0x42],
          <int>[0x43],
        ],
      );
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final link = await TdBl1ByteLink.connect(central, clock: FakeClock());
      final List<List<int>> received = <List<int>>[];
      final subscription = link.input.listen((Uint8List chunk) => received.add(chunk.toList()));
      await settle();

      expect(received, <List<int>>[
        <int>[0x41, 0x42],
        <int>[0x43],
      ]);
      peripheral.notify(tdService, tdRx, <int>[0x44]);
      await settle();
      expect(received.last, <int>[0x44]);
      await subscription.cancel();
      await link.close();
    });

    test('splits AT replies, strips NUL bytes and waits for the OK suffix', () async {
      final device = FakeTdBl1Device(
        baudRate: 115200,
        replyChunker: (String reply) {
          final bytes = reply.codeUnits;
          final okIndex = bytes.length - 2;
          return <List<int>>[
            <int>[0, 0, ...bytes.sublist(0, 8), 0],
            <int>[0, ...bytes.sublist(8, okIndex), 0, bytes[okIndex]],
            <int>[0, bytes[okIndex + 1], 0, 0],
          ];
        },
      );
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final link = await TdBl1ByteLink.connect(central, clock: FakeClock());
      expect(device.commands, <String>['AT+BAUD?\r\n']);
      await link.close();
    });

    test('a reply with OK in the middle and more text after it does not complete', () async {
      final device = FakeTdBl1Device(
        baudRate: 115200,
        replyChunker: (String reply) => <List<int>>[
          <int>[...reply.codeUnits, ...'MORE'.codeUnits],
        ],
      );
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, clock: clock);
      final expectation = expectLater(
        future,
        throwsA(isA<TimeoutException>().having((TimeoutException e) => e.message, 'message', contains('3000 ms'))),
      );
      await settle();
      expect(clock.activeTimers, 1);

      clock.advance(const Duration(seconds: 3));
      await settle();
      await expectation;
      expect(peripheral.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
    });

    test('times out when a reply has no OK suffix, using the injected clock', () async {
      final device = FakeTdBl1Device(
        baudRate: 115200,
        replyChunker: (String reply) => <List<int>>['+BAUD: 115200bps\r\n'.codeUnits],
      );
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(central, clock: clock);
      final expectation = expectLater(
        future,
        throwsA(isA<TimeoutException>().having((TimeoutException e) => e.message, 'message', contains('3000 ms'))),
      );
      await settle();
      expect(clock.activeTimers, 1);

      clock.advance(const Duration(seconds: 3) - const Duration(milliseconds: 1));
      await settle();
      var completed = false;
      unawaited(future.then<void>((_) => completed = true, onError: (Object _) {}));
      await settle();
      expect(completed, isFalse);

      clock.advance(const Duration(milliseconds: 1));
      await settle();
      await expectation;
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
    });

    test('rejects a baud rate with no code before scanning', () {
      final device = FakeTdBl1Device();
      final peripheral = device.newPeripheral();
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      expect(() => TdBl1ByteLink.connect(central, baudRate: 19200), throwsArgumentError);
      expect(() => TdBl1ByteLink.connect(central, baudRate: 4800), throwsArgumentError);
      expect(central.startScanCalls, 0);
      expect(peripheral.discoverCalls, 0);
    });

    test('rejects invalid durations, MTU and device id before scanning', () {
      final central = FakeBleCentral(connections: <FakeBlePeripheral>[FakeTdBl1Device().newPeripheral()]);
      expect(
        () => TdBl1ByteLink.connect(central, scanTimeout: const Duration(milliseconds: -1)),
        throwsArgumentError,
      );
      expect(() => TdBl1ByteLink.connect(central, closeTimeout: const Duration(milliseconds: -1)), throwsArgumentError);
      expect(() => TdBl1ByteLink.connect(central, resetDelay: const Duration(milliseconds: -1)), throwsArgumentError);
      expect(() => TdBl1ByteLink.connect(central, preferredMtu: 22), throwsArgumentError);
      expect(() => TdBl1ByteLink.connect(central, deviceId: ''), throwsArgumentError);
      expect(central.startScanCalls, 0);
    });

    test('scan timeout is on the injected clock and ignores wrong names', () async {
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[
          const BleScannedDevice(deviceId: 'other', name: 'OTHER', serviceUuids: <String>[tdService]),
        ],
      );
      final clock = FakeClock();
      final future = TdBl1ByteLink.connect(
        central,
        scanTimeout: const Duration(seconds: 5),
        clock: clock,
      );
      final expectation = expectLater(
        future,
        throwsA(isA<TimeoutException>().having((TimeoutException e) => e.message, 'message', contains('5000 ms'))),
      );
      await settle();
      expect(central.startScanCalls, 1);
      expect(central.stopScanCalls, 0);
      expect(clock.activeTimers, 1);

      clock.advance(const Duration(seconds: 5) - const Duration(milliseconds: 1));
      await settle();
      var completed = false;
      unawaited(future.then<void>((_) => completed = true, onError: (Object _) {}));
      await settle();
      expect(completed, isFalse);

      clock.advance(const Duration(milliseconds: 1));
      await settle();
      await expectation;
      expect(central.stopScanCalls, 1);
      expect(central.connectDeviceIds, isEmpty);
      expect(clock.activeTimers, 0);
    });

    test('missing characteristic fails and disconnects the peripheral', () async {
      final peripheral = FakeBlePeripheral(
        deviceId: tdBl1Advert.deviceId,
        services: const <BleGattService>[
          BleGattService(
            uuid: tdService,
            characteristics: <BleGattCharacteristic>[
              BleGattCharacteristic(uuid: tdRx),
              BleGattCharacteristic(uuid: tdTx, write: true, writeWithoutResponse: true),
              BleGattCharacteristic(uuid: tdAtReply),
            ],
          ),
        ],
      );
      final central = FakeBleCentral(
        scanDevices: <BleScannedDevice>[tdBl1Advert],
        connections: <FakeBlePeripheral>[peripheral],
      );
      await expectLater(
        TdBl1ByteLink.connect(central, clock: FakeClock()),
        throwsA(isA<BleLinkException>()),
      );
      expect(peripheral.disconnectCalls, 1);
    });
  });

  group('TD-BL-1 byte link', () {
    test('writes data to FF02 without response, always in 20-byte chunks regardless of MTU', () async {
      final (:link, :peripheral, :clock) = await _connectedTd(negotiatedMtu: 517);
      final bytes = List<int>.generate(50, (int index) => index);
      await link.write(bytes);

      final atWrite = peripheral.writes.firstWhere((FakeWrite write) => write.characteristicUuid == tdAtCommand);
      expect(atWrite.withResponse, isTrue);
      final data =
          peripheral.writes.where((FakeWrite write) => write.characteristicUuid == tdTx).toList(growable: false);
      expect(data.map((FakeWrite write) => write.data.length).toList(), <int>[20, 20, 10]);
      expect(data.every((FakeWrite write) => write.withResponse == false), isTrue);
      expect(data.every((FakeWrite write) => write.serviceUuid == tdService), isTrue);
      expect(data.expand((FakeWrite write) => write.data).toList(), bytes);
      expect(peripheral.lastRequestedMtu, 517);
      expect(clock.activeTimers, 0);
      await link.close();
    });

    test('MTU request failure falls back to 20-byte chunks', () async {
      final (:link, :peripheral, :clock) = await _connectedTd(mtuError: UnsupportedError('MTU unsupported'));
      await link.write(List<int>.generate(45, (int index) => index));

      expect(peripheral.requestMtuCalls, 1);
      expect(_dataWrites(peripheral).map((FakeWrite write) => write.data.length).toList(), <int>[20, 20, 5]);
      await link.close();
    });

    test('serialises writes in order and waits for each chunk', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
      peripheral.writes.clear();
      peripheral.holdWrites = true;

      var firstDone = false;
      var secondDone = false;
      final firstFuture = link.write(List<int>.generate(25, (int index) => index)).then((_) => firstDone = true);
      final secondFuture = link.write(<int>[100, 101, 102]).then((_) => secondDone = true);
      await settle();

      expect(peripheral.writes, hasLength(1));
      expect(peripheral.writes[0].data, List<int>.generate(20, (int index) => index));
      expect(peripheral.heldWriteCount, 1);
      expect(firstDone, isFalse);
      expect(secondDone, isFalse);

      peripheral.releaseNextWrite();
      await settle();
      expect(peripheral.writes, hasLength(2));
      expect(peripheral.writes[1].data, <int>[20, 21, 22, 23, 24]);
      expect(peripheral.heldWriteCount, 1);
      expect(secondDone, isFalse);

      peripheral.releaseNextWrite();
      await settle();
      expect(firstDone, isTrue);
      expect(peripheral.writes, hasLength(3));
      expect(peripheral.writes[2].data, <int>[100, 101, 102]);
      expect(secondDone, isFalse);

      peripheral.releaseNextWrite();
      await settle();
      expect(secondDone, isTrue);
      await firstFuture;
      await secondFuture;
      expect(
        peripheral.writes.map((FakeWrite write) => write.data.length).toList(),
        <int>[20, 5, 3],
      );
      expect(peripheral.writes.expand((FakeWrite write) => write.data).toList(), <int>[
        ...List<int>.generate(25, (int index) => index),
        100,
        101,
        102,
      ]);
      await link.close();
    });

    test('FF01 notifications feed input and FF21 replies stay off the byte stream', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
      final List<List<int>> received = <List<int>>[];
      final StreamSubscription<Uint8List> subscription = link.input.listen(
        (Uint8List chunk) => received.add(chunk.toList()),
      );
      peripheral.notify(tdService, tdRx, <int>[1, 2, 3]);
      peripheral.notify(tdService, tdAtReply, <int>[65, 66]);
      peripheral.notify(tdService, tdRx, <int>[4]);
      await settle();

      expect(received, <List<int>>[
        <int>[1, 2, 3],
        <int>[4],
      ]);
      await subscription.cancel();
      await link.close();
    });

    test('reports link loss once, releases the peripheral, closes input and makes writes fail', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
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
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      await expectLater(link.write(<int>[1]), throwsA(isA<StateError>()));
      await link.close();
      await link.close();
      await settle();
      expect(closedCount, 1);
      expect(peripheral.disconnectCalls, 1);
    });

    test('close unsubscribes, disconnects, closes input, waits for accepted writes and is idempotent', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
      final Completer<void> inputDone = Completer<void>();
      link.input.listen((_) {}, onDone: () => inputDone.complete());
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();
      peripheral.writes.clear();
      peripheral.holdWrites = true;

      final write = link.write(List<int>.generate(25, (int index) => index));
      await settle();
      expect(peripheral.heldWriteCount, 1);

      var close1Done = false;
      var close2Done = false;
      final close1 = link.close().then((_) => close1Done = true);
      final close2 = link.close().then((_) => close2Done = true);
      await settle();
      expect(close1Done, isFalse);
      expect(close2Done, isFalse);
      expect(closedCount, 0);
      expect(peripheral.unsubscribed, isEmpty);
      expect(peripheral.disconnectCalls, 0);
      expect(clock.activeTimers, 1);

      peripheral.releaseNextWrite();
      await settle();
      expect(peripheral.heldWriteCount, 1);
      expect(close1Done, isFalse);

      peripheral.releaseNextWrite();
      await write;
      await Future.wait(<Future<void>>[close1, close2]);
      await inputDone.future;
      await settle();

      expect(close1Done, isTrue);
      expect(close2Done, isTrue);
      expect(closedCount, 1);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
      final tail = peripheral.lifecycle.sublist(peripheral.lifecycle.length - 3);
      expect(tail, <String>['unsubscribe:$tdRx', 'unsubscribe:$tdAtReply', 'disconnect']);
      await expectLater(link.write(<int>[7]), throwsA(isA<StateError>()));
      await link.close();
      expect(peripheral.disconnectCalls, 1);
      expect(closedCount, 1);
    });

    test('close times out on the injected clock, fails pending writes and tears down', () async {
      final (:link, :peripheral, :clock) = await _connectedTd(closeTimeout: const Duration(seconds: 5));
      final Completer<void> inputDone = Completer<void>();
      link.input.listen((_) {}, onDone: () => inputDone.complete());
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();
      peripheral.writes.clear();
      peripheral.holdWrites = true;

      final first = link.write(List<int>.generate(25, (int index) => index));
      final second = link.write(<int>[100, 101]);
      final firstExpectation = expectLater(
        first,
        throwsA(
          isA<TimeoutException>().having((TimeoutException e) => e.message, 'message', contains('5000 ms')),
        ),
      );
      final secondExpectation = expectLater(second, throwsA(isA<TimeoutException>()));
      await settle();
      expect(peripheral.heldWriteCount, 1);

      var closeDone = false;
      final closeFuture = link.close().then((_) => closeDone = true);
      await settle();
      expect(closeDone, isFalse);
      expect(closedCount, 0);
      expect(clock.activeTimers, 1);

      clock.advance(const Duration(seconds: 5) - const Duration(milliseconds: 1));
      await settle();
      expect(closeDone, isFalse);
      expect(closedCount, 0);
      expect(clock.activeTimers, 1);

      clock.advance(const Duration(milliseconds: 1));
      await settle();
      await closeFuture;
      await firstExpectation;
      await secondExpectation;
      await inputDone.future;
      await settle();

      expect(closeDone, isTrue);
      expect(closedCount, 1);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
      await expectLater(link.write(<int>[1]), throwsA(isA<StateError>()));
    });

    test('a disconnect during close finishes the close even when a write never completes', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
      final Completer<void> inputDone = Completer<void>();
      link.input.listen((_) {}, onDone: () => inputDone.complete());
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();
      peripheral.writes.clear();
      peripheral.holdWrites = true;
      peripheral.failHeldWritesOnDrop = false;
      peripheral.failHeldWritesOnDisconnect = false;

      final write = link.write(List<int>.generate(25, (int index) => index));
      final writeExpectation = expectLater(write, throwsA(isA<StateError>()));
      await settle();
      expect(peripheral.heldWriteCount, 1);

      var closeDone = false;
      final closeFuture = link.close().then((_) => closeDone = true);
      await settle();
      expect(closeDone, isFalse);
      expect(clock.activeTimers, 1);

      peripheral.dropLink();
      await settle();
      await closeFuture;
      await writeExpectation;
      await inputDone.future;
      await settle();

      expect(closeDone, isTrue);
      expect(closedCount, 1);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      expect(clock.activeTimers, 0);
    });

    test('a failed write throws, closes the link once and releases the peripheral', () async {
      final (:link, :peripheral, :clock) = await _connectedTd();
      final Completer<void> inputDone = Completer<void>();
      link.input.listen((_) {}, onDone: () => inputDone.complete());
      var closedCount = 0;
      unawaited(link.closed.then((_) => closedCount++));
      await settle();

      peripheral.failNextWrite = true;
      await expectLater(link.write(<int>[1, 2, 3]), throwsA(isA<StateError>()));
      await link.closed;
      await inputDone.future;
      await settle();

      expect(closedCount, 1);
      expect(peripheral.unsubscribed, <String>[tdRx, tdAtReply]);
      expect(peripheral.disconnectCalls, 1);
      await expectLater(link.write(<int>[4]), throwsA(isA<StateError>()));
      await link.close();
      await settle();
      expect(closedCount, 1);
    });
  });
}
