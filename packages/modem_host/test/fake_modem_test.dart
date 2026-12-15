import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('LinkAddress', () {
    test('copies bytes and compares by value', () {
      final source = <int>[1, 2, 3];
      final address = LinkAddress(source);
      source[0] = 99;
      expect(address.bytes, <int>[1, 2, 3]);
      expect(address, LinkAddress(<int>[1, 2, 3]));
      expect(address.hashCode, LinkAddress(<int>[1, 2, 3]).hashCode);
      expect(address, isNot(LinkAddress(<int>[1, 2, 4])));
      expect(() => address.bytes.add(4), throwsUnsupportedError);
    });

    test('key is the exact CRC-32 from the C# LinkAddress', () {
      // docs/adaptation-protocol.md worked example: M0LTE-1 has key 6EEC7110.
      expect(LinkAddress.fromAscii('M0LTE-1').key, 0x6EEC7110);
      expect(LinkAddress.fromAscii('G9XYZ').key, 0xB97C7FB1);
      expect(LinkAddress(<int>[1, 2, 3]).key, 0x1B0D6951);
      expect(LinkAddress.keyOf(<int>[0x4D, 0x30, 0x4C, 0x54, 0x45, 0x2D, 0x31]), 0x6EEC7110);
      expect(() => LinkAddress.keyOf(<int>[256]), throwsArgumentError);
    });

    test('key-only addresses are equal only to key-only addresses with the same key', () {
      final full = LinkAddress.fromAscii('M0LTE-1');
      final byKey = LinkAddress.fromKey(full.key);
      expect(byKey.isKeyOnly, isTrue);
      expect(byKey.isEveryone, isFalse);
      expect(byKey.key, 0x6EEC7110);
      expect(byKey.bytes, isEmpty);
      expect(byKey, LinkAddress.fromKey(0x6EEC7110));
      expect(byKey.hashCode, LinkAddress.fromKey(0x6EEC7110).hashCode);
      expect(byKey, isNot(full));
      expect(byKey, isNot(LinkAddress.fromKey(1)));
      expect(byKey.toString(), 'key 6EEC7110');
      expect(LinkAddress.fromKey(0).key, 0);
      expect(() => LinkAddress.fromKey(-1), throwsArgumentError);
      expect(() => LinkAddress.fromKey(0x100000000), throwsArgumentError);
    });

    test('everyone is distinct from byte and key addresses and has no key', () {
      expect(LinkAddress.everyone.isEveryone, isTrue);
      expect(LinkAddress.everyone.isKeyOnly, isFalse);
      expect(LinkAddress.everyone, isNot(LinkAddress(<int>[0])));
      expect(LinkAddress.everyone, isNot(LinkAddress.fromKey(0)));
      expect(LinkAddress.everyone, LinkAddress.everyone);
      expect(LinkAddress.everyone.toString(), 'everyone');
      expect(() => LinkAddress.everyone.key, throwsStateError);
      expect(LinkAddress(<int>[0xab, 0x01]).toString(), 'ab01');
    });

    test('fromAscii rejects non-ASCII code units, empty and over-long text', () {
      expect(() => LinkAddress.fromAscii('M0LTE-\u00A9'), throwsArgumentError);
      expect(() => LinkAddress.fromAscii('\u0100'), throwsArgumentError);
      expect(() => LinkAddress.fromAscii(''), throwsArgumentError);
      expect(() => LinkAddress.fromAscii(List<String>.filled(33, 'x').join()), throwsArgumentError);
      expect(LinkAddress.fromAscii('A B').bytes, <int>[0x41, 0x20, 0x42]);
    });

    test('rejects empty, too long and out of range bytes', () {
      expect(() => LinkAddress(<int>[]), throwsArgumentError);
      expect(() => LinkAddress(List<int>.filled(33, 1)), throwsArgumentError);
      expect(() => LinkAddress(<int>[256]), throwsArgumentError);
      expect(() => LinkAddress(<int>[-1]), throwsArgumentError);
      expect(LinkAddress(List<int>.filled(32, 1)).bytes.length, 32);
    });
  });

  group('FakeClock', () {
    test('runs timers at their own due times in order and can cancel them', () {
      final clock = FakeClock();
      final log = <String>[];
      final cancelled = clock.schedule(const Duration(milliseconds: 20), () => log.add('cancelled'));
      clock.schedule(const Duration(milliseconds: 30), () {
        log.add('30 at ${clock.now.inMilliseconds}');
        clock.schedule(const Duration(milliseconds: 10), () => log.add('40 at ${clock.now.inMilliseconds}'));
      });
      clock.schedule(const Duration(milliseconds: 10), () => log.add('10 at ${clock.now.inMilliseconds}'));
      cancelled.cancel();
      clock.advance(const Duration(milliseconds: 25));
      expect(clock.now, const Duration(milliseconds: 25));
      expect(log, <String>['10 at 10']);
      clock.advance(const Duration(milliseconds: 15));
      expect(clock.now, const Duration(milliseconds: 40));
      expect(log, <String>['10 at 10', '30 at 30', '40 at 40']);
      expect(cancelled.isActive, isFalse);
      expect(clock.activeTimers, 0);
    });

    test('orders overdue timers by due time even out of insertion order and keeps ties in order', () {
      final clock = FakeClock();
      final log = <String>[];
      clock.schedule(const Duration(milliseconds: 30), () => log.add('30 at ${clock.now.inMilliseconds}'));
      clock.schedule(const Duration(milliseconds: 20), () => log.add('a at ${clock.now.inMilliseconds}'));
      clock.schedule(const Duration(milliseconds: 10), () => log.add('10 at ${clock.now.inMilliseconds}'));
      clock.schedule(const Duration(milliseconds: 20), () => log.add('b at ${clock.now.inMilliseconds}'));
      clock.schedule(const Duration(milliseconds: 20), () => log.add('c at ${clock.now.inMilliseconds}'));
      clock.advance(const Duration(milliseconds: 40));
      expect(log, <String>['10 at 10', 'a at 20', 'b at 20', 'c at 20', '30 at 30']);
      expect(clock.now, const Duration(milliseconds: 40));
    });

    test('rejects negative delays and advances', () {
      final clock = FakeClock();
      expect(() => clock.schedule(const Duration(milliseconds: -1), () {}), throwsArgumentError);
      expect(() => clock.advance(const Duration(milliseconds: -1)), throwsArgumentError);
    });
  });

  group('FakeModem identity and validation', () {
    test('requires a valid identity before sending and checks identity first', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock);
      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 2);
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      expect(modem.setIdentity('not a callsign'), IdentityResult.invalid);
      expect(modem.setIdentity('m0lte'), IdentityResult.invalid);
      expect(modem.setIdentity('M0LTE-12345678901'), IdentityResult.invalid);
      expect(modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), isA<SendNoIdentity>());
      // Oversize is ignored while there is no identity: identity is checked first.
      expect(modem.send(<int>[1, 2, 3, 4, 5], to: bob, from: alice, protocol: 0, tag: 2), isA<SendNoIdentity>());
      expect(modem.setIdentity('M0LTE-1'), IdentityResult.accepted);
      expect(modem.setIdentity('M0LTE-1'), IdentityResult.accepted);
      expect(modem.setIdentity('M0LTE-2'), IdentityResult.different);
      expect(modem.callsign, 'M0LTE-1');
      clock.advance(const Duration(seconds: 1));
      expect(await events.take(), isEmpty);
    });

    test('validates arguments and queue limits', () {
      final modem = FakeModem(clock: FakeClock())..setIdentity('M0LTE-1');
      expect(() => modem.send(<int>[], to: bob, from: alice, protocol: 0, tag: 1), throwsArgumentError);
      expect(
        () => modem.send(List<int>.filled(65536, 0), to: bob, from: alice, protocol: 0, tag: 1),
        throwsArgumentError,
      );
      expect(() => modem.send(<int>[1], to: bob, from: alice, protocol: 256, tag: 1), throwsArgumentError);
      expect(
        () => modem.send(<int>[1], to: bob, from: LinkAddress.everyone, protocol: 0, tag: 1),
        throwsArgumentError,
      );
      expect(() => modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), returnsNormally);

      expect(() => FakeModem(clock: FakeClock(), maxQueuedPerAddress: 0), throwsArgumentError);
      expect(() => FakeModem(clock: FakeClock(), maxQueuedPerAddress: -1), throwsArgumentError);
      final unlimited = FakeModem(clock: FakeClock(), maxQueuedPerAddress: null);
      unlimited.maxQueuedPerAddress = 2;
      expect(() => unlimited.maxQueuedPerAddress = 0, throwsArgumentError);
      expect(() => FakeModem(clock: FakeClock(), airtime: const Duration(milliseconds: -1)), throwsArgumentError);
    });

    test('accepts key-only addresses in send and cancellation against the same queue', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 100);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      final bobKeyOnly = LinkAddress.fromKey(bob.key);
      expect(
        modem.send(<int>[1], to: bobKeyOnly, from: LinkAddress.fromKey(alice.key), protocol: 0, tag: 1),
        isA<SendAccepted>(),
      );
      // The first address given to the queue was the configured full bob, so
      // events carry it, and key-only reaches the same queue.
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bobKeyOnly, from: alice, protocol: 0, tag: 3);
      var raised = await events.take();
      expect(raised.whereType<LinkStateEvent>().single.address, bob);
      expect(modem.cancelAddress(bobKeyOnly), 2);
      raised = await events.take();
      expect(raised.whereType<DroppedEvent>().map((event) => event.tag), <int>[2, 3]);

      clock.advance(const Duration(milliseconds: 100));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().toList();
      expect(transmitted.map((event) => event.tag), <int>[1]);
      expect(transmitted.first.to, bob);

      expect(modem.cancelAddress(LinkAddress.fromKey(carol.key)), 0);
      expect(modem.snapshot().map((event) => event.address), <LinkAddress>[bob]);
    });
  });

  group('FakeModem transmission', () {
    test('emits LinkState on first send then Transmitted at completion', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 40));
      modem.configureLink(bob,
          format: 7, rateBitsPerSecond: 9600, datagramRoom: 1000, recommendedRateBitsPerSecond: 4800);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      expect(modem.send(<int>[1, 2, 3, 4], to: bob, from: alice, protocol: 0xcc, tag: 42), isA<SendAccepted>());
      var raised = await events.take();
      expect(raised, hasLength(1));
      final link = raised.single as LinkStateEvent;
      expect(link.address, bob);
      expect(link.located, isTrue);
      expect(link.format, 7);
      expect(link.rateBitsPerSecond, 9600);
      expect(link.recommendedRateBitsPerSecond, 4800);
      expect(link.datagramRoom, 1000);
      expect(link.age, Duration.zero);
      expect(link.burstRoom, isNull);
      expect(link.pathState, isNull);
      expect(link.replyWaitTypical, isNull);
      expect(link.replyWaitUpper, isNull);

      clock.advance(const Duration(milliseconds: 39));
      expect(await events.take(), isEmpty);
      clock.advance(const Duration(milliseconds: 1));
      raised = await events.take();
      expect(raised, hasLength(1));
      final transmitted = raised.single as TransmittedEvent;
      expect(transmitted.tag, 42);
      expect(transmitted.to, bob);
      expect(transmitted.burst, 0);
      expect(transmitted.format, 7);
      expect(transmitted.rateBitsPerSecond, 9600);
      expect(transmitted.airtime, const Duration(milliseconds: 40));
      expect(transmitted.time, const Duration(milliseconds: 40));
      expect(transmitted.replyWaitTypical, isNull);
      expect(transmitted.replyWaitUpper, isNull);

      clock.advance(const Duration(seconds: 5));
      expect(await events.take(), isEmpty);
    });

    test('configureLink sets reply waits, burst room and path state on link and transmit events', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.configureLink(
        bob,
        format: 2,
        rateBitsPerSecond: 4800,
        datagramRoom: 900,
        burstRoom: 700,
        pathState: LinkPathState.up,
        replyWaitTypical: const Duration(milliseconds: 1200),
        replyWaitUpper: const Duration(milliseconds: 3905),
      );
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      var raised = await events.take();
      final link = raised.single as LinkStateEvent;
      expect(link.burstRoom, 700);
      expect(link.pathState, LinkPathState.up);
      expect(link.replyWaitTypical, const Duration(milliseconds: 1200));
      expect(link.replyWaitUpper, const Duration(milliseconds: 3905));
      expect(modem.snapshot().single.burstRoom, 700);

      clock.advance(const Duration(milliseconds: 10));
      raised = await events.take();
      final transmitted = raised.single as TransmittedEvent;
      expect(transmitted.replyWaitTypical, const Duration(milliseconds: 1200));
      expect(transmitted.replyWaitUpper, const Duration(milliseconds: 3905));
    });

    test('burst numbers increment and wrap modulo 16', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      for (var i = 0; i < 17; i++) {
        modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: i);
        clock.advance(const Duration(milliseconds: 10));
      }
      final bursts = (await events.take()).whereType<TransmittedEvent>().map((event) => event.burst).toList();
      expect(bursts, <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0]);
    });

    test('refuses a datagram larger than one burst carries', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock);
      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 4);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      final answer = modem.send(<int>[1, 2, 3, 4, 5], to: bob, from: alice, protocol: 0, tag: 1);
      expect(answer, isA<SendTooLarge>());
      expect((answer as SendTooLarge).size, 5);
      expect(answer.maximumRoom, 4);
      expect(modem.snapshot(), isEmpty);
      clock.advance(const Duration(seconds: 1));
      expect(await events.take(), isEmpty);
    });

    test('every accepted datagram gets exactly one outcome', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 5));
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3);
      modem.cancelTag(2);
      clock.advance(const Duration(milliseconds: 100));

      final raised = await events.take();
      final outcomes = <int, List<ModemEvent>>{};
      for (final event in raised) {
        if (event is TransmittedEvent) {
          outcomes.putIfAbsent(event.tag, () => <ModemEvent>[]).add(event);
        } else if (event is DroppedEvent) {
          outcomes.putIfAbsent(event.tag, () => <ModemEvent>[]).add(event);
        }
      }
      expect(outcomes.keys.toSet(), <int>{1, 2, 3});
      for (final entry in outcomes.entries) {
        expect(entry.value, hasLength(1), reason: 'tag ${entry.key}');
      }
      expect(outcomes[1]!.single, isA<TransmittedEvent>());
      expect(outcomes[2]!.single, isA<DroppedEvent>());
      expect((outcomes[3]!.single as DroppedEvent).reason, DropReason.expired);
    });
  });

  group('FakeModem queue and cancellation', () {
    test('congestion reports a full queue and when it drains', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10), maxQueuedPerAddress: 1);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      expect(modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), isA<SendAccepted>());
      expect(modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2), isA<SendAccepted>());
      expect(modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3), isA<SendQueueFull>());
      final before = await events.take();
      final congestion = before.whereType<CongestionEvent>().toList();
      expect(congestion, hasLength(1));
      expect(congestion.single.address, bob);
      expect(congestion.single.writable, isFalse);

      clock.advance(const Duration(milliseconds: 10));
      final after = await events.take();
      expect(after.whereType<TransmittedEvent>().single.tag, 1);
      final drained = after.whereType<CongestionEvent>().toList();
      expect(drained, hasLength(1));
      expect(drained.single.writable, isTrue);
      expect(modem.snapshot(), hasLength(1));

      expect(modem.send(<int>[4], to: bob, from: alice, protocol: 0, tag: 4), isA<SendAccepted>());
    });

    test('cancels queued datagrams by tag and by address, not the one on air', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3);
      modem.send(<int>[4], to: carol, from: alice, protocol: 0, tag: 4);
      await events.take();

      expect(modem.cancelTag(1), 0);
      expect(modem.cancelTag(2), 1);
      expect(modem.cancelTag(2), 0);
      final afterTag = await events.take();
      expect(afterTag.whereType<DroppedEvent>().single.tag, 2);
      expect(afterTag.whereType<DroppedEvent>().single.reason, DropReason.cancelled);

      expect(modem.cancelAddress(bob), 1);
      expect(modem.cancelAddress(bob), 0);
      expect(modem.cancelAddress(dave), 0);
      final afterAddress = await events.take();
      expect(afterAddress.whereType<DroppedEvent>().single.tag, 3);

      clock.advance(const Duration(milliseconds: 100));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(transmitted, <int>[1, 4]);
    });

    test('expedited sends ahead of queued ordinary ones in the queue', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3);
      modem.send(<int>[4], to: bob, from: alice, protocol: 0, tag: 4, priority: SendPriority.expedited);
      modem.send(<int>[5], to: bob, from: alice, protocol: 0, tag: 5, priority: SendPriority.expedited);
      clock.advance(const Duration(milliseconds: 100));

      final transmitted = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(transmitted, <int>[1, 4, 5, 2, 3]);
    });

    test('cancelling the queued entry of a full queue reports writable again', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10), maxQueuedPerAddress: 1);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();
      expect(modem.cancelTag(2), 1);
      final raised = await events.take();
      expect(raised.whereType<CongestionEvent>().last.writable, isTrue);
    });

    test('a modem without cancel capability refuses cancellation', () async {
      final clock = FakeClock();
      final modem = FakeModem(
        clock: clock,
        airtime: const Duration(milliseconds: 10),
        capabilities: const ModemCapabilities(cancel: false),
      )..setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();
      expect(modem.cancelTag(2), 0);
      expect(modem.cancelAddress(bob), 0);
      clock.advance(const Duration(milliseconds: 30));
      final tags = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(tags, <int>[1, 2]);
    });

    test('configureLink lowering room drops queued datagrams that no longer fit', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 100);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(List<int>.filled(10, 1), to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(List<int>.filled(50, 2), to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(List<int>.filled(90, 3), to: bob, from: alice, protocol: 0, tag: 3);
      modem.send(List<int>.filled(20, 4), to: bob, from: alice, protocol: 0, tag: 4);
      await events.take();

      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 40);
      final raised = await events.take();
      expect(raised.whereType<LinkStateEvent>().single.datagramRoom, 40);
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops.map((event) => event.tag), <int>[2, 3]);
      expect(drops.every((event) => event.reason == DropReason.noLongerFits), isTrue);

      clock.advance(const Duration(milliseconds: 50));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(transmitted, <int>[1, 4]);
    });

    test('configureLink keeps a queued datagram exactly equal to the new room', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 100);
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(List<int>.filled(10, 1), to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(List<int>.filled(40, 2), to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();

      modem.configureLink(bob, format: 0, rateBitsPerSecond: 1200, datagramRoom: 40);
      var raised = await events.take();
      expect(raised.whereType<LinkStateEvent>().single.datagramRoom, 40);
      expect(raised.whereType<DroppedEvent>(), isEmpty);

      clock.advance(const Duration(milliseconds: 50));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().toList();
      expect(transmitted.map((event) => event.tag), <int>[1, 2]);
    });

    test('lowering maxQueuedPerAddress reports full queues and later drain', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3);
      await events.take();

      modem.maxQueuedPerAddress = 1;
      var raised = await events.take();
      final full = raised.whereType<CongestionEvent>().toList();
      expect(full, hasLength(1));
      expect(full.single.address, bob);
      expect(full.single.writable, isFalse);

      clock.advance(const Duration(milliseconds: 10));
      raised = await events.take();
      expect(raised.whereType<CongestionEvent>(), isEmpty);

      clock.advance(const Duration(milliseconds: 10));
      raised = await events.take();
      final drained = raised.whereType<CongestionEvent>().toList();
      expect(drained.single.address, bob);
      expect(drained.single.writable, isTrue);
    });

    test('forgetLink drops the address queue with forgotten', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3);
      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 50));
      modem.send(<int>[4], to: bob, from: alice, protocol: 0, tag: 4);
      modem.send(<int>[5], to: carol, from: alice, protocol: 0, tag: 5);
      await events.take();

      modem.forgetLink(bob);
      final raised = await events.take();
      final forgotten = raised.whereType<DroppedEvent>().toList();
      expect(forgotten.map((event) => event.tag), <int>[2, 3, 4]);
      expect(forgotten.every((event) => event.reason == DropReason.forgotten), isTrue);
      final state = raised.whereType<LinkStateEvent>().single;
      expect(state.address, bob);
      expect(state.located, isFalse);
      expect(state.gone, isTrue);
      expect(state.pathState, LinkPathState.gone);

      clock.advance(const Duration(milliseconds: 100));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(transmitted, <int>[1, 5]);
      expect(await events.take(), isEmpty);
    });

    test('cancels a pending injected drop by address', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 50));
      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 50));
      modem.send(<int>[2], to: carol, from: alice, protocol: 0, tag: 2);
      await events.take();

      expect(modem.cancelAddress(LinkAddress.fromKey(bob.key)), 1);
      var raised = await events.take();
      expect(raised.whereType<DroppedEvent>().single.tag, 1);
      expect(raised.whereType<DroppedEvent>().single.reason, DropReason.cancelled);
      expect(modem.cancelAddress(bob), 0);

      clock.advance(const Duration(milliseconds: 100));
      raised = await events.take();
      final carolDrop = raised.whereType<DroppedEvent>().single;
      expect(carolDrop.tag, 2);
      expect(carolDrop.reason, DropReason.expired);
    });
  });

  group('FakeModem injected drops', () {
    test('drops the next accepted datagrams with the configured reason and delay', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.injectDrops(2, reason: DropReason.noLongerFits, delay: const Duration(milliseconds: 30));
      expect(modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1), isA<SendAccepted>());
      expect(modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2), isA<SendAccepted>());
      expect(modem.send(<int>[3], to: bob, from: alice, protocol: 0, tag: 3), isA<SendAccepted>());
      await events.take();

      clock.advance(const Duration(milliseconds: 10));
      var raised = await events.take();
      expect(raised.whereType<TransmittedEvent>().single.tag, 3);

      clock.advance(const Duration(milliseconds: 20));
      raised = await events.take();
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops.map((e) => e.tag), <int>[1, 2]);
      expect(drops.map((e) => e.reason), everyElement(DropReason.noLongerFits));
      expect(raised.whereType<TransmittedEvent>(), isEmpty);
    });

    test('a zero-delay drop is raised on send, and cancellation wins over a pending drop', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.injectDrops(1, reason: DropReason.expired);
      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      var raised = await events.take();
      expect(raised.whereType<DroppedEvent>().single.tag, 1);
      expect(raised.whereType<DroppedEvent>().single.reason, DropReason.expired);

      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 50));
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      await events.take();
      expect(modem.cancelTag(2), 1);
      raised = await events.take();
      expect(raised.whereType<DroppedEvent>().single.reason, DropReason.cancelled);
      expect(modem.cancelAddress(bob), 0);
      clock.advance(const Duration(milliseconds: 100));
      expect(await events.take(), isEmpty);
    });
  });

  group('FakeModem link state and snapshot', () {
    test('link changes raise events, age on the clock and snapshot lists sent addresses', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.configureLink(bob, format: 1, rateBitsPerSecond: 1200, datagramRoom: 300);
      expect(await events.take(), isEmpty);

      clock.advance(const Duration(milliseconds: 500));
      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      var raised = await events.take();
      expect((raised.single as LinkStateEvent).age, const Duration(milliseconds: 500));

      modem.configureLink(
        bob,
        format: 2,
        rateBitsPerSecond: 4800,
        datagramRoom: 900,
        knowledge: LinkKnowledge.report,
      );
      raised = await events.take();
      final updated = raised.single as LinkStateEvent;
      expect(updated.format, 2);
      expect(updated.rateBitsPerSecond, 4800);
      expect(updated.recommendedRateBitsPerSecond, isNull);
      expect(updated.datagramRoom, 900);
      expect(updated.knowledge, LinkKnowledge.report);
      expect(updated.age, Duration.zero);

      modem.send(<int>[1], to: carol, from: alice, protocol: 0, tag: 2);
      modem.send(<int>[1], to: LinkAddress.everyone, from: alice, protocol: 0, tag: 3);
      await events.take();
      clock.advance(const Duration(seconds: 2));
      final transmitted = (await events.take()).whereType<TransmittedEvent>().map((e) => e.tag).toList();
      expect(transmitted, <int>[1, 2, 3]);
      var snapshot = modem.snapshot();
      expect(snapshot.map((e) => e.address), <LinkAddress>[bob, carol]);
      expect(snapshot.first.age, const Duration(seconds: 2));

      modem.forgetLink(bob);
      raised = await events.take();
      final gone = raised.single as LinkStateEvent;
      expect(gone.address, bob);
      expect(gone.located, isFalse);
      expect(gone.gone, isTrue);
      expect(gone.format, isNull);
      expect(gone.rateBitsPerSecond, isNull);
      expect(gone.knowledge, LinkKnowledge.firstContact);
      expect(gone.pathState, LinkPathState.gone);
      snapshot = modem.snapshot();
      expect(snapshot.first.located, isFalse);
      expect(snapshot.first.gone, isTrue);
    });
  });

  group('FakeModem pair mode', () {
    test('delivers key-only from with Receiving and BurstFinished brackets', () async {
      final clock = FakeClock();
      final first = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      final second = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10), receiveQualityDb: 13.5);
      first.setIdentity('M0LTE-1');
      first.pairWith(second);
      expect(first.peer, same(second));
      expect(second.peer, same(first));
      final firstEvents = EventCollector(first.events);
      final secondEvents = EventCollector(second.events);
      addTearDown(firstEvents.dispose);
      addTearDown(secondEvents.dispose);

      final payload = Uint8List.fromList(<int>[9, 8, 7]);
      first.send(payload, to: bob, from: alice, protocol: 0x42, tag: 5);
      // Mutating the caller's buffer after send does not change what goes out.
      payload[0] = 0xFF;
      var raised = await firstEvents.take();
      expect(raised.whereType<LinkStateEvent>().single.address, bob);
      raised = await secondEvents.take();
      expect(raised, hasLength(1));
      final receiving = raised.single as ReceivingEvent;
      final aliceKeyOnly = LinkAddress.fromKey(alice.key);
      expect(receiving.from, aliceKeyOnly);
      expect(receiving.from!.isKeyOnly, isTrue);
      expect(receiving.expectedEnd, const Duration(milliseconds: 10));

      clock.advance(const Duration(milliseconds: 10));
      raised = await firstEvents.take();
      expect(raised.whereType<TransmittedEvent>().single.tag, 5);
      raised = await secondEvents.take();
      expect(raised, hasLength(2));
      final received = raised[0] as ReceivedEvent;
      expect(received.datagram.toList(), <int>[9, 8, 7]);
      expect(received.from, aliceKeyOnly);
      expect(received.protocol, 0x42);
      expect(received.addressing, Addressing.toThisStation);
      expect(received.forAddress, isNull);
      expect(received.qualityDb, 13.5);
      final finished = raised[1] as BurstFinishedEvent;
      expect(finished.from, aliceKeyOnly);
      expect(finished.decoded, isTrue);

      first.send(<int>[1], to: LinkAddress.everyone, from: alice, protocol: 0, tag: 6);
      await secondEvents.take();
      clock.advance(const Duration(milliseconds: 10));
      await firstEvents.take();
      raised = await secondEvents.take();
      expect((raised.whereType<ReceivedEvent>().single).addressing, Addressing.toEveryone);

      second.setIdentity('G0ABC-1');
      second.send(<int>[4], to: alice, from: LinkAddress.fromKey(bob.key), protocol: 0, tag: 7);
      final receivingOnFirst = await firstEvents.take();
      expect(receivingOnFirst.whereType<ReceivingEvent>().single.from, LinkAddress.fromKey(bob.key));
      clock.advance(const Duration(milliseconds: 10));
      await secondEvents.take();
      raised = await firstEvents.take();
      final fromBob = raised.whereType<ReceivedEvent>().single;
      expect(fromBob.datagram.toList(), <int>[4]);
      expect(fromBob.from, LinkAddress.fromKey(bob.key));
      expect(raised.whereType<BurstFinishedEvent>().single.decoded, isTrue);

      first.unpair();
      expect(first.peer, isNull);
      expect(second.peer, isNull);
      first.send(<int>[5], to: bob, from: alice, protocol: 0, tag: 8);
      await secondEvents.take();
      clock.advance(const Duration(milliseconds: 10));
      await firstEvents.take();
      expect(await secondEvents.take(), isEmpty);

      expect(() => first.pairWith(first), throwsArgumentError);
      final third = FakeModem(clock: clock);
      first.pairWith(second);
      expect(() => first.pairWith(third), throwsStateError);
      expect(() => third.pairWith(first), throwsStateError);
    });

    test('closing mid-burst closes the peer receiving bracket as not decoded', () async {
      final clock = FakeClock();
      final first = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      final second = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      first.setIdentity('M0LTE-1');
      first.pairWith(second);
      final firstEvents = EventCollector(first.events);
      final secondEvents = EventCollector(second.events);
      addTearDown(firstEvents.dispose);
      addTearDown(secondEvents.dispose);

      first.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      await secondEvents.take();
      await first.close();
      await pumpEventQueue();
      final secondRaised = await secondEvents.take();
      final finished = secondRaised.whereType<BurstFinishedEvent>().single;
      expect(finished.decoded, isFalse);
      expect(secondRaised.whereType<ReceivedEvent>(), isEmpty);
      expect(await secondEvents.take(), isEmpty);
    });
  });

  group('FakeModem close', () {
    test('drops active, queued and scheduled drops with linkClosed and closes the event stream', () async {
      final clock = FakeClock();
      final modem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 10));
      modem.setIdentity('M0LTE-1');
      final events = EventCollector(modem.events);
      addTearDown(events.dispose);

      modem.send(<int>[1], to: bob, from: alice, protocol: 0, tag: 1);
      modem.send(<int>[2], to: bob, from: alice, protocol: 0, tag: 2);
      modem.injectDrops(1, reason: DropReason.expired, delay: const Duration(milliseconds: 50));
      modem.send(<int>[3], to: carol, from: alice, protocol: 0, tag: 3);
      await events.take();

      await modem.close();
      await pumpEventQueue();
      final raised = await events.take();
      final drops = raised.whereType<DroppedEvent>().toList();
      expect(drops.map((event) => event.tag).toSet(), <int>{1, 2, 3});
      expect(drops, hasLength(3));
      expect(drops.every((event) => event.reason == DropReason.linkClosed), isTrue);
      expect(events.done, isTrue);
      expect(modem.isClosed, isTrue);
      expect(() => modem.send(<int>[4], to: bob, from: alice, protocol: 0, tag: 4), throwsStateError);

      await modem.close();
      clock.advance(const Duration(milliseconds: 100));
      await pumpEventQueue();
      expect(events.done, isTrue);
      expect(await events.take(), isEmpty);
    });
  });

  test('optional capability fields default false', () {
    const partial = ModemCapabilities(cancel: true);
    expect(partial.cancel, isTrue);
    expect(partial.adaptive, isFalse);
    expect(partial.receivingBracket, isFalse);
    expect(ModemCapabilities.adaptiveModem.receivingBracket, isTrue);
    expect(ModemCapabilities.plainModem.cancel, isFalse);
  });
}
