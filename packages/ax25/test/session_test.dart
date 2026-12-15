import 'dart:async';

import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'link_support.dart';

final Callsign alice2 = Callsign('ALICE', 2);
final Callsign bob2 = Callsign('BOB', 2);

final class _Setup {
  _Setup(this.clock, this.aModem, this.bModem, this.a, this.b);

  final FakeClock clock;
  final FakeModem aModem;
  final FakeModem bModem;
  final Ax25Station a;
  final Ax25Station b;
}

Future<_Setup> _makeStations({
  ModemCapabilities capabilities = ModemCapabilities.adaptiveModem,
  Ax25LinkOptions options = const Ax25LinkOptions(n1: 2048, k: 2),
  List<Callsign> aCallsigns = const <Callsign>[],
  List<Callsign> bCallsigns = const <Callsign>[],
  Duration airtime = const Duration(milliseconds: 20),
  bool configureLinks = true,
}) async {
  final clock = FakeClock();
  final aModem = FakeModem(clock: clock, airtime: airtime, capabilities: capabilities);
  final bModem = FakeModem(clock: clock, airtime: airtime, capabilities: capabilities);
  aModem.pairWith(bModem);
  if (configureLinks && capabilities.adaptive) {
    for (final to in <Callsign>[bob, bob2]) {
      aModem.configureLink(
        LinkAddress.fromAscii(to.toString()),
        format: 0,
        rateBitsPerSecond: 1200,
        recommendedRateBitsPerSecond: 1200,
        datagramRoom: 4096,
        burstRoom: 600,
        replyWaitUpper: const Duration(milliseconds: 100),
      );
    }
    for (final to in <Callsign>[alice, alice2]) {
      bModem.configureLink(
        LinkAddress.fromAscii(to.toString()),
        format: 0,
        rateBitsPerSecond: 1200,
        recommendedRateBitsPerSecond: 1200,
        datagramRoom: 4096,
        burstRoom: 600,
        replyWaitUpper: const Duration(milliseconds: 100),
      );
    }
  }
  final a = Ax25Station(aModem, callsign: alice, callsigns: aCallsigns, clock: clock, options: options);
  final b = Ax25Station(bModem, callsign: bob, callsigns: bCallsigns, clock: clock, options: options);
  return _Setup(clock, aModem, bModem, a, b);
}

Future<void> _addTeardown(_Setup setup) async {
  addTearDown(() async {
    await setup.a.close();
    await setup.b.close();
  });
}

Future<(Ax25Session, List<Ax25Session>)> _connect(
  _Setup setup, {
  Callsign? from,
  Callsign? to,
  int expectedInbound = 1,
  List<Ax25Session>? accepted,
}) async {
  final inbound = accepted ?? <Ax25Session>[];
  if (accepted == null) {
    setup.b.listen().listen(inbound.add);
  }
  Ax25Session? session;
  Object? failure;
  var settled = false;
  final future = setup.a.connect(to ?? bob, from: from).then<void>(
    (value) {
      session = value;
      settled = true;
    },
    onError: (Object error) {
      failure = error;
      settled = true;
    },
  );
  await pumpUntil(
    setup.clock,
    () => inbound.length >= expectedInbound && settled,
    step: const Duration(milliseconds: 50),
    max: const Duration(seconds: 10),
  );
  await future;
  if (failure != null) throw failure!;
  return (session!, inbound);
}

List<int> _pattern(int length, int seed) => <int>[for (var i = 0; i < length; i++) (i * 31 + seed) & 0xff];

void main() {
  group('two stations over FakeModem pair mode', () {
    test('connects, exchanges data larger than N1 and one window both ways, and reports addresses', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      final (aSession, inbound) = await _connect(setup);
      final bSession = inbound.first;

      expect(aSession.local, alice);
      expect(aSession.remote, bob);
      expect(aSession.isClosed, isFalse);
      expect(bSession.local, bob);
      expect(bSession.remote, alice);

      final n1 = 2048;
      final aPayload = _pattern(n1 * 3 - 37, 1);
      final bPayload = _pattern(n1 * 4 - 11, 2);
      expect(aPayload.length, greaterThan(n1));
      expect(bPayload.length, greaterThan(n1));

      final atB = <int>[];
      final atA = <int>[];
      final bData = bSession.data.listen(atB.addAll);
      final aData = aSession.data.listen(atA.addAll);

      await aSession.write(aPayload);
      await bSession.write(bPayload);
      await pumpUntil(
        setup.clock,
        () => atB.length == aPayload.length && atA.length == bPayload.length,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 30),
      );
      expect(atB, orderedEquals(aPayload));
      expect(atA, orderedEquals(bPayload));
      expect(aSession.isClosed, isFalse);
      expect(bSession.isClosed, isFalse);

      await aData.cancel();
      await bData.cancel();
    });

    test('disconnects cleanly from either side with the right reasons', () async {
      for (final initiator in <String>['a', 'b']) {
        final setup = await _makeStations();
        await _addTeardown(setup);
        final (aSession, inbound) = await _connect(setup);
        final bSession = inbound.first;

        Ax25CloseReason? aReason;
        Ax25CloseReason? bReason;
        aSession.done.then((reason) => aReason = reason);
        bSession.done.then((reason) => bReason = reason);

        final Future<void> disconnect;
        if (initiator == 'a') {
          disconnect = aSession.disconnect();
        } else {
          disconnect = bSession.disconnect();
        }
        await pumpUntil(
          setup.clock,
          () => aReason != null && bReason != null,
          step: const Duration(milliseconds: 50),
          max: const Duration(seconds: 10),
        );
        await disconnect;
        if (initiator == 'a') {
          expect(aReason, Ax25CloseReason.localDisconnect);
          expect(bReason, Ax25CloseReason.remoteDisconnect);
        } else {
          expect(bReason, Ax25CloseReason.localDisconnect);
          expect(aReason, Ax25CloseReason.remoteDisconnect);
        }
        expect(aSession.isClosed, isTrue);
        expect(bSession.isClosed, isTrue);
        expect(aSession.closeReason, aReason);
        expect(bSession.closeReason, bReason);
      }
    });

    test('refuses an inbound connect with DM when nobody listens', () async {
      final setup = await _makeStations(options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 3));
      await _addTeardown(setup);

      Object? failure;
      Ax25Session? connected;
      var settled = false;
      final future = setup.a.connect(bob).then<void>(
        (session) {
          connected = session;
          settled = true;
        },
        onError: (Object error) {
          failure = error;
          settled = true;
        },
      );
      await pumpUntil(setup.clock, () => settled,
          step: const Duration(milliseconds: 50), max: const Duration(seconds: 5));
      await future;
      expect(connected, isNull);
      expect(failure, isA<Ax25ConnectRefused>());
      expect(failure.toString(), contains('DM'));
      expect(failure.toString(), isNot(contains('\n')));
    });

    test('listens for one callsign while refusing another callsign with DM', () async {
      final setup = await _makeStations(bCallsigns: <Callsign>[bob2]);
      await _addTeardown(setup);

      final inbound = <Ax25Session>[];
      setup.b.listen(callsigns: <Callsign>[bob2]).listen(inbound.add);

      Object? failure;
      var refusedSettled = false;
      final refused = setup.a.connect(bob).then<void>(
        (session) {
          fail('connect to an unlistened callsign should be refused');
        },
        onError: (Object error) {
          failure = error;
          refusedSettled = true;
        },
      );
      await pumpUntil(
        setup.clock,
        () => refusedSettled,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 5),
      );
      await refused;
      expect(failure, isA<Ax25ConnectRefused>());

      Ax25Session? session;
      var acceptedSettled = false;
      final accepted = setup.a.connect(bob2).then<void>(
        (value) {
          session = value;
          acceptedSettled = true;
        },
        onError: (Object error) {
          fail('connect to a listened callsign failed: $error');
        },
      );
      await pumpUntil(
        setup.clock,
        () => inbound.length == 1 && acceptedSettled,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 10),
      );
      await accepted;
      expect(session, isNotNull);
      expect(session!.remote, bob2);
      expect(inbound.single.local, bob2);
      expect(inbound.single.remote, alice);
    });

    test('times out a connect after N2 retries with a typed error', () async {
      final setup = await _makeStations(
        capabilities: ModemCapabilities.plainModem,
        options: const Ax25LinkOptions(
          t1: Duration(milliseconds: 100),
          n2: 2,
          n1: 256,
        ),
        configureLinks: false,
      );
      await _addTeardown(setup);
      setup.aModem.injectDrops(20, reason: DropReason.expired);

      Object? failure;
      var settled = false;
      final future = setup.a.connect(bob).then<void>(
        (session) {
          fail('connect should time out');
        },
        onError: (Object error) {
          failure = error;
          settled = true;
        },
      );
      await pumpUntil(
        setup.clock,
        () => settled,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 10),
      );
      await future;
      expect(failure, isA<Ax25ConnectTimedOut>());
      expect(failure.toString(), contains('timed out'));
      expect(failure.toString(), isNot(contains('\n')));
    });

    test('accepts two simultaneous inbound sessions from different callsigns', () async {
      final setup = await _makeStations(
        aCallsigns: <Callsign>[alice2],
        bCallsigns: <Callsign>[bob2],
      );
      await _addTeardown(setup);

      final inbound = <Ax25Session>[];
      setup.b.listen().listen(inbound.add);

      var settled = 0;
      final first = setup.a.connect(bob).then((session) {
        settled++;
        return session;
      });
      final second = setup.a.connect(bob2, from: alice2).then((session) {
        settled++;
        return session;
      });
      await pumpUntil(
        setup.clock,
        () => inbound.length == 2 && settled == 2,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      final firstSession = await first;
      final secondSession = await second;
      expect(inbound, hasLength(2));
      expect(
        <String>{for (final session in inbound) '${session.local}|${session.remote}'},
        <String>{'$bob|$alice', '$bob2|$alice2'},
      );
      expect(firstSession.remote, bob);
      expect(secondSession.remote, bob2);

      final byRemote = <Callsign, Ax25Session>{for (final session in inbound) session.remote: session};
      final firstAtB = <int>[];
      final secondAtB = <int>[];
      byRemote[alice]!.data.listen(firstAtB.addAll);
      byRemote[alice2]!.data.listen(secondAtB.addAll);
      await firstSession.write('first session'.codeUnits);
      await secondSession.write('second session'.codeUnits);
      await pumpUntil(
        setup.clock,
        () => firstAtB.length == 13 && secondAtB.length == 14,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      expect(String.fromCharCodes(firstAtB), 'first session');
      expect(String.fromCharCodes(secondAtB), 'second session');
    });

    test('sends and receives UI frames both ways through the same station', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      final atB = <Ax25UiFrame>[];
      final atA = <Ax25UiFrame>[];
      setup.b.ui.listen(atB.add);
      setup.a.ui.listen(atA.add);

      final via = <Callsign>[Callsign('DIGI', 1)];
      await setup.a.sendUi(
        bob,
        const <int>[1, 2, 3],
        pid: Ax25Pid.netRom,
        via: via,
      );
      await pumpUntil(setup.clock, () => atB.isNotEmpty, max: const Duration(seconds: 5));
      expect(atB.single.source, alice);
      expect(atB.single.destination, bob);
      expect(atB.single.pid, Ax25Pid.netRom);
      expect(atB.single.info, orderedEquals(<int>[1, 2, 3]));
      expect(atB.single.via, orderedEquals(via));

      await setup.b.sendUi(alice, const <int>[9, 8, 7, 6]);
      await pumpUntil(setup.clock, () => atA.isNotEmpty, max: const Duration(seconds: 5));
      expect(atA.single.source, bob);
      expect(atA.single.destination, alice);
      expect(atA.single.pid, Ax25Pid.noLayer3);
      expect(atA.single.info, orderedEquals(<int>[9, 8, 7, 6]));

      // The same stations also hold a connected session at the same time.
      final (aSession, inbound) = await _connect(setup);
      final bSession = inbound.first;
      await setup.a.sendUi(bob, 'beacon'.codeUnits);
      await setup.b.sendUi(alice, 'reply'.codeUnits);
      await pumpUntil(setup.clock, () => atB.length == 2 && atA.length == 2, max: const Duration(seconds: 5));
      expect(String.fromCharCodes(atB.last.info), 'beacon');
      expect(String.fromCharCodes(atA.last.info), 'reply');

      final received = <int>[];
      bSession.data.listen(received.addAll);
      await aSession.write('still connected'.codeUnits);
      await pumpUntil(setup.clock, () => received.length == 15, max: const Duration(seconds: 10));
      expect(String.fromCharCodes(received), 'still connected');
    });

    test('station close ends a session with linkClosed and fails a pending connect', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      final (aSession, inbound) = await _connect(setup);
      final bSession = inbound.first;

      Ax25CloseReason? aReason;
      aSession.done.then((reason) => aReason = reason);
      await setup.a.close();
      await pumpUntil(setup.clock, () => aReason != null, max: const Duration(seconds: 5));
      expect(aReason, Ax25CloseReason.linkClosed);
      expect(aSession.isClosed, isTrue);

      final pendingSetup = await _makeStations();
      await _addTeardown(pendingSetup);
      Object? failure;
      var settled = false;
      final pending = pendingSetup.a.connect(bob).then<void>(
        (session) {
          fail('connect should fail when the station closes');
        },
        onError: (Object error) {
          failure = error;
          settled = true;
        },
      );
      await pendingSetup.a.close();
      await pumpUntil(pendingSetup.clock, () => settled, max: const Duration(seconds: 5));
      await pending;
      expect(failure, isA<Ax25ConnectClosed>());
      expect(bSession.isClosed, isFalse);
    });

    test('modem close ends an active session with linkClosed', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      final (aSession, inbound) = await _connect(setup);
      final bSession = inbound.first;
      Ax25CloseReason? aReason;
      Ax25CloseReason? bReason;
      aSession.done.then((reason) => aReason = reason);
      bSession.done.then((reason) => bReason = reason);
      await setup.aModem.close();
      await pumpUntil(setup.clock, () => aReason != null, max: const Duration(seconds: 5));
      expect(aReason, Ax25CloseReason.linkClosed);
      expect(bReason, isNull, reason: 'the other station has not learned of the closure yet');
      expect(setup.a.isClosed, isTrue);
    });
  });
}
