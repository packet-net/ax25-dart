import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'link_support.dart';

void main() {
  group('two stations over FakeModem pair mode', () {
    test('connects mod 8 and exchanges I-frames both ways beyond one window', () async {
      final rig = await Rig.connected(
        extended: false,
        aOptions: const Ax25LinkOptions(k: 4),
        bOptions: const Ax25LinkOptions(k: 4),
      );
      addTearDown(rig.close);
      expect(rig.a.state, 'Connected');
      expect(rig.b.state, 'Connected');
      expect(rig.a.context.isExtended, isFalse);

      for (var i = 0; i < 8; i++) {
        rig.a.sendData('a$i'.codeUnits);
      }
      for (var i = 0; i < 4; i++) {
        rig.b.sendData('b$i'.codeUnits);
      }
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.length == 8 && rig.aJournal.data.length == 4,
        max: const Duration(seconds: 20),
      );
      expect(rig.bJournal.data, [for (var i = 0; i < 8; i++) 'a$i']);
      expect(rig.aJournal.data, [for (var i = 0; i < 4; i++) 'b$i']);
      expect(rig.a.state, 'Connected');
      expect(rig.b.state, 'Connected');
    });

    test('connects mod 128 with XID negotiation of n1, k, t1 and n2', () async {
      final rig = await Rig.connected(
        extended: true,
        aOptions: const Ax25LinkOptions(n1: 256, k: 7, n2: 5, t1: Duration(seconds: 4)),
        bOptions: const Ax25LinkOptions(n1: 128, k: 3, n2: 8, t1: Duration(seconds: 6)),
      );
      addTearDown(rig.close);
      expect(rig.a.state, 'Connected');
      expect(rig.b.state, 'Connected');
      expect(rig.a.context.isExtended, isTrue);
      expect(rig.b.context.isExtended, isTrue);
      expect(rig.a.isNegotiatingXid, isFalse);
      expect(rig.b.isNegotiatingXid, isFalse);
      expect(rig.a.context.n1, 128);
      expect(rig.b.context.n1, 128);
      expect(rig.a.context.k, 3);
      expect(rig.b.context.k, 3);
      expect(rig.a.context.n2, 8);
      expect(rig.b.context.n2, 8);
      expect(rig.a.context.t1vMs, 6000);
      expect(rig.b.context.t1vMs, 6000);
      expect(rig.a.context.srejEnabled, isTrue);
      expect(rig.b.context.srejEnabled, isTrue);

      for (var i = 0; i < 5; i++) {
        rig.a.sendData('x$i'.codeUnits);
      }
      await settle();
      await pumpUntil(rig.clock, () => rig.bJournal.data.length == 5, max: const Duration(seconds: 10));
      expect(rig.bJournal.data, ['x0', 'x1', 'x2', 'x3', 'x4']);
    });

    test('disconnects cleanly with DISC and UA', () async {
      final rig = await Rig.connected(extended: false);
      addTearDown(rig.close);
      rig.a.disconnect();
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.a.state == 'Disconnected' && rig.b.state == 'Disconnected',
        max: const Duration(seconds: 3),
      );
      expect(rig.bJournal.signals.where((s) => s.type == DataLinkSignalType.disconnectIndication), isNotEmpty);
      expect(rig.aJournal.signals.where((s) => s.type == DataLinkSignalType.disconnectConfirm), isNotEmpty);
    });

    test('DM on connect to a non-listening station', () async {
      final clock = FakeClock();
      final aModem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 20));
      final bModem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 20));
      aModem.pairWith(bModem);
      final aHost = Ax25Host(aModem, identity: alice, clock: clock);
      final bHost = Ax25Host(bModem, identity: bob, clock: clock);
      addTearDown(aHost.close);
      addTearDown(bHost.close);
      final a = aHost.addLink(bob);
      final aj = Journal()..attach(a);
      a.connect(extended: false);
      await settle();
      await pumpUntil(clock, () => a.state == 'Disconnected' && aj.signals.isNotEmpty, max: const Duration(seconds: 2));
      expect(aj.signals.any((s) => s.type == DataLinkSignalType.disconnectIndication), isTrue);
      expect(bHost.addLink(alice).state, 'Disconnected');
    });

    test('saves DL_DISCONNECT during connect and acts on it once connected', () async {
      final clock = FakeClock();
      final aModem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 20));
      final bModem = FakeModem(clock: clock, airtime: const Duration(milliseconds: 20));
      aModem.pairWith(bModem);
      final aHost = Ax25Host(aModem, identity: alice, clock: clock);
      final bHost = Ax25Host(bModem, identity: bob, clock: clock);
      addTearDown(aHost.close);
      addTearDown(bHost.close);
      final a = aHost.addLink(bob);
      final b = bHost.addLink(alice);
      final aj = Journal()..attach(a);
      final bj = Journal()..attach(b);
      a.connect(extended: false);
      await settle();
      expect(a.state, 'AwaitingConnection');
      a.disconnect();
      await settle();
      expect(a.state, 'AwaitingConnection');
      expect(a.context.heldEvents.map((e) => e.name.canonical), ['DL_DISCONNECT_request']);
      await pumpUntil(
        clock,
        () => a.state == 'Disconnected' && b.state == 'Disconnected',
        max: const Duration(seconds: 3),
      );
      expect(aj.signals.any((s) => s.type == DataLinkSignalType.connectConfirm), isTrue);
      expect(aj.signals.any((s) => s.type == DataLinkSignalType.disconnectConfirm), isTrue);
      expect(bj.signals.any((s) => s.type == DataLinkSignalType.disconnectIndication), isTrue);
    });

    test('recovers a lost I-frame through T1 and delivers it', () async {
      final rig = await Rig.connected(extended: false);
      addTearDown(rig.close);
      rig.aModem.injectDrops(1, reason: DropReason.expired);
      rig.a.sendData('lost'.codeUnits);
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.contains('lost') && rig.a.state == 'Connected',
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 30),
      );
      expect(rig.bJournal.data, ['lost']);
    });

    test('REJ path recovers two frames with the first dropped', () async {
      final rig = await Rig.connected(extended: false);
      addTearDown(rig.close);
      rig.aModem.injectDrops(1, reason: DropReason.expired);
      rig.a.sendData('one'.codeUnits);
      rig.a.sendData('two'.codeUnits);
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.length == 2 && rig.a.state == 'Connected' && rig.b.state == 'Connected',
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 30),
      );
      expect(rig.bJournal.data, ['one', 'two']);
    });

    test('SREJ path recovers selectively with the first frame dropped (mod 128)', () async {
      final rig = await Rig.connected(extended: true);
      addTearDown(rig.close);
      rig.aModem.injectDrops(1, reason: DropReason.expired);
      rig.a.sendData('one'.codeUnits);
      rig.a.sendData('two'.codeUnits);
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.length == 2 && rig.a.state == 'Connected' && rig.b.state == 'Connected',
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 30),
      );
      expect(rig.bJournal.data, ['one', 'two']);
    });

    test('RNR busy stops I-frames until the busy condition clears', () async {
      final rig = await Rig.connected(extended: false);
      addTearDown(rig.close);
      rig.b.flowOff();
      await settle();
      await pumpFor(rig.clock, const Duration(milliseconds: 100));
      expect(rig.b.context.ownReceiverBusy, isTrue);
      expect(rig.a.context.peerReceiverBusy, isTrue);
      rig.a.sendData('wait'.codeUnits);
      await settle();
      await pumpFor(rig.clock, const Duration(seconds: 1));
      expect(rig.bJournal.data, isEmpty);
      rig.b.flowOn();
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.contains('wait'),
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      expect(rig.a.context.peerReceiverBusy, isFalse);
    });
  });

  test('T1 starts at Transmitted, not when the frame is queued', () async {
    final rig = await Rig.connected(extended: false);
    addTearDown(rig.close);
    rig.aModem.unpair();
    rig.aModem.configureLink(
      LinkAddress.fromAscii(bob.toString()),
      format: 0,
      rateBitsPerSecond: 9600,
      datagramRoom: 256,
      replyWaitUpper: const Duration(milliseconds: 100),
    );
    await settle();
    rig.aModem.airtime = const Duration(seconds: 1);
    // Occupy the modem for 1 s, then submit the link's frame so it waits in
    // the modem queue behind the dummy burst.
    final dummy = rig.aModem.send(
      <int>[1, 2, 3],
      to: LinkAddress.fromAscii(bob.toString()),
      from: LinkAddress.fromAscii(alice.toString()),
      protocol: 0,
      tag: 999999,
    );
    expect(dummy, isA<SendAccepted>());
    rig.a.sendData('late'.codeUnits);
    await settle();
    expect(rig.a.state, 'Connected');
    // At 1.5 s the dummy burst has gone and the data frame is on air; its
    // Transmitted has not arrived, so T1 has not started and has not expired.
    await pumpFor(rig.clock, const Duration(milliseconds: 1500), step: const Duration(milliseconds: 50));
    expect(rig.a.state, 'Connected');
    // At 2 s the data frame's burst finishes: Transmitted now starts T1
    // (100 ms reply wait plus about 13 ms ack airtime at 9600 baud).
    rig.clock.advance(const Duration(milliseconds: 500));
    await settle();
    expect(rig.a.state, 'Connected');
    rig.clock.advance(const Duration(milliseconds: 200));
    await settle();
    expect(rig.a.state, 'TimerRecovery');
  });
}
