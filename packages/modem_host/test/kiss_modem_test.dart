import 'dart:async';
import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'support.dart';

List<int> decodeData(FakeByteLink link, int index) {
  final decoder = KissDecoder();
  final frames = decoder.push(link.writes[index]);
  expect(frames, hasLength(1));
  expect(frames.single.command, KissCommand.data);
  return frames.single.payload.toList();
}

void main() {
  group('KissConfiguration and capabilities', () {
    test('rejects invalid configuration', () {
      expect(
        () => KissModem(link: FakeByteLink(), configuration: const KissConfiguration(port: 16)),
        throwsArgumentError,
      );
      expect(
        () => KissModem(link: FakeByteLink(), configuration: const KissConfiguration(rateBitsPerSecond: 0)),
        throwsArgumentError,
      );
      expect(
        () => KissModem(link: FakeByteLink(), configuration: const KissConfiguration(format: 256)),
        throwsArgumentError,
      );
      expect(
        () => KissModem(link: FakeByteLink(), configuration: const KissConfiguration(datagramRoom: 0)),
        throwsArgumentError,
      );
      expect(
        () => KissModem(
          link: FakeByteLink(),
          configuration: const KissConfiguration(ackTimeout: Duration(seconds: -1)),
        ),
        throwsArgumentError,
      );
      expect(const KissConfiguration().ackTimeout, const Duration(minutes: 2));
      expect(const KissConfiguration().ackMode, isFalse);
    });

    test('capabilities depend on ACKMODE and disable adaptive features', () {
      final plain = KissModem(link: FakeByteLink());
      expect(plain.capabilities.adaptive, isFalse);
      expect(plain.capabilities.exactTransmitted, isFalse);
      expect(plain.capabilities.cancel, isFalse);
      expect(plain.capabilities.channelBusy, isFalse);
      expect(plain.capabilities.pathReport, isFalse);
      expect(plain.capabilities.burstNotDecoded, isFalse);
      expect(plain.capabilities.occupancy, isFalse);
      expect(plain.capabilities.expeditedFirstSlot, isFalse);
      expect(plain.capabilities.receivingBracket, isFalse);
      expect(plain.capabilities.replyWait, isFalse);
      expect(plain.capabilities.congestion, isFalse);
      expect(plain.capabilities.senderAddress, isFalse);
      expect(plain.capabilities.quality, isFalse);
      expect(plain.capabilities, ModemCapabilities.plainModem);

      final ack = KissModem(
        link: FakeByteLink(),
        configuration: const KissConfiguration(ackMode: true),
      );
      expect(ack.capabilities, const ModemCapabilities(exactTransmitted: true));
      expect(ack.capabilities.exactTransmitted, isTrue);
      expect(ack.capabilities.adaptive, isFalse);
      expect(ack.capabilities.cancel, isFalse);
    });
  });

  group('KissModem identity and send validation', () {
    test('requires an identity and validates arguments', () async {
      final link = FakeByteLink();
      final modem = KissModem(link: link, configuration: const KissConfiguration(datagramRoom: 4));
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      expect(modem.setIdentity('bad'), IdentityResult.invalid);
      expect(modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), isA<SendNoIdentity>());
      // Identity is checked before the datagram room.
      expect(
        modem.send(<int>[1, 2, 3, 4, 5], to: bob, from: alice, protocol: 0, tag: 1),
        isA<SendNoIdentity>(),
      );
      expect(modem.setIdentity('M0LTE-1'), IdentityResult.accepted);
      expect(modem.setIdentity('M0LTE-1'), IdentityResult.accepted);
      expect(modem.setIdentity('M0LTE-2'), IdentityResult.different);
      final tooLarge = modem.send(<int>[1, 2, 3, 4, 5], to: bob, from: alice, protocol: 0, tag: 2);
      expect(tooLarge, isA<SendTooLarge>());
      expect((tooLarge as SendTooLarge).size, 5);
      expect(tooLarge.maximumRoom, 4);
      expect(() => modem.send(<int>[], to: bob, from: alice, protocol: 0, tag: 3), throwsArgumentError);
      expect(
        () => modem.send(<int>[1], to: bob, from: LinkAddress.everyone, protocol: 0, tag: 3),
        throwsArgumentError,
      );
      expect(() => modem.send(<int>[1], to: bob, from: alice, protocol: 256, tag: 3), throwsArgumentError);
      await pumpEventQueue();
      expect(link.writes, isEmpty);
      expect(await events.take(), isEmpty);
    });
  });

  group('KissModem ACKMODE', () {
    test('sends ACKMODE frame with the tag as id and waits for the echo', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(
          port: 5,
          ackMode: true,
          rateBitsPerSecond: 1200,
          format: 3,
          datagramRoom: 1000,
        ),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      expect(
        modem.send(<int>[0x41, 0x42], to: bob, from: alice, protocol: 0x42, tag: 0x1234),
        isA<SendAccepted>(),
      );
      var raised = await events.take();
      expect(raised, hasLength(1));
      expect(raised.single, isA<LinkStateEvent>());
      await pumpEventQueue();
      expect(link.writes, hasLength(1));
      expect(link.writes.single, <int>[0xC0, 0x5C, 0x12, 0x34, 0x41, 0x42, 0xC0]);

      // No Transmitted until the TNC echoes the id.
      expect(await events.take(), isEmpty);

      clock.advance(const Duration(milliseconds: 1500));
      link.feedChunks(<List<int>>[
        <int>[0xC0, 0x5C],
        <int>[0x12, 0x34, 0xC0],
      ]);
      raised = await events.take();
      expect(raised, hasLength(1));
      final transmitted = raised.single as TransmittedEvent;
      expect(transmitted.tag, 0x1234);
      expect(transmitted.address, bob);
      expect(transmitted.replyWaitTypical, Duration.zero);
      expect(transmitted.replyWaitUpper, Duration.zero);
      expect(transmitted.burst, 0);
      expect(transmitted.format, 3);
      expect(transmitted.rateBitsPerSecond, 1200);
      expect(transmitted.airtime, const Duration(microseconds: 13334));
      expect(transmitted.time, const Duration(milliseconds: 1500));

      // A duplicate echo, an unknown id and an echo on another port are ignored.
      link.feed(<int>[0xC0, 0x5C, 0x12, 0x34, 0xC0]);
      link.feed(<int>[0xC0, 0x5C, 0x99, 0x99, 0xC0]);
      link.feed(<int>[0xC0, 0x6C, 0x12, 0x34, 0xC0]);
      clock.advance(const Duration(seconds: 1));
      expect(await events.take(), isEmpty);
    });

    test('handles multiple pending ACKMODE sends out of order and escaped ids', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(port: 0, ackMode: true, rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[0xAA], to: bob, from: alice, protocol: 0, tag: 0x0102);
      modem.send(<int>[0xBB], to: bob, from: alice, protocol: 0, tag: 0xC0DB);
      await events.take();
      await pumpEventQueue();
      expect(link.writes, hasLength(2));
      expect(link.writes[0], <int>[0xC0, 0x0C, 0x01, 0x02, 0xAA, 0xC0]);
      expect(link.writes[1], <int>[0xC0, 0x0C, 0xDB, 0xDC, 0xDB, 0xDD, 0xBB, 0xC0]);

      clock.advance(const Duration(milliseconds: 100));
      link.feedChunks(<List<int>>[
        <int>[0xC0, 0x0C, 0xDB, 0xDC, 0xDB, 0xDD, 0xC0],
      ]);
      var raised = await events.take();
      final first = raised.single as TransmittedEvent;
      expect(first.tag, 0xC0DB);
      expect(first.burst, 1);
      expect(first.time, const Duration(milliseconds: 100));

      clock.advance(const Duration(milliseconds: 100));
      link.feed(<int>[0xC0, 0x0C, 0x01, 0x02, 0xC0]);
      raised = await events.take();
      final second = raised.single as TransmittedEvent;
      expect(second.tag, 0x0102);
      expect(second.burst, 0);
      expect(second.time, const Duration(milliseconds: 200));
    });

    test('ACKMODE timeout drops the datagram expired and ignores a late echo', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(
          port: 0,
          ackMode: true,
          ackTimeout: Duration(seconds: 2),
        ),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 5);
      await events.take();
      await pumpEventQueue();
      expect(link.writes, hasLength(1));

      clock.advance(const Duration(milliseconds: 1999));
      expect(await events.take(), isEmpty);
      clock.advance(const Duration(milliseconds: 1));
      var raised = await events.take();
      final drop = raised.single as DroppedEvent;
      expect(drop.tag, 5);
      expect(drop.reason, DropReason.expired);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);

      link.feed(<int>[0xC0, 0x0C, 0x00, 0x05, 0xC0]);
      clock.advance(const Duration(seconds: 10));
      expect(await events.take(), isEmpty);

      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 6);
      await events.take();
      await pumpEventQueue();
      clock.advance(const Duration(milliseconds: 100));
      link.feed(<int>[0xC0, 0x0C, 0x00, 0x06, 0xC0]);
      raised = await events.take();
      expect((raised.single as TransmittedEvent).tag, 6);
    });

    test('pending ACKMODE ignores wrong port, unknown id and malformed echoes', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(port: 4, ackMode: true),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[0xAA], to: bob, from: alice, protocol: 0, tag: 0x1234);
      await events.take();
      await pumpEventQueue();

      // Wrong port (5 instead of 4) with the pending id.
      link.feed(<int>[0xC0, 0x5C, 0x12, 0x34, 0xC0]);
      // Unknown id on the right port.
      link.feed(<int>[0xC0, 0x4C, 0x99, 0x99, 0xC0]);
      // Right id but more than two payload bytes.
      link.feed(<int>[0xC0, 0x4C, 0x12, 0x34, 0x55, 0xC0]);
      // Right id but only one payload byte.
      link.feed(<int>[0xC0, 0x4C, 0x12, 0xC0]);
      await pumpEventQueue();
      expect(await events.take(), isEmpty);

      link.feed(<int>[0xC0, 0x4C, 0x12, 0x34, 0xC0]);
      final raised = await events.take();
      final transmitted = raised.single as TransmittedEvent;
      expect(transmitted.tag, 0x1234);
    });

    test('outstanding tags sharing their low 16 bits settle in FIFO order', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(ackMode: true),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[0xAA], to: bob, from: alice, protocol: 0, tag: 0x0001);
      modem.send(<int>[0xBB], to: bob, from: alice, protocol: 0, tag: 0x10001);
      await events.take();
      await pumpEventQueue();
      expect(link.writes, hasLength(2));
      expect(link.writes[0], <int>[0xC0, 0x0C, 0x00, 0x01, 0xAA, 0xC0]);
      expect(link.writes[1], <int>[0xC0, 0x0C, 0x00, 0x01, 0xBB, 0xC0]);

      clock.advance(const Duration(milliseconds: 100));
      link.feed(<int>[0xC0, 0x0C, 0x00, 0x01, 0xC0]);
      var raised = await events.take();
      expect((raised.single as TransmittedEvent).tag, 0x0001);

      clock.advance(const Duration(milliseconds: 100));
      link.feed(<int>[0xC0, 0x0C, 0x00, 0x01, 0xC0]);
      raised = await events.take();
      final second = raised.single as TransmittedEvent;
      expect(second.tag, 0x10001);
      expect(second.burst, 1);
    });
  });

  group('KissModem without ACKMODE', () {
    test('reports Transmitted when the write completes with estimated airtime', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(
          port: 2,
          ackMode: false,
          rateBitsPerSecond: 4800,
          format: 0,
          datagramRoom: 1000,
        ),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1, 2, 3], to: carol, from: alice, protocol: 0, tag: 7);
      var raised = await events.take();
      expect(raised.single, isA<LinkStateEvent>());
      expect(link.writes, hasLength(1));
      expect(link.writes.single, <int>[0xC0, 0x20, 1, 2, 3, 0xC0]);
      expect(link.heldWriteCount, 1);

      clock.advance(const Duration(milliseconds: 250));
      link.releaseNextWrite();
      raised = await events.take();
      final transmitted = raised.single as TransmittedEvent;
      expect(transmitted.tag, 7);
      expect(transmitted.address, carol);
      expect(transmitted.burst, 0);
      expect(transmitted.format, 0);
      expect(transmitted.rateBitsPerSecond, 4800);
      expect(transmitted.airtime, const Duration(microseconds: 5000));
      expect(transmitted.time, const Duration(milliseconds: 250));
    });

    test('expedited datagrams go ahead of queued ordinary ones and cancel does nothing', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3, priority: SendPriority.expedited);
      modem.send(<int>[4], to: bob, from: alice, protocol: 0, tag: 4, priority: SendPriority.expedited);
      await events.take();
      await pumpEventQueue();
      expect(link.writes, hasLength(1));

      expect(modem.cancelTag(2), 0);
      expect(modem.cancelAddress(bob), 0);

      for (var i = 0; i < 4; i++) {
        expect(link.heldWriteCount, 1);
        link.releaseNextWrite();
        await pumpEventQueue();
      }
      final transmitted = (await events.take()).whereType<TransmittedEvent>().toList();
      expect(transmitted.map((e) => e.tag), <int>[1, 3, 4, 2]);
      expect(link.writes, hasLength(4));
      expect(List<List<int>>.generate(4, (i) => decodeData(link, i)), <List<int>>[
        <int>[1],
        <int>[3],
        <int>[4],
        <int>[2],
      ]);
    });
  });

  group('KissModem receive', () {
    test('delivers data frames from the TNC and ignores other commands and ports', () async {
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(port: 3),
        clock: FakeClock(),
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      // Literal stream: junk, then port 3 data carrying AA C0 DB 01, split
      // across chunks and with an escape pair split between chunks.
      link.feedChunks(<List<int>>[
        <int>[0x12, 0x34, 0xC0, 0x30, 0xAA],
        <int>[0xDB],
        <int>[0xDC, 0xDB, 0xDD, 0x01, 0xC0],
      ]);
      var raised = await events.take();
      final received = raised.single as ReceivedEvent;
      expect(received.datagram.toList(), <int>[0xAA, 0xC0, 0xDB, 0x01]);
      expect(received.from, isNull);
      expect(received.protocol, LinkProtocol.ax25Frame);
      expect(received.addressing, Addressing.unknown);
      expect(received.forAddress, isNull);
      expect(received.qualityDb, isNull);

      // Another port, a parameter command, an empty data frame and junk frame
      // are ignored.
      link.feed(<int>[0xC0, 0x00, 0x05, 0xC0]);
      link.feed(<int>[0xC0, 0x31, 0x32, 0xC0]);
      link.feed(<int>[0xC0, 0x30, 0xC0]);
      link.feed(<int>[0xC0, 0x34, 0x01, 0xC0]);
      await pumpEventQueue();
      expect(await events.take(), isEmpty);
    });
  });

  group('KissModem fixed link state and snapshot', () {
    test('one fixed answer per sent address, addresses accepted and ignored', () async {
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(
          port: 1,
          ackMode: true,
          rateBitsPerSecond: 9600,
          format: 4,
          datagramRoom: 300,
        ),
        clock: FakeClock(),
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      expect(modem.send(<int>[42], to: bob, from: alice, protocol: 0, tag: 1), isA<SendAccepted>());
      expect(modem.send(<int>[42], to: carol, from: alice, protocol: 0, tag: 2), isA<SendAccepted>());
      expect(modem.send(<int>[42], to: LinkAddress.everyone, from: alice, protocol: 0, tag: 3), isA<SendAccepted>());
      var raised = await events.take();
      final linkStates = raised.whereType<LinkStateEvent>().toList();
      expect(linkStates.map((event) => event.address), <LinkAddress>[bob, carol]);
      for (final linkState in linkStates) {
        expect(linkState.located, isTrue);
        expect(linkState.format, 4);
        expect(linkState.rateBitsPerSecond, 9600);
        expect(linkState.recommendedRateBitsPerSecond, isNull);
        expect(linkState.datagramRoom, 300);
        expect(linkState.knowledge, LinkKnowledge.configured);
        expect(linkState.age, Duration.zero);
        expect(linkState.gone, isFalse);
        expect(linkState.burstRoom, 300);
        expect(linkState.replyWaitTypical, isNull);
        expect(linkState.replyWaitUpper, isNull);
        expect(linkState.pathState, isNull);
      }
      final snapshot = modem.snapshot();
      expect(snapshot.map((event) => event.address), <LinkAddress>[bob, carol]);
      expect(snapshot.first.rateBitsPerSecond, 9600);
      expect(snapshot.first.burstRoom, 300);
      expect(snapshot.first.replyWaitTypical, isNull);
      expect(snapshot.first.replyWaitUpper, isNull);
      expect(snapshot.first.knowledge, LinkKnowledge.configured);
      for (var i = 0; i < linkStates.length; i++) {
        expect(snapshot[i].address, linkStates[i].address);
        expect(snapshot[i].located, linkStates[i].located);
        expect(snapshot[i].format, linkStates[i].format);
        expect(snapshot[i].rateBitsPerSecond, linkStates[i].rateBitsPerSecond);
        expect(snapshot[i].recommendedRateBitsPerSecond, linkStates[i].recommendedRateBitsPerSecond);
        expect(snapshot[i].datagramRoom, linkStates[i].datagramRoom);
        expect(snapshot[i].knowledge, linkStates[i].knowledge);
        expect(snapshot[i].age, linkStates[i].age);
        expect(snapshot[i].gone, linkStates[i].gone);
        expect(snapshot[i].burstRoom, linkStates[i].burstRoom);
        expect(snapshot[i].pathState, linkStates[i].pathState);
        expect(snapshot[i].replyWaitTypical, linkStates[i].replyWaitTypical);
        expect(snapshot[i].replyWaitUpper, linkStates[i].replyWaitUpper);
      }

      // Addresses are not in the KISS frame: only the tag id and datagram are.
      await pumpEventQueue();
      expect(link.writes, hasLength(3));
      expect(link.writes[0].sublist(4, 5), <int>[42]);
      expect(link.writes[1].sublist(4, 5), <int>[42]);
      expect(link.writes[2].sublist(4, 5), <int>[42]);

      expect(modem.send(<int>[42], to: bob, from: alice, protocol: 0, tag: 4), isA<SendAccepted>());
      expect(await events.take(), isEmpty);

      final tooLarge = modem.send(List<int>.filled(301, 0), to: dave, from: alice, protocol: 0, tag: 5);
      expect(tooLarge, isA<SendTooLarge>());
      expect(modem.snapshot().map((event) => event.address), <LinkAddress>[bob, carol]);
    });
  });

  group('KissModem optional parameter commands', () {
    test('never sent by default, sent exactly when the host asks', () async {
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(port: 3),
        clock: FakeClock(),
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      await pumpEventQueue();
      expect(link.writes, isEmpty);

      await modem.setTxDelay(50);
      await modem.setPersistence(128);
      await modem.setSlotTime(10);
      expect(link.writes, <List<int>>[
        <int>[0xC0, 0x31, 50, 0xC0],
        <int>[0xC0, 0x32, 128, 0xC0],
        <int>[0xC0, 0x33, 10, 0xC0],
      ]);
      expect(await events.take(), isEmpty);

      expect(() => modem.setTxDelay(-1), throwsArgumentError);
      expect(() => modem.setPersistence(256), throwsArgumentError);
      expect(() => modem.setSlotTime(256), throwsArgumentError);
      await pumpEventQueue();
      expect(link.writes, hasLength(3));
    });
  });

  group('KissModem key-only addresses and copying', () {
    test('accepts key-only addresses and copies the caller datagram', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      final keyOnlyBob = LinkAddress.fromKey(bob.key);
      final payload = Uint8List.fromList(<int>[7, 8, 9]);
      expect(
        modem.send(
          payload,
          to: keyOnlyBob,
          from: LinkAddress.fromKey(alice.key),
          protocol: 0,
          tag: 0x1234,
        ),
        isA<SendAccepted>(),
      );
      payload[0] = 0xFF;
      await pumpEventQueue();
      expect(link.writes.single, <int>[0xC0, 0x00, 7, 8, 9, 0xC0]);
      final raised = await events.take();
      expect(raised.whereType<LinkStateEvent>().single.address, keyOnlyBob);
      final transmitted = raised.whereType<TransmittedEvent>().single;
      expect(transmitted.address, keyOnlyBob);
      expect(transmitted.tag, 0x1234);
      expect(modem.snapshot().single.address, keyOnlyBob);
    });
  });

  group('FakeKissTnc end to end', () {
    test('auto ACKMODE echo raises Transmitted and incoming frames raise Received', () async {
      final clock = FakeClock();
      final tnc = FakeKissTnc(autoEchoAckMode: true);
      final modem = KissModem(
        link: tnc,
        configuration: const KissConfiguration(port: 2, ackMode: true, rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1, 2], to: bob, from: alice, protocol: 0, tag: 0xABCD);
      await pumpEventQueue();
      await pumpEventQueue();
      final raised = await events.take();
      final transmitted = raised.whereType<TransmittedEvent>().single;
      expect(transmitted.tag, 0xABCD);
      expect(transmitted.address, bob);
      expect(transmitted.replyWaitTypical, Duration.zero);
      expect(transmitted.replyWaitUpper, Duration.zero);
      expect(tnc.receivedFromHost, hasLength(1));
      expect(tnc.receivedFromHost.single.port, 2);
      expect(tnc.receivedFromHost.single.command, KissCommand.ackMode);
      expect(tnc.receivedFromHost.single.payload.toList(), <int>[0xAB, 0xCD, 1, 2]);

      tnc.sendToHost(KissFrame(port: 2, command: KissCommand.data, payload: <int>[0x55, 0x66]));
      await pumpEventQueue();
      final receivedEvents = await events.take();
      final received = receivedEvents.single as ReceivedEvent;
      expect(received.datagram.toList(), <int>[0x55, 0x66]);
      expect(received.from, isNull);
      expect(received.addressing, Addressing.unknown);
    });
  });

  group('KissModem link close', () {
    test('close() drops queued and in-flight datagrams, closes stream and link', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();
      await pumpEventQueue();
      expect(link.heldWriteCount, 1);

      await modem.close();
      await pumpEventQueue();
      final raised = await events.take();
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops.map((event) => event.tag).toSet(), <int>{1, 2});
      expect(drops, hasLength(2));
      expect(drops.every((event) => event.reason == DropReason.linkClosed), isTrue);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
      expect(modem.isClosed, isTrue);
      expect(link.isClosed, isTrue);
      expect(events.done, isTrue);
      expect(() => modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3), throwsStateError);
      await modem.close();
      expect(await events.take(), isEmpty);
    });

    test('drops queued and in-flight datagrams once, then closes the event stream', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();
      await pumpEventQueue();
      expect(link.heldWriteCount, 1);

      unawaited(link.remoteClose());
      await pumpEventQueue();
      final raised = await events.take();
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops.map((event) => event.tag).toSet(), <int>{1, 2});
      expect(drops, hasLength(2));
      expect(drops.every((event) => event.reason == DropReason.linkClosed), isTrue);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
      expect(modem.isClosed, isTrue);
      expect(events.done, isTrue);

      expect(() => modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3), throwsStateError);
      await link.close();
      await pumpEventQueue();
      expect(events.done, isTrue);
      expect(await events.take(), isEmpty);
    });

    test('a write error without closing drops the datagram and closes the link', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..failNextWrite = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(rateBitsPerSecond: 1200),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      await pumpEventQueue();
      await pumpEventQueue();
      final raised = await events.take();
      final drop = raised.whereType<DroppedEvent>().single;
      expect(drop.tag, 1);
      expect(drop.reason, DropReason.linkClosed);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
      expect(events.done, isTrue);
      expect(modem.isClosed, isTrue);
      expect(link.isClosed, isTrue);
      expect(await events.take(), isEmpty);
    });

    test('drops a pending ACKMODE datagram when the link closes before its echo', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(ackMode: true),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 9);
      await events.take();
      await pumpEventQueue();
      expect(link.writes, hasLength(1));

      unawaited(link.remoteClose());
      await pumpEventQueue();
      final raised = await events.take();
      final drop = raised.whereType<DroppedEvent>().single;
      expect(drop.tag, 9);
      expect(drop.reason, DropReason.linkClosed);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
      expect(events.done, isTrue);
    });

    test('close while an ACKMODE write is in flight drops the datagram once with linkClosed', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(ackMode: true),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 11);
      await events.take();
      await pumpEventQueue();
      expect(link.heldWriteCount, 1);

      await modem.close();
      await pumpEventQueue();
      final raised = await events.take();
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops, hasLength(1));
      expect(drops.single.tag, 11);
      expect(drops.single.reason, DropReason.linkClosed);
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
      expect(events.done, isTrue);
    });
  });

  group('KissModem contract details', () {
    test('now reads the injected clock and can be read from a handler', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(link: link, clock: clock);
      modem.setIdentity('M0LTE-1');
      final seen = <Duration>[];
      final subscription = modem.events.listen((event) {
        if (event is LinkStateEvent) {
          seen.add(modem.now);
        }
      });
      addTearDown(subscription.cancel);
      clock.advance(const Duration(seconds: 3));
      expect(modem.now, const Duration(seconds: 3));
      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      await pumpEventQueue();
      expect(seen, <Duration>[const Duration(seconds: 3)]);
      expect(modem.now, const Duration(seconds: 3));
    });

    test('a key-only address reaches the station first sent to by its full address', () async {
      final clock = FakeClock();
      final link = FakeByteLink()..holdWrites = true;
      final modem = KissModem(link: link, clock: clock);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      expect(modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), isA<SendAccepted>());
      expect(
        modem.send(<int>[2], to: LinkAddress.fromKey(bob.key), from: alice, protocol: 0, tag: 2),
        isA<SendAccepted>(),
      );
      var raised = await events.take();
      expect(raised.whereType<LinkStateEvent>().single.address, bob);
      expect(modem.snapshot().single.address, bob);

      await pumpEventQueue();
      for (var i = 0; i < 2; i++) {
        link.releaseNextWrite();
        await pumpEventQueue();
      }
      raised = await events.take();
      final transmitted = raised.whereType<TransmittedEvent>().toList();
      expect(transmitted.map((event) => event.address), <LinkAddress>[bob, bob]);
    });

    test('after close a pending ACKMODE datagram gets no second outcome and late events are dropped', () async {
      final clock = FakeClock();
      final link = FakeByteLink();
      final modem = KissModem(
        link: link,
        configuration: const KissConfiguration(ackMode: true, ackTimeout: Duration(seconds: 10)),
        clock: clock,
      );
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);
      modem.setIdentity('M0LTE-1');

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 5);
      await events.take();
      await pumpEventQueue();
      await modem.close();
      await pumpEventQueue();
      var raised = await events.take();
      final drop = raised.whereType<DroppedEvent>().single;
      expect(drop.tag, 5);
      expect(drop.reason, DropReason.linkClosed);
      expect(events.done, isTrue);

      clock.advance(const Duration(seconds: 20));
      link.feed(<int>[0xC0, 0x0C, 0x00, 0x05, 0xC0]);
      await pumpEventQueue();
      expect(await events.take(), isEmpty);
    });
  });
}
