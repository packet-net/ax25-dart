import 'dart:async';

import 'package:ax25/ax25.dart';
import 'package:ax25/ofdm_fm_tuning.dart';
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

void _configureAdaptiveLinks(FakeModem aModem, FakeModem bModem) {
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
    _configureAdaptiveLinks(aModem, bModem);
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

final class _RecordingModem implements PacketModem {
  _RecordingModem(this._inner);

  final PacketModem _inner;
  final List<Ax25Frame> sentFrames = <Ax25Frame>[];

  @override
  ModemCapabilities get capabilities => _inner.capabilities;

  @override
  Duration get now => _inner.now;

  @override
  Stream<ModemEvent> get events => _inner.events;

  @override
  IdentityResult setIdentity(String callsign) => _inner.setIdentity(callsign);

  @override
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  }) {
    try {
      sentFrames.add(decodeFrame(datagram));
    } catch (_) {
      try {
        sentFrames.add(decodeFrame(datagram, extended: true));
      } catch (_) {
        // Not a complete AX.25 frame; record nothing.
      }
    }
    return _inner.send(
      datagram,
      to: to,
      from: from,
      protocol: protocol,
      tag: tag,
      reportWanted: reportWanted,
      priority: priority,
    );
  }

  @override
  int cancelTag(int tag) => _inner.cancelTag(tag);

  @override
  int cancelAddress(LinkAddress address) => _inner.cancelAddress(address);

  @override
  List<LinkStateEvent> snapshot() => _inner.snapshot();

  @override
  Future<void> close() => _inner.close();
}

final class _EventFaultModem implements PacketModem {
  _EventFaultModem(this._inner) {
    _innerSubscription = _inner.events.listen(
      (event) {
        if (!_events.isClosed) _events.add(event);
      },
      onDone: () {
        if (!_events.isClosed) unawaited(_events.close());
      },
    );
  }

  final PacketModem _inner;
  final StreamController<ModemEvent> _events = StreamController<ModemEvent>.broadcast();
  late final StreamSubscription<ModemEvent> _innerSubscription;

  void emitError(Object error, StackTrace stackTrace) {
    if (!_events.isClosed) _events.addError(error, stackTrace);
  }

  @override
  ModemCapabilities get capabilities => _inner.capabilities;

  @override
  Duration get now => _inner.now;

  @override
  Stream<ModemEvent> get events => _events.stream;

  @override
  IdentityResult setIdentity(String callsign) => _inner.setIdentity(callsign);

  @override
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  }) =>
      _inner.send(
        datagram,
        to: to,
        from: from,
        protocol: protocol,
        tag: tag,
        reportWanted: reportWanted,
        priority: priority,
      );

  @override
  int cancelTag(int tag) => _inner.cancelTag(tag);

  @override
  int cancelAddress(LinkAddress address) => _inner.cancelAddress(address);

  @override
  List<LinkStateEvent> snapshot() => _inner.snapshot();

  @override
  Future<void> close() async {
    await _inner.close();
    await _innerSubscription.cancel();
    if (!_events.isClosed) await _events.close();
  }
}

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

    test('refuses a connect to an extra callsign nobody listens on fast', () async {
      final setup = await _makeStations(
        bCallsigns: <Callsign>[bob2],
        options: const Ax25LinkOptions(t1: Duration(seconds: 2), n2: 10),
      );
      await _addTeardown(setup);

      Object? failure;
      var settled = false;
      final future = setup.a.connect(bob2).then<void>(
        (session) {
          fail('connect to an unlistened extra callsign should be refused');
        },
        onError: (Object error) {
          failure = error;
          settled = true;
        },
      );
      await pumpUntil(
        setup.clock,
        () => settled,
        step: const Duration(milliseconds: 20),
        max: const Duration(seconds: 1),
      );
      await future;
      expect(failure, isA<Ax25ConnectRefused>());
      expect(setup.clock.now, lessThan(const Duration(seconds: 1)));
    });

    test('listen called twice for different callsigns returns working subscriptions', () async {
      final setup = await _makeStations(
        aCallsigns: <Callsign>[alice2],
        bCallsigns: <Callsign>[bob2],
      );
      await _addTeardown(setup);

      final firstAccepted = <Ax25Session>[];
      final secondAccepted = <Ax25Session>[];
      final firstStream = setup.b.listen(callsigns: <Callsign>[bob]);
      final secondStream = setup.b.listen(callsigns: <Callsign>[bob2]);
      firstStream.listen(firstAccepted.add);
      secondStream.listen(secondAccepted.add);
      expect(setup.b.isListening(bob), isTrue);
      expect(setup.b.isListening(bob2), isTrue);

      var settled = 0;
      final first = setup.a.connect(bob).then<void>((session) => settled++);
      final second = setup.a.connect(bob2, from: alice2).then<void>((session) => settled++);
      await pumpUntil(
        setup.clock,
        () => settled == 2 && firstAccepted.length == 2 && secondAccepted.length == 2,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      await first;
      await second;
      final expected = <String>{'$bob|$alice', '$bob2|$alice2'};
      expect(<String>{for (final session in firstAccepted) '${session.local}|${session.remote}'}, expected);
      expect(<String>{for (final session in secondAccepted) '${session.local}|${session.remote}'}, expected);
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
      final via2 = <Callsign>[Callsign('DIGI', 2)];
      await setup.a.sendUi(bob, 'beacon'.codeUnits, via: via2);
      await setup.b.sendUi(alice, 'reply'.codeUnits);
      await pumpUntil(setup.clock, () => atB.length == 2 && atA.length == 2, max: const Duration(seconds: 5));
      expect(String.fromCharCodes(atB.last.info), 'beacon');
      expect(atB.last.via, orderedEquals(via2));
      expect(String.fromCharCodes(atA.last.info), 'reply');

      final received = <int>[];
      bSession.data.listen(received.addAll);
      await aSession.write('still connected'.codeUnits);
      await pumpUntil(setup.clock, () => received.length == 15, max: const Duration(seconds: 10));
      expect(String.fromCharCodes(received), 'still connected');
    });

    test('pausing data sends RNR, bounds frames in flight and resuming sends RR', () async {
      final clock = FakeClock();
      final aFake = FakeModem(
        clock: clock,
        airtime: const Duration(milliseconds: 20),
        capabilities: ModemCapabilities.adaptiveModem,
      );
      final bFake = FakeModem(
        clock: clock,
        airtime: const Duration(milliseconds: 20),
        capabilities: ModemCapabilities.adaptiveModem,
      );
      aFake.pairWith(bFake);
      _configureAdaptiveLinks(aFake, bFake);
      final aModem = _RecordingModem(aFake);
      final bModem = _RecordingModem(bFake);
      const options = Ax25LinkOptions(n1: 2048, k: 2);
      final a = Ax25Station(aModem, callsign: alice, clock: clock, options: options);
      final b = Ax25Station(bModem, callsign: bob, clock: clock, options: options);
      addTearDown(() async {
        await a.close();
        await b.close();
      });

      final inbound = <Ax25Session>[];
      b.listen().listen(inbound.add);
      Ax25Session? aSession;
      var settled = false;
      final connectFuture = a.connect(bob).then<void>(
        (session) {
          aSession = session;
          settled = true;
        },
        onError: (Object error) {
          fail('connect failed: $error');
        },
      );
      await pumpUntil(
        clock,
        () => inbound.length == 1 && settled,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      await connectFuture;
      final bSession = inbound.single;
      final received = <List<int>>[];
      final subscription = bSession.data.listen(received.add);

      subscription.pause();
      final payload = _pattern(2048 * 5 - 17, 13);
      await aSession!.write(payload);
      await pumpFor(clock, const Duration(seconds: 2), step: const Duration(milliseconds: 50));

      final sentWhilePaused = aModem.sentFrames.where((frame) => frame.type == Ax25FrameType.i).length;
      expect(
        bModem.sentFrames.where((frame) => frame.type == Ax25FrameType.rnr),
        isNotEmpty,
        reason: 'pausing the data subscription sends flow-off',
      );
      expect(sentWhilePaused, inInclusiveRange(1, 2), reason: 'at most one window of frames is in flight');
      expect(received, isEmpty, reason: 'a paused subscription receives nothing');

      subscription.resume();
      await pumpUntil(
        clock,
        () => received.fold<int>(0, (total, chunk) => total + chunk.length) == payload.length,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 20),
      );
      expect(received, hasLength(5));
      expect(<int>[for (final chunk in received) ...chunk], orderedEquals(payload));
      expect(
        aModem.sentFrames.where((frame) => frame.type == Ax25FrameType.i).length,
        greaterThanOrEqualTo(5),
      );
      expect(
        bModem.sentFrames.where((frame) => frame.type == Ax25FrameType.rr && frame.isCommand),
        isNotEmpty,
        reason: 'resuming the data subscription sends flow-on',
      );
    });

    test('UI responses are not emitted on the ui stream', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      final atB = <Ax25UiFrame>[];
      setup.b.ui.listen(atB.add);

      final response = Ax25Frame.ui(
        destination: bob,
        source: alice,
        info: 'answer'.codeUnits,
        isCommand: false,
      );
      expect(response.isCommand, isFalse);
      expect(response.isResponse, isTrue);
      final answer = setup.aModem.send(
        response.toBytes(),
        to: LinkAddress.fromAscii(bob.toString()),
        from: LinkAddress.fromAscii(alice.toString()),
        protocol: 0,
        tag: 1000,
      );
      expect(answer, isA<SendAccepted>());
      await pumpFor(setup.clock, const Duration(milliseconds: 100), step: const Duration(milliseconds: 20));
      expect(atB, isEmpty);

      await setup.a.sendUi(bob, 'command'.codeUnits);
      await pumpUntil(setup.clock, () => atB.length == 1, max: const Duration(seconds: 5));
      expect(String.fromCharCodes(atB.single.info), 'command');
    });

    test('ui is broadcast and does not buffer frames before a subscription', () async {
      final setup = await _makeStations();
      await _addTeardown(setup);
      await setup.a.sendUi(bob, 'early'.codeUnits);
      await pumpFor(setup.clock, const Duration(milliseconds: 100), step: const Duration(milliseconds: 20));

      final first = <Ax25UiFrame>[];
      final second = <Ax25UiFrame>[];
      setup.b.ui.listen(first.add);
      setup.b.ui.listen(second.add);
      await setup.a.sendUi(bob, 'late'.codeUnits);
      await pumpUntil(setup.clock, () => first.length == 1 && second.length == 1, max: const Duration(seconds: 5));
      expect(String.fromCharCodes(first.single.info), 'late');
      expect(String.fromCharCodes(second.single.info), 'late');
    });

    test('a modem event stream error is reported and does not close the station', () async {
      final clock = FakeClock();
      final aFake = FakeModem(
        clock: clock,
        airtime: const Duration(milliseconds: 20),
        capabilities: ModemCapabilities.adaptiveModem,
      );
      final bFake = FakeModem(
        clock: clock,
        airtime: const Duration(milliseconds: 20),
        capabilities: ModemCapabilities.adaptiveModem,
      );
      aFake.pairWith(bFake);
      _configureAdaptiveLinks(aFake, bFake);
      final aModem = _EventFaultModem(aFake);
      const options = Ax25LinkOptions(n1: 2048, k: 2);
      final a = Ax25Station(aModem, callsign: alice, clock: clock, options: options);
      final b = Ax25Station(bFake, callsign: bob, clock: clock, options: options);
      addTearDown(() async {
        await a.close();
        await b.close();
      });

      final errors = <Object>[];
      a.errors.listen(errors.add);
      aModem.emitError(StateError('modem glitch'), StackTrace.current);
      await pumpFor(clock, const Duration(milliseconds: 20));
      expect(errors, hasLength(1));
      expect(errors.single, isA<StateError>());
      expect(a.isClosed, isFalse);

      final inbound = <Ax25Session>[];
      b.listen().listen(inbound.add);
      Ax25Session? aSession;
      var settled = false;
      final connectFuture = a.connect(bob).then<void>(
        (session) {
          aSession = session;
          settled = true;
        },
        onError: (Object error) {
          fail('station should still connect after a modem event stream error: $error');
        },
      );
      await pumpUntil(
        clock,
        () => inbound.length == 1 && settled,
        step: const Duration(milliseconds: 50),
        max: const Duration(seconds: 15),
      );
      await connectFuture;
      expect(aSession, isNotNull);
      expect(a.isClosed, isFalse);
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

  test('Ax25LinkOptions.copyWith replaces only named fields', () {
    const quirks = Ax25SessionQuirks(ax25Spec9AckProgressResetsRc: false);
    const base = Ax25LinkOptions(
      t1: Duration(seconds: 7),
      t2: Duration(seconds: 2),
      t3: Duration(seconds: 20),
      tm201: Duration(seconds: 4),
      n1: 128,
      n2: 5,
      k: 3,
      halfDuplex: false,
      acceptIncoming: false,
      segmenterReassembler: true,
      quirks: quirks,
    );
    final copy = base.copyWith(acceptIncoming: true, k: 6, n1: 256);
    expect(copy.t1, base.t1);
    expect(copy.t2, base.t2);
    expect(copy.t3, base.t3);
    expect(copy.tm201, base.tm201);
    expect(copy.n1, 256);
    expect(copy.n2, base.n2);
    expect(copy.k, 6);
    expect(copy.halfDuplex, base.halfDuplex);
    expect(copy.acceptIncoming, isTrue);
    expect(copy.segmenterReassembler, base.segmenterReassembler);
    expect(identical(copy.quirks, base.quirks), isTrue);
  });

  test('Ax25LinkOptions.copyWith carries the tuning policy', () {
    final policy = LinkTuningPolicyStub();
    final replacement = LinkTuningPolicyStub();
    final configured = Ax25LinkOptions(tuningPolicy: policy);
    expect(identical(configured.copyWith(acceptIncoming: true, k: 6).tuningPolicy, policy), isTrue);
    expect(identical(configured.copyWith(tuningPolicy: replacement).tuningPolicy, replacement), isTrue);
    expect(configured.copyWith(clearTuningPolicy: true).tuningPolicy, isNull);
  });

  test('Ax25Station selects the tuning policy through its options', () async {
    final clock = FakeClock();
    final fake = FakeModem(clock: clock, airtime: const Duration(milliseconds: 20));
    final recording = _RecordingModem(fake);
    final station = Ax25Station(
      recording,
      callsign: alice,
      clock: clock,
      options: Ax25LinkOptions(
        t1: const Duration(seconds: 1),
        n2: 3,
        k: 1,
        tuningPolicy: OfdmFmLinkTuning(),
      ),
    );
    addTearDown(station.close);
    Object? failure;
    var settled = false;
    final future = station.connect(bob).then<void>(
      (_) {
        fail('connect to an unpaired modem should not complete');
      },
      onError: (Object error) {
        failure = error;
        settled = true;
      },
    );
    await pumpFor(clock, const Duration(seconds: 2), step: const Duration(milliseconds: 50));
    final sabms = recording.sentFrames.where((frame) => frame.type == Ax25FrameType.sabm).toList();
    expect(sabms, hasLength(1), reason: 'the selected policy gives first-contact T1=30 s, not the configured 1 s');
    expect(settled, isFalse);
    await station.close();
    await future;
    expect(failure, isA<Ax25ConnectClosed>());
  });
}

final class LinkTuningPolicyStub implements LinkTuningPolicy {
  @override
  LinkTuning? initial() => null;

  @override
  LinkTuning? onLinkState(LinkStateEvent event) => null;

  @override
  LinkTuning? onTransmitted(TransmittedEvent event, LinkStateEvent? linkState) => null;

  @override
  void onDisconnected() {}

  @override
  LinkTuningPolicy newLink() => LinkTuningPolicyStub();
}
