import 'package:ax25/ax25.dart';
import 'package:ax25/ofdm_fm_tuning.dart';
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
        capabilities: ModemCapabilities.plainModem,
        aOptions: const Ax25LinkOptions(n1: 256, k: 7, n2: 5, t1: Duration(seconds: 4)),
        bOptions: const Ax25LinkOptions(n1: 128, k: 3, n2: 8, t1: Duration(seconds: 6)),
      );
      addTearDown(rig.close);
      expect(rig.a.state, 'Connected');
      expect(rig.b.state, 'Connected');
      expect(rig.a.context.isExtended, isTrue);
      expect(rig.b.context.isExtended, isTrue);
      expect(rig.a.context.version22, isTrue);
      expect(rig.b.context.version22, isTrue);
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

    test('REJ recovers more than one window without waiting for T1', () async {
      final rig = await Rig.connected(extended: false, aOptions: const Ax25LinkOptions(k: 4));
      addTearDown(rig.close);
      expect(rig.a.context.k, 4);
      rig.aModem.injectDrops(1, reason: DropReason.expired);
      for (var i = 0; i < 6; i++) {
        rig.a.sendData('f$i'.codeUnits);
      }
      await settle();
      await pumpUntil(
        rig.clock,
        () => rig.bJournal.data.length == 6 && rig.a.state == 'Connected' && rig.b.state == 'Connected',
        step: const Duration(milliseconds: 10),
        max: const Duration(seconds: 2),
      );
      expect(rig.bJournal.data, ['f0', 'f1', 'f2', 'f3', 'f4', 'f5']);
      expect(rig.a.context.t1HadExpired, isFalse, reason: 'recovery must be driven by REJ, not a T1 expiry');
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

    test('holds T1 through the Receiving/BurstFinished bracket', () async {
      final rig = await Rig.connected(
        extended: false,
        aOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
        bOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
      );
      addTearDown(rig.close);
      rig.aModem.configureLink(
        LinkAddress.fromAscii(bob.toString()),
        format: 0,
        rateBitsPerSecond: 9600,
        recommendedRateBitsPerSecond: 9600,
        datagramRoom: 256,
        burstRoom: 1100,
        replyWaitUpper: const Duration(milliseconds: 50),
      );
      await settle();
      // LinkTuner's minimum T1 with this advice is 0.05 + 2.5 + 3.75 = 6.3 s.
      // B's reply will take 8 s on air; its ReceivingEvent opens the bracket on
      // A as soon as B starts transmitting.
      rig.bModem.airtime = const Duration(seconds: 8);
      rig.a.sendData('bracket'.codeUnits);
      await settle();
      await pumpFor(rig.clock, const Duration(milliseconds: 20), step: const Duration(milliseconds: 10));
      expect(rig.a.state, 'Connected');
      expect(rig.a.isRunning('T1'), isTrue);
      expect(rig.a.context.t1vMs, LinkTuner.timer(0.05, 9600).inMicroseconds / 1000.0);
      // Without the bracket hold T1 would have expired at about 6.3 s and
      // moved A to TimerRecovery.
      await pumpFor(rig.clock, const Duration(seconds: 7), step: const Duration(milliseconds: 200));
      expect(rig.a.state, 'Connected');
      // When B's burst finishes the RR arrives and clears T1.
      await pumpFor(rig.clock, const Duration(milliseconds: 1300), step: const Duration(milliseconds: 100));
      expect(rig.a.state, 'Connected');
      expect(rig.bJournal.data, ['bracket']);
    });

    test('a plain KISS-style link adapts T1V through the tables SRT smoothing', () async {
      final rig = await Rig.connected(
        capabilities: ModemCapabilities.plainModem,
        aOptions: const Ax25LinkOptions(
          t1: Duration(seconds: 10),
          t2: Duration(seconds: 3),
          k: 6,
        ),
        bOptions: const Ax25LinkOptions(
          t1: Duration(seconds: 10),
          t2: Duration(seconds: 3),
          k: 6,
        ),
      );
      addTearDown(rig.close);
      expect(rig.b.context.k, 6);
      expect(rig.b.context.srtMs, 5000);
      expect(rig.b.context.t1vMs, 10000);
      expect(rig.b.context.rc, 0);

      rig.b.sendData('b'.codeUnits);
      await settle();
      await pumpFor(rig.clock, const Duration(milliseconds: 20));
      expect(rig.b.context.va, 0);
      expect(rig.b.isRunning('T1'), isTrue);
      await pumpFor(rig.clock, const Duration(seconds: 3), step: const Duration(milliseconds: 10));
      await pumpFor(rig.clock, const Duration(milliseconds: 20));
      expect(rig.b.context.va, 1);
      // 3.020 s elapsed of 10 s: SRT = 7/8*5000 + 1/8*3020 = 4752.5 ms.
      expect(rig.b.context.srtMs, 4752.5);
      expect(rig.b.context.t1vMs, 9505);
      expect(rig.b.context.k, 6);
    });

    test('an adaptive FakeModem with no tuning policy keeps configured K and T1 and adapts SRT', () async {
      final rig = await Rig.connected(
        capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true),
        aOptions: const Ax25LinkOptions(
          t1: Duration(seconds: 10),
          t2: Duration(seconds: 3),
          k: 6,
        ),
        bOptions: const Ax25LinkOptions(
          t1: Duration(seconds: 10),
          t2: Duration(seconds: 3),
          k: 6,
        ),
      );
      addTearDown(rig.close);
      expect(rig.b.context.k, 6, reason: 'the configured K applies with no policy');
      expect(rig.b.context.srtMs, 5000);
      expect(rig.b.context.t1vMs, 10000);
      expect(rig.b.context.rc, 0);

      rig.b.sendData('b'.codeUnits);
      await settle();
      await pumpFor(rig.clock, const Duration(milliseconds: 20));
      expect(rig.b.context.va, 0);
      expect(rig.b.isRunning('T1'), isTrue);
      await pumpFor(rig.clock, const Duration(seconds: 3), step: const Duration(milliseconds: 10));
      await pumpFor(rig.clock, const Duration(milliseconds: 20));
      expect(rig.b.context.va, 1);
      // 3.020 s elapsed of 10 s: SRT = 7/8*5000 + 1/8*3020 = 4752.5 ms.
      expect(rig.b.context.srtMs, 4752.5);
      expect(rig.b.context.t1vMs, 9505);
      expect(rig.b.context.k, 6);
    });

    test('bounds the window from LinkState burst room', () async {
      final rig = await Rig.connected(
        extended: false,
        aOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
        bOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
      );
      addTearDown(rig.close);
      rig.aModem.configureLink(
        LinkAddress.fromAscii(bob.toString()),
        format: 0,
        rateBitsPerSecond: 1200,
        recommendedRateBitsPerSecond: 1200,
        datagramRoom: 256,
        burstRoom: 550,
        replyWaitUpper: const Duration(milliseconds: 100),
      );
      await settle();
      expect(rig.a.context.k, 2);
    });
  });

  test('T1 starts at Transmitted, not when the frame is queued', () async {
    final rig = await Rig.connected(
      extended: false,
      aOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
      bOptions: Ax25LinkOptions(tuningPolicy: OfdmFmLinkTuning()),
    );
    addTearDown(rig.close);
    rig.aModem.unpair();
    rig.aModem.configureLink(
      LinkAddress.fromAscii(bob.toString()),
      format: 0,
      rateBitsPerSecond: 9600,
      recommendedRateBitsPerSecond: 9600,
      datagramRoom: 256,
      burstRoom: 1100,
      replyWaitUpper: const Duration(milliseconds: 100),
    );
    await settle();
    rig.aModem.airtime = const Duration(seconds: 4);
    // Occupy the modem for 4 s, then submit the link's frame so it waits in
    // the modem queue behind the dummy burst and goes at 4 to 8 s.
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
    // T1 with this advice is 0.1 + 2.5 + 3.75 = 6.35 s. If it had started at
    // enqueue it would have expired at 6.35 s while the frame was still on
    // air or queued; the frame's Transmitted is not until 8 s.
    await pumpFor(rig.clock, const Duration(seconds: 7), step: const Duration(milliseconds: 250));
    expect(rig.a.state, 'Connected');
    await pumpFor(rig.clock, const Duration(seconds: 1), step: const Duration(milliseconds: 100));
    expect(rig.a.state, 'Connected');
    await pumpFor(rig.clock, const Duration(milliseconds: 6400), step: const Duration(milliseconds: 200));
    expect(rig.a.state, 'TimerRecovery');
  });
}
