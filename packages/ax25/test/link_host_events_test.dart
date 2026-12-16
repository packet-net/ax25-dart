import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:ax25/ofdm_fm_tuning.dart';
import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'link_support.dart';

final class _TestByteLink implements ByteLink {
  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closed = Completer<void>();
  final List<Uint8List> writes = <Uint8List>[];

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> write(List<int> data) async {
    writes.add(Uint8List.fromList(data));
  }

  @override
  Future<void> close() async {
    if (!_closed.isCompleted) _closed.complete();
    if (!_input.isClosed) await _input.close();
  }
}

final class ManualModem implements PacketModem {
  ManualModem({
    this.capabilities = ModemCapabilities.plainModem,
    bool syncEvents = false,
    this.dropSynchronously = false,
    Clock? clock,
  })  : _clock = clock ?? SystemClock(),
        _events = StreamController<ModemEvent>.broadcast(sync: syncEvents);

  @override
  final ModemCapabilities capabilities;

  final Clock _clock;
  final bool dropSynchronously;
  final StreamController<ModemEvent> _events;
  final List<(int, int, SendPriority, List<int>)> sent = <(int, int, SendPriority, List<int>)>[];
  String? _identity;
  bool _closed = false;
  int _key = 1;

  @override
  Duration get now => _clock.now;

  @override
  Stream<ModemEvent> get events => _events.stream;

  @override
  IdentityResult setIdentity(String callsign) {
    if (_identity == null) {
      _identity = callsign;
      return IdentityResult.accepted;
    }
    return _identity == callsign ? IdentityResult.accepted : IdentityResult.different;
  }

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
    if (_closed) throw StateError('closed');
    if (_identity == null) return const SendNoIdentity();
    sent.add((tag, protocol, priority, List<int>.of(datagram)));
    if (dropSynchronously) {
      _events.add(DroppedEvent(tag: tag, reason: DropReason.expired));
    }
    return const SendAccepted();
  }

  @override
  int cancelTag(int tag) => 0;

  @override
  int cancelAddress(LinkAddress address) => 0;

  @override
  List<LinkStateEvent> snapshot() => const <LinkStateEvent>[];

  @override
  Future<void> close() async {
    _closed = true;
    await _events.close();
  }

  void emit(ModemEvent event) => _events.add(event);

  int addKey() => _key++;
}

LinkStateEvent _linkState({
  required bool located,
  double? outRate,
  double? backRate,
  int burstRoom = 0,
  Duration? replyUpper,
  LinkKnowledge knowledge = LinkKnowledge.ownEstimate,
  Callsign? address,
}) =>
    LinkStateEvent(
      address: LinkAddress.fromAscii((address ?? bob).toString()),
      located: located,
      format: located ? 0 : null,
      rateBitsPerSecond: outRate,
      recommendedRateBitsPerSecond: backRate,
      datagramRoom: 256,
      knowledge: knowledge,
      age: Duration.zero,
      gone: false,
      burstRoom: burstRoom,
      replyWaitUpper: replyUpper,
    );

ReceivedEvent _received(Ax25Frame frame, {Callsign? from}) => ReceivedEvent(
      datagram: frame.toBytes(),
      from: LinkAddress.fromKey(LinkAddress.fromAscii((from ?? bob).toString()).key),
      protocol: 0,
      addressing: Addressing.toThisStation,
    );

TransmittedEvent _transmitted(int tag, {Callsign? to}) => TransmittedEvent(
      tag: tag,
      address: LinkAddress.fromAscii((to ?? bob).toString()),
      burst: 1,
      format: 0,
      rateBitsPerSecond: 1200,
      airtime: const Duration(milliseconds: 100),
      time: const Duration(milliseconds: 100),
      replyWaitTypical: Duration.zero,
      replyWaitUpper: Duration.zero,
    );

Ax25Frame _decode(List<int> bytes) {
  try {
    return decodeFrame(bytes);
  } catch (_) {
    return decodeFrame(bytes, extended: true);
  }
}

void _completeConnect(ManualModem modem, Ax25Link link, Callsign remote) {
  final tag = modem.sent.last.$1;
  modem.emit(
    TransmittedEvent(
      tag: tag,
      address: LinkAddress.fromAscii(remote.toString()),
      burst: 1,
      format: 0,
      rateBitsPerSecond: 1200,
      airtime: const Duration(milliseconds: 100),
      time: const Duration(milliseconds: 100),
      replyWaitTypical: Duration.zero,
      replyWaitUpper: Duration.zero,
    ),
  );
}

void main() {
  test('ChannelBusy suspends timers only when the modem capability reports it', () async {
    for (final capability in [true, false]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities: ModemCapabilities(adaptive: true, exactTransmitted: true, channelBusy: capability),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      final link = host.addLink(
        bob,
        options: const Ax25LinkOptions(
          t1: Duration(seconds: 6),
          acceptIncoming: false,
        ),
      );
      link.connect(extended: false);
      final sabmTag = modem.sent.single.$1;
      modem.emit(
        TransmittedEvent(
          tag: sabmTag,
          address: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 1200,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
          replyWaitTypical: Duration.zero,
          replyWaitUpper: Duration.zero,
        ),
      );
      await settle();
      expect(link.state, 'AwaitingConnection');
      expect(link.isRunning('T1'), isTrue);

      clock.advance(const Duration(seconds: 2));
      await settle();
      modem.emit(const ChannelBusyEvent(busy: true));
      await settle();
      clock.advance(const Duration(seconds: 10));
      await settle();
      if (capability) {
        expect(modem.sent.length, 1, reason: 'T1 must be suspended while channel busy');
      } else {
        expect(modem.sent.length, 2, reason: 'ChannelBusy must be ignored without the capability');
      }
      modem.emit(const ChannelBusyEvent(busy: false));
      await settle();
      clock.advance(const Duration(seconds: 4, milliseconds: 100));
      await settle();
      if (capability) {
        expect(modem.sent.length, 2, reason: 'T1 resumes after quiet and retries SABM');
      }
      expect(link.state, 'AwaitingConnection');
      await host.close();
      await modem.close();
    }
  });

  test('OfdmFmLinkTuning uses first contact and retunes on connect from newest link state', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: Ax25LinkOptions(
        t1: const Duration(seconds: 6),
        k: 2,
        acceptIncoming: false,
        tuningPolicy: OfdmFmLinkTuning(),
      ),
    );
    link.connect(extended: false);
    await settle();
    modem.emit(_linkState(located: false));
    await settle();
    expect(link.context.k, 1);
    expect(link.context.t1vMs, 30000);

    final located = _linkState(
      located: true,
      outRate: 12500,
      backRate: 12500,
      burstRoom: 3574,
      replyUpper: const Duration(milliseconds: 2203),
    );
    modem.emit(located);
    await settle();
    final expected = LinkTuner.computeLinkState(located);
    expect(link.context.k, math.min(expected.k, 7), reason: 'LinkTuner K clamped to mod-8 modulus - 1');
    expect(link.context.t1vMs, expected.t1v.inMicroseconds / 1000.0);

    final newest = _linkState(
      located: true,
      outRate: 9600,
      backRate: 9600,
      burstRoom: 550,
      replyUpper: const Duration(milliseconds: 100),
    );
    modem.emit(newest);
    await settle();
    // Simulate table state mutated after the link state arrived; the connect
    // retune must put the newest link state's tuning back.
    link.context.k = 1;
    link.context.t1vMs = 1234;
    modem.emit(
      _received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)),
    );
    await settle();
    expect(link.state, 'Connected');
    final expectedNewest = LinkTuner.computeLinkState(newest);
    expect(link.context.k, math.min(expectedNewest.k, 7));
    expect(link.context.t1vMs, expectedNewest.t1v.inMicroseconds / 1000.0);
    await host.close();
    await modem.close();
  });

  test('OfdmFmLinkTuning ignores a zero reply wait on Transmitted', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: Ax25LinkOptions(
        t1: const Duration(seconds: 6),
        k: 2,
        acceptIncoming: false,
        tuningPolicy: OfdmFmLinkTuning(),
      ),
    );
    link.connect(extended: false);
    await settle();
    modem.emit(
      _linkState(
        located: true,
        outRate: 70400,
        backRate: 70400,
        burstRoom: 4096,
        replyUpper: const Duration(milliseconds: 2203),
      ),
    );
    await settle();
    expect(link.context.t1vMs, 8453);
    final tag = modem.sent.single.$1;
    modem.emit(
      TransmittedEvent(
        tag: tag,
        address: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 70400,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
        replyWaitTypical: Duration.zero,
        replyWaitUpper: Duration.zero,
      ),
    );
    await settle();
    expect(link.context.t1vMs, 8453, reason: 'zero reply wait leaves T1V unchanged');
    expect(link.context.srtMs, 4226.5);
    expect(link.timeRemaining('T1'), const Duration(milliseconds: 8453));
  });

  test('policy burst advice applies only when Transmitted is exact', () async {
    for (final exact in <bool>[false, true]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities: ModemCapabilities(adaptive: true, exactTransmitted: exact),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      addTearDown(host.close);
      addTearDown(modem.close);
      final link = host.addLink(
        bob,
        options: Ax25LinkOptions(acceptIncoming: false, tuningPolicy: OfdmFmLinkTuning()),
      );
      link.connect(extended: false);
      await settle();
      modem.emit(
        _linkState(
          located: true,
          outRate: 70400,
          backRate: 70400,
          burstRoom: 4096,
          replyUpper: const Duration(milliseconds: 2203),
        ),
      );
      await settle();
      expect(link.context.t1vMs, 8453);
      final tag = modem.sent.single.$1;
      modem.emit(
        TransmittedEvent(
          tag: tag,
          address: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 70400,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
          replyWaitTypical: Duration.zero,
          replyWaitUpper: const Duration(seconds: 5),
        ),
      );
      await settle();
      if (exact) {
        expect(link.context.t1vMs, 11250, reason: 'exact Transmitted applies per-burst T1');
        expect(link.timeRemaining('T1'), const Duration(milliseconds: 11250));
      } else {
        expect(link.context.t1vMs, 8453, reason: 'approximate Transmitted leaves T1V unchanged');
        expect(link.timeRemaining('T1'), const Duration(milliseconds: 8453));
      }
    }
  });

  test('peer link burst advice applies only when Transmitted is exact', () async {
    for (final exact in <bool>[false, true]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities: ModemCapabilities(adaptive: true, exactTransmitted: exact),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      addTearDown(host.close);
      addTearDown(modem.close);
      final alice2 = Callsign('ALICE', 2);
      final first = host.addLink(
        bob,
        local: alice,
        options: Ax25LinkOptions(acceptIncoming: false, tuningPolicy: OfdmFmLinkTuning()),
      );
      final peer = host.addLink(
        bob,
        local: alice2,
        options: Ax25LinkOptions(acceptIncoming: false, tuningPolicy: OfdmFmLinkTuning()),
      );
      modem.emit(
        _linkState(
          located: true,
          outRate: 70400,
          backRate: 70400,
          burstRoom: 4096,
          replyUpper: const Duration(milliseconds: 2203),
          address: bob,
        ),
      );
      await settle();
      expect(first.context.t1vMs, 8453);
      expect(peer.context.t1vMs, 8453);
      first.connect(extended: false);
      await settle();
      final tag = modem.sent.single.$1;
      modem.emit(
        TransmittedEvent(
          tag: tag,
          address: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 70400,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
          replyWaitTypical: Duration.zero,
          replyWaitUpper: const Duration(seconds: 5),
        ),
      );
      await settle();
      expect(peer.context.t1vMs, exact ? 11250 : 8453);
    }
  });

  test('a configured link state stops policy tuning for later link states', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: Ax25LinkOptions(
        t1: const Duration(seconds: 9),
        k: 5,
        acceptIncoming: false,
        tuningPolicy: OfdmFmLinkTuning(),
      ),
    );
    expect(link.context.k, 1);
    expect(link.context.t1vMs, 30000);
    modem.emit(
      _linkState(
        located: true,
        outRate: 1200,
        backRate: 1200,
        burstRoom: 1100,
        replyUpper: const Duration(milliseconds: 100),
        knowledge: LinkKnowledge.configured,
      ),
    );
    await settle();
    expect(link.context.k, 5);
    expect(link.context.t1vMs, 9000);
    expect(link.context.srtMs, 4500);
    modem.emit(
      _linkState(
        located: true,
        outRate: 12500,
        backRate: 12500,
        burstRoom: 3574,
        replyUpper: const Duration(milliseconds: 2203),
      ),
    );
    await settle();
    expect(link.context.k, 5, reason: 'later non-configured link state is ignored');
    expect(link.context.t1vMs, 9000);
    expect(link.context.srtMs, 4500);
  });

  test('two links sharing one policy value have independent tuning state', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final carol = Callsign('CAROL');
    final sharedPolicy = OfdmFmLinkTuning();
    final sharedOptions = Ax25LinkOptions(
      t1: const Duration(seconds: 6),
      k: 2,
      acceptIncoming: false,
      tuningPolicy: sharedPolicy,
    );
    final bobLink = host.addLink(bob, options: sharedOptions);
    final carolLink = host.addLink(carol, options: sharedOptions);
    modem.emit(
      _linkState(
        located: true,
        outRate: 70400,
        backRate: 70400,
        burstRoom: 4096,
        replyUpper: const Duration(milliseconds: 2203),
        address: bob,
      ),
    );
    await settle();
    expect(bobLink.context.k, 7);
    expect(bobLink.context.t1vMs, 8453);
    expect(carolLink.context.k, 1);
    expect(carolLink.context.t1vMs, 30000);
    modem.emit(
      _linkState(
        located: true,
        outRate: 9600,
        backRate: 9600,
        burstRoom: 550,
        replyUpper: const Duration(milliseconds: 100),
        address: carol,
      ),
    );
    await settle();
    expect(bobLink.context.k, 7);
    expect(bobLink.context.t1vMs, 8453);
    expect(carolLink.context.k, 2);
    expect(carolLink.context.t1vMs, 6350);
    bobLink.connect(extended: false);
    await settle();
    final tag = modem.sent.single.$1;
    modem.emit(
      TransmittedEvent(
        tag: tag,
        address: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 70400,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
        replyWaitTypical: Duration.zero,
        replyWaitUpper: const Duration(seconds: 5),
      ),
    );
    await settle();
    expect(bobLink.context.t1vMs, 11250);
    expect(carolLink.context.t1vMs, 6350, reason: 'bob per-burst state is not shared with carol');
    modem.emit(
      _linkState(
        located: true,
        outRate: 70400,
        backRate: 70400,
        burstRoom: 4096,
        replyUpper: const Duration(milliseconds: 2203),
        address: carol,
      ),
    );
    await settle();
    expect(carolLink.context.t1vMs, 8453, reason: 'carol has no per-burst floor from bob');
    expect(bobLink.context.t1vMs, 11250);
  });

  test('a plain configured modem keeps its configured T1 and K', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.plainModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(
        t1: Duration(seconds: 10),
        k: 6,
        acceptIncoming: false,
      ),
    );
    link.connect(extended: false);
    await settle();
    modem.emit(
      _linkState(
        located: true,
        outRate: 1200,
        backRate: 1200,
        knowledge: LinkKnowledge.configured,
      ),
    );
    await settle();
    expect(link.context.k, 6);
    expect(link.context.t1vMs, 10000);
    // Transmitted arms T1 with the configured value, not LinkTuner's 30 s.
    final tag = modem.sent.single.$1;
    modem.emit(
      TransmittedEvent(
        tag: tag,
        address: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
        replyWaitTypical: Duration.zero,
        replyWaitUpper: Duration.zero,
      ),
    );
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 10));
    modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
    await settle();
    expect(link.state, 'Connected');
    expect(link.context.k, 6);
    expect(link.context.t1vMs, 10000);
    await host.close();
    await modem.close();
  });

  test('OfdmFmLinkTuning uses the burst reply wait and a link-state update cannot shorten it', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: Ax25LinkOptions(acceptIncoming: false, tuningPolicy: OfdmFmLinkTuning()),
    );
    link.connect(extended: false);
    await settle();
    final state = _linkState(
      located: true,
      outRate: 70400,
      backRate: 70400,
      burstRoom: 4096,
      replyUpper: const Duration(milliseconds: 2203),
    );
    modem.emit(state);
    await settle();
    final tag = modem.sent.single.$1;
    modem.emit(
      TransmittedEvent(
        tag: tag,
        address: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 70400,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
        replyWaitTypical: Duration.zero,
        replyWaitUpper: const Duration(seconds: 5),
      ),
    );
    await settle();
    final perBurst = LinkTuner.timer(5.0, 70400);
    expect(link.context.t1vMs, perBurst.inMicroseconds / 1000.0);
    expect(link.timeRemaining('T1').inMilliseconds, perBurst.inMilliseconds);

    final shorter = _linkState(
      located: true,
      outRate: 70400,
      backRate: 70400,
      burstRoom: 4096,
      replyUpper: const Duration(milliseconds: 100),
    );
    modem.emit(shorter);
    await settle();
    final linkStateTimer = LinkTuner.computeLinkState(shorter).t1v;
    expect(linkStateTimer, lessThan(perBurst));
    expect(link.context.t1vMs, perBurst.inMicroseconds / 1000.0, reason: 'per-burst timer is not shortened');
    await host.close();
    await modem.close();
  });

  test('acknowledgement is deferred to BurstFinished and T2 is the backstop', () async {
    for (final withBracket in [true, false]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities: ModemCapabilities(
          adaptive: true,
          receivingBracket: withBracket,
          exactTransmitted: true,
          cancel: true,
          channelBusy: true,
        ),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      final link = host.addLink(
        bob,
        options: const Ax25LinkOptions(
          t2: Duration(seconds: 3),
          acceptIncoming: false,
          k: 4,
          t1: Duration(seconds: 30),
        ),
      );
      link.connect(extended: false);
      await settle();
      final sabmTag = modem.sent.single.$1;
      modem.emit(
        TransmittedEvent(
          tag: sabmTag,
          address: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 1200,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
          replyWaitTypical: Duration.zero,
          replyWaitUpper: const Duration(seconds: 1),
        ),
      );
      await settle();
      modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
      await settle();
      expect(link.state, 'Connected');
      final before = modem.sent.length;
      final iFrame = Ax25Frame.i(
        destination: alice,
        source: bob,
        nr: 0,
        ns: 0,
        info: 'x'.codeUnits,
        pollFinal: false,
      );
      if (withBracket) {
        modem.emit(
          ReceivingEvent(
            from: LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key),
            expectedEnd: clock.now + const Duration(milliseconds: 100),
          ),
        );
      }
      modem.emit(_received(iFrame));
      await settle();
      expect(modem.sent.length, before, reason: 'no RR before BurstFinished or T2');
      expect(link.isRunning('T2'), isTrue);
      clock.advance(const Duration(seconds: 1));
      await settle();
      expect(modem.sent.length, before);
      if (withBracket) {
        modem.emit(
          BurstFinishedEvent(
            from: LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key),
            decoded: true,
          ),
        );
        await settle();
        expect(modem.sent.length, before + 1);
        expect(link.isRunning('T2'), isFalse);
      } else {
        clock.advance(const Duration(seconds: 2));
        await settle();
        expect(modem.sent.length, before + 1);
      }
      final rr = decodeFrame(modem.sent.last.$4);
      expect(rr.type, Ax25FrameType.rr);
      expect(rr.isCommand, isFalse);
      expect(rr.nr, 1);
      await host.close();
      await modem.close();
    }
  });

  test('a KissModem fixed LinkState keeps configured T1 and K', () async {
    final clock = FakeClock();
    final byteLink = _TestByteLink();
    final modem = KissModem(
      link: byteLink,
      configuration: const KissConfiguration(rateBitsPerSecond: 1200, datagramRoom: 2048),
      clock: clock,
    );
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(
        t1: Duration(seconds: 10),
        k: 6,
        acceptIncoming: false,
      ),
    );
    link.connect(extended: false);
    await settle();
    expect(byteLink.writes, isNotEmpty);
    expect(link.context.k, 6);
    expect(link.context.t1vMs, 10000);
    expect(link.isRunning('T1'), isTrue);
    expect(link.timeRemaining('T1'), const Duration(seconds: 10));
    await host.close();
    await modem.close();
  });
  test('OfdmFmLinkTuning starts at first-contact K=1 and T1=30 s with an empty snapshot and no LinkState', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: Ax25LinkOptions(
        t1: const Duration(seconds: 6),
        k: 2,
        acceptIncoming: false,
        tuningPolicy: OfdmFmLinkTuning(),
      ),
    );
    expect(modem.snapshot(), isEmpty);
    expect(link.context.k, 1);
    expect(link.context.t1vMs, 30000);
    expect(link.context.srtMs, 15000);
  });

  test('OfdmFmLinkTuning responder retunes after connect dispatch: first contact 30 s, located 8.453 s', () async {
    for (final located in <LinkStateEvent?>[
      null,
      _linkState(
        located: true,
        outRate: 9600,
        backRate: 9600,
        burstRoom: 4096,
        replyUpper: const Duration(milliseconds: 2203),
        address: alice,
      ),
    ]) {
      final clock = FakeClock();
      final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
      final host = Ax25Host(modem, identity: bob, clock: clock);
      addTearDown(host.close);
      addTearDown(modem.close);
      final link = host.addLink(
        alice,
        options: Ax25LinkOptions(
          t1: const Duration(seconds: 6),
          k: 2,
          tuningPolicy: OfdmFmLinkTuning(),
        ),
      );
      if (located != null) {
        modem.emit(located);
        await settle();
        expect(link.context.k, 7);
        expect(link.context.t1vMs, 8453);
      }
      modem.emit(
        _received(
          Ax25Frame.sabm(destination: bob, source: alice, pollFinal: true),
          from: alice,
        ),
      );
      await settle();
      expect(link.state, 'Connected');
      if (located == null) {
        expect(link.context.k, 1);
        expect(link.context.t1vMs, 30000);
        expect(link.context.srtMs, 15000);
      } else {
        expect(link.context.k, 7);
        expect(link.context.t1vMs, 8453, reason: 'the table SRT/T1V reset must not overwrite the retune');
        expect(link.context.srtMs, 4226.5);
      }
    }
  });

  test('frames are sent freely and an expedited response goes ordinary while same-station ordinary is ahead', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(k: 4, t2: Duration.zero, acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    _completeConnect(modem, link, bob);
    await settle();
    modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
    await settle();
    expect(link.state, 'Connected');

    for (var i = 0; i < 3; i++) {
      link.sendData('x$i'.codeUnits);
    }
    await settle();
    final dataTags = <int>[];
    for (final record in modem.sent.skip(1)) {
      final frame = _decode(record.$4);
      if (frame.type == Ax25FrameType.i) {
        expect(record.$3, SendPriority.ordinary);
        dataTags.add(record.$1);
      }
    }
    expect(dataTags, hasLength(3), reason: 'no one-un-Transmitted-frame pacing');

    link.flowOff();
    await settle();
    final rnrRecord = modem.sent.last;
    final rnr = _decode(rnrRecord.$4);
    expect(rnr.type, Ax25FrameType.rnr);
    expect(rnr.isCommand, isFalse);
    expect(rnrRecord.$3, SendPriority.ordinary, reason: 'ordinary I frames are still ahead to BOB');

    for (final tag in dataTags) {
      modem.emit(DroppedEvent(tag: tag, reason: DropReason.expired));
    }
    modem.emit(TransmittedEvent(
      tag: rnrRecord.$1,
      address: LinkAddress.fromAscii(bob.toString()),
      burst: 1,
      format: 0,
      rateBitsPerSecond: 1200,
      airtime: const Duration(milliseconds: 100),
      time: const Duration(milliseconds: 100),
      replyWaitTypical: Duration.zero,
      replyWaitUpper: Duration.zero,
    ));
    await settle();
    link.flowOn();
    await settle();
    final rrRecord = modem.sent.last;
    final rr = _decode(rrRecord.$4);
    expect(rr.type, Ax25FrameType.rr);
    expect(rr.isCommand, isTrue);
    expect(rrRecord.$3, SendPriority.expedited);
  });

  test('bracket bound drops a never-closed BurstFinished 15 s after its stated end, retrying at end+15s+T1', () async {
    final clock = FakeClock();
    final modem = ManualModem(
      capabilities: const ModemCapabilities(
        adaptive: true,
        exactTransmitted: true,
        receivingBracket: true,
        channelBusy: true,
      ),
    );
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 5), acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final sabmTag = modem.sent.single.$1;
    modem.emit(_transmitted(sabmTag));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 5));

    modem.emit(
      ReceivingEvent(
        from: LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key),
        expectedEnd: clock.now + const Duration(milliseconds: 100),
      ),
    );
    await settle();
    clock.advance(const Duration(seconds: 15));
    await settle();
    expect(modem.sent.length, 1, reason: 'T1 is held until the 15 s bound');
    clock.advance(const Duration(milliseconds: 100));
    await settle();
    // The close is never delivered. At 15.1 s the bound releases the hold;
    // the remaining T1 (5 s) expires at 20.1 s = end + 15 s + T1.
    clock.advance(const Duration(seconds: 4, milliseconds: 900));
    await settle();
    expect(modem.sent.length, 1, reason: 'T1 resumes with its remaining 5 s and is not due before 20.1 s');
    clock.advance(const Duration(milliseconds: 200));
    await settle();
    expect(modem.sent.length, 2, reason: 'retry at stated end + 15 s + T1V = 20.1 s');
  });

  test('busy hold ceiling releases timers when channel busy never clears and N2 is reached', () async {
    final clock = FakeClock();
    final modem =
        ManualModem(capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true, channelBusy: true));
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 2, acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final firstTag = modem.sent.single.$1;
    modem.emit(_transmitted(firstTag));
    await settle();
    modem.emit(const ChannelBusyEvent(busy: true));
    await settle();

    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(modem.sent.length, 1, reason: 'held for 4*T1V');
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(modem.sent.length, 2, reason: 'ceiling released T1 which expired after its remaining second');
    expect(link.context.t1vMs, 1500, reason: 'the table backoff lengthened T1 after the retry');
    final secondTag = modem.sent.last.$1;
    modem.emit(_transmitted(secondTag));
    await settle();
    clock.advance(const Duration(milliseconds: 1500));
    await settle();
    expect(link.state, 'Disconnected', reason: 'N2 reached while busy stays true');
    expect(modem.sent.length, 2);
  });

  test('busy stuck forever with an unreported SABM reaches N2 after the ceiling', () async {
    final clock = FakeClock();
    final modem =
        ManualModem(capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true, channelBusy: true));
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 2, acceptIncoming: false),
    );
    modem.emit(const ChannelBusyEvent(busy: true));
    await settle();
    link.connect(extended: false);
    await settle();
    expect(modem.sent.length, 1, reason: 'the only SABM is never reported transmitted');

    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 1), reason: 'ceiling armed T1 unheld');
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(link.context.rc, 2);
    expect(modem.sent.length, 1, reason: 'the retry SABM is the still-outstanding duplicate');
    expect(link.timeRemaining('T1'), const Duration(milliseconds: 1500), reason: 'overridden T1 runs unheld');
    clock.advance(const Duration(milliseconds: 1500));
    await settle();
    expect(link.state, 'Disconnected', reason: 'N2 reached while channel busy stayed true');
  });

  test('busy stuck forever with only the retry unreported reaches N2 after the ceiling', () async {
    final clock = FakeClock();
    final modem =
        ManualModem(capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true, channelBusy: true));
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 2, acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final firstTag = modem.sent.single.$1;
    modem.emit(const ChannelBusyEvent(busy: true));
    await settle();
    modem.emit(_transmitted(firstTag));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 1));

    clock.advance(const Duration(seconds: 4));
    await settle();
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(modem.sent.length, 2);
    expect(link.context.rc, 2);
    expect(link.timeRemaining('T1'), const Duration(milliseconds: 1500), reason: 'overridden retry T1 runs unheld');
    clock.advance(const Duration(milliseconds: 1500));
    await settle();
    expect(link.state, 'Disconnected', reason: 'N2 reached while the retry was never reported');
  });

  test('unmatched and stale BurstFinished do not flush T2', () async {
    for (final stale in <bool>[false, true]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities:
            const ModemCapabilities(adaptive: true, exactTransmitted: true, receivingBracket: true, channelBusy: true),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      addTearDown(host.close);
      addTearDown(modem.close);
      final link = host.addLink(
        bob,
        options: const Ax25LinkOptions(
          t1: Duration(seconds: 20),
          t2: Duration(seconds: 2),
          acceptIncoming: false,
        ),
      );
      link.connect(extended: false);
      await settle();
      final sabmTag = modem.sent.single.$1;
      modem.emit(_transmitted(sabmTag));
      await settle();
      modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
      await settle();
      expect(link.state, 'Connected');
      final bobAddress = LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key);
      if (stale) {
        modem.emit(ReceivingEvent(from: bobAddress, expectedEnd: clock.now + const Duration(milliseconds: 100)));
        await settle();
        clock.advance(const Duration(seconds: 15, milliseconds: 200));
        await settle();
      }
      final before = modem.sent.length;
      modem.emit(
        _received(
          Ax25Frame.i(destination: alice, source: bob, nr: 0, ns: 0, info: 'z'.codeUnits),
        ),
      );
      await settle();
      expect(link.isRunning('T2'), isTrue);
      final closeFrom = stale ? bobAddress : LinkAddress.fromKey(LinkAddress.fromAscii('CAROL').key);
      modem.emit(BurstFinishedEvent(from: closeFrom, decoded: true));
      await settle();
      expect(link.isRunning('T2'), isTrue, reason: 'stale=$stale close must not flush T2');
      expect(modem.sent.length, before, reason: 'stale=$stale close must not post LM_SEIZE_confirm');
      clock.advance(const Duration(seconds: 2));
      await settle();
      expect(modem.sent.length, before + 1, reason: 'T2 backstop sends the acknowledgement');
    }
  });

  test('Transmitted after the ceiling armed T1 restarts T1 from TX-complete plus T1V', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true));
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 10, acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final tag = modem.sent.single.$1;
    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 1));
    clock.advance(const Duration(milliseconds: 200));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(milliseconds: 800));

    modem.emit(_transmitted(tag));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 1), reason: 'restarted from TX-complete');
    expect(link.context.rc, 1);
    clock.advance(const Duration(milliseconds: 900));
    await settle();
    expect(link.context.rc, 1, reason: 'the old ceiling deadline at 5.0 s did not expire T1');
    expect(modem.sent.length, 1);
    clock.advance(const Duration(milliseconds: 200));
    await settle();
    expect(link.context.rc, 2);
    expect(modem.sent.length, 2);
  });

  test('a bracket from a third station holds T1, T3 and TM201 on another link', () async {
    final clock = FakeClock();
    final modem = ManualModem(
      capabilities:
          const ModemCapabilities(adaptive: true, exactTransmitted: true, receivingBracket: true, channelBusy: true),
    );
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(
        t1: Duration(seconds: 2),
        t3: Duration(seconds: 5),
        acceptIncoming: false,
      ),
    );
    link.connect(extended: false);
    await settle();
    final sabmTag = modem.sent.single.$1;
    modem.emit(_transmitted(sabmTag));
    await settle();
    modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
    await settle();
    expect(link.state, 'Connected');
    expect(link.isRunning('T3'), isTrue);
    expect(link.timeRemaining('T3'), const Duration(seconds: 5));

    link.sendData('x'.codeUnits);
    await settle();
    final iTag = modem.sent.last.$1;
    modem.emit(_transmitted(iTag));
    await settle();
    expect(link.isRunning('T1'), isTrue);
    link.arm('T3', const Duration(seconds: 5), () {});
    expect(link.timeRemaining('T3'), const Duration(seconds: 5));

    var tm201Fired = false;
    link.arm('TM201', const Duration(seconds: 1), () => tm201Fired = true);

    final carol = LinkAddress.fromKey(LinkAddress.fromAscii('CAROL').key);
    modem.emit(ReceivingEvent(from: carol, expectedEnd: clock.now + const Duration(milliseconds: 500)));
    await settle();
    clock.advance(const Duration(seconds: 2));
    await settle();
    expect(link.timeRemaining('T3'), const Duration(seconds: 5), reason: 'T3 is held by a third-station bracket');
    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(link.state, 'Connected');
    expect(link.timeRemaining('T3'), const Duration(seconds: 5), reason: 'T3 is still held after 6 s');
    expect(tm201Fired, isFalse);

    modem.emit(BurstFinishedEvent(from: carol, decoded: true));
    await settle();
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(tm201Fired, isTrue, reason: 'TM201 resumes after the bracket closes');
    expect(link.state, 'Connected');
    expect(link.timeRemaining('T3'), const Duration(seconds: 4), reason: 'T3 resumes after the bracket closes');
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(link.state, 'TimerRecovery', reason: 'T1 resumes and expires after the bracket closes');
  });

  test('T2 is never paused by a channel busy hold or a receiving bracket', () async {
    for (final busy in <bool>[true, false]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities:
            const ModemCapabilities(adaptive: true, exactTransmitted: true, channelBusy: true, receivingBracket: true),
      );
      final host = Ax25Host(modem, identity: alice, clock: clock);
      addTearDown(host.close);
      addTearDown(modem.close);
      final link = host.addLink(
        bob,
        options: const Ax25LinkOptions(
          t2: Duration(seconds: 1),
          t1: Duration(seconds: 10),
          acceptIncoming: false,
        ),
      );
      link.connect(extended: false);
      await settle();
      final sabmTag = modem.sent.single.$1;
      modem.emit(_transmitted(sabmTag));
      await settle();
      modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
      await settle();
      expect(link.state, 'Connected');

      if (busy) {
        modem.emit(const ChannelBusyEvent(busy: true));
      } else {
        modem.emit(
          ReceivingEvent(
            from: LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key),
            expectedEnd: clock.now + const Duration(seconds: 10),
          ),
        );
      }
      await settle();
      final before = modem.sent.length;
      modem.emit(
        _received(
          Ax25Frame.i(
            destination: alice,
            source: bob,
            nr: 0,
            ns: 0,
            info: 'z'.codeUnits,
            pollFinal: false,
          ),
        ),
      );
      await settle();
      expect(link.isRunning('T2'), isTrue);
      clock.advance(const Duration(seconds: 1));
      await settle();
      expect(modem.sent.length, before + 1, reason: 'T2 fires while busy=${busy ? 'channel' : 'bracket'}');
      final rr = _decode(modem.sent.last.$4);
      expect(rr.type, Ax25FrameType.rr);
      expect(rr.nr, 1);
    }
  });

  test('a synchronous DroppedEvent during send still arms T1 because the tag is registered first', () async {
    final clock = FakeClock();
    final modem = ManualModem(
      capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true),
      syncEvents: true,
      dropSynchronously: true,
    );
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 4), acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    expect(modem.sent.length, 1);
    expect(link.isRunning('T1'), isTrue);
    expect(link.timeRemaining('T1'), const Duration(seconds: 4));
    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(modem.sent.length, 2, reason: 'T1 expires and retries after the synchronous drop');
  });

  test('initiator SABM and I frames carry the digipeater path given at connect', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.plainModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 10), acceptIncoming: false),
    );
    final digis = <Callsign>[Callsign('DIGI1', 1), Callsign('DIGI2', 2)];
    link.connect(extended: false, digipeaters: digis);
    await settle();
    final sabm = _decode(modem.sent.single.$4);
    expect(sabm.type, Ax25FrameType.sabm);
    expect(sabm.digipeaters.map((d) => d.callsign).toList(), digis);
    _completeConnect(modem, link, bob);
    await settle();
    modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
    await settle();
    expect(link.state, 'Connected');
    link.sendData('hello'.codeUnits);
    await settle();
    final iframe = _decode(modem.sent.last.$4);
    expect(iframe.type, Ax25FrameType.i);
    expect(iframe.digipeaters.map((d) => d.callsign).toList(), digis);
  });
  test('responder sets its link digipeater path to the reverse inbound path for later I and T1-started frames',
      () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.plainModem);
    final host = Ax25Host(modem, identity: bob, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      alice,
      options: const Ax25LinkOptions(
        t1: Duration(seconds: 2),
        t3: Duration(seconds: 10),
      ),
    );
    final digis = <Callsign>[Callsign('DIGI1', 1), Callsign('DIGI2', 2)];
    final sabm = Ax25Frame.sabm(destination: bob, source: alice, digipeaters: digis, pollFinal: true);
    modem.emit(
      ReceivedEvent(
        datagram: sabm.toBytes(),
        from: LinkAddress.fromKey(LinkAddress.fromAscii(alice.toString()).key),
        protocol: 0,
        addressing: Addressing.toThisStation,
      ),
    );
    await settle();
    expect(link.state, 'Connected');
    final reversed = <Callsign>[Callsign('DIGI2', 2), Callsign('DIGI1', 1)];
    expect(link.context.digipeaters, reversed);
    final ua = _decode(modem.sent.last.$4);
    expect(ua.type, Ax25FrameType.ua);
    expect(ua.digipeaters.map((d) => d.callsign).toList(), reversed);

    link.sendData('down'.codeUnits);
    await settle();
    final iframeRecord = modem.sent.last;
    final iframe = _decode(iframeRecord.$4);
    expect(iframe.type, Ax25FrameType.i);
    expect(iframe.digipeaters.map((d) => d.callsign).toList(), reversed);
    modem.emit(_transmitted(iframeRecord.$1));
    await settle();

    clock.advance(const Duration(seconds: 2));
    await settle();
    final rr = _decode(modem.sent.last.$4);
    expect(rr.type, Ax25FrameType.rr);
    expect(rr.isCommand, isTrue);
    expect(rr.digipeaters.map((d) => d.callsign).toList(), reversed);
  });

  test('responder T3-started enquiry uses the reverse inbound path', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.plainModem);
    final host = Ax25Host(modem, identity: bob, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      alice,
      options: const Ax25LinkOptions(
        t1: Duration(seconds: 10),
        t3: Duration(seconds: 2),
      ),
    );
    final reversed = <Callsign>[Callsign('DIGI2', 2), Callsign('DIGI1', 1)];
    modem.emit(
      ReceivedEvent(
        datagram: Ax25Frame.sabm(
          destination: bob,
          source: alice,
          digipeaters: <Callsign>[Callsign('DIGI1', 1), Callsign('DIGI2', 2)],
          pollFinal: true,
        ).toBytes(),
        from: LinkAddress.fromKey(LinkAddress.fromAscii(alice.toString()).key),
        protocol: 0,
        addressing: Addressing.toThisStation,
      ),
    );
    await settle();
    expect(link.state, 'Connected');
    await settle();
    clock.advance(const Duration(seconds: 2));
    await settle();
    final rr = _decode(modem.sent.last.$4);
    expect(rr.type, Ax25FrameType.rr);
    expect(rr.isCommand, isTrue);
    expect(rr.digipeaters.map((d) => d.callsign).toList(), reversed);
  });

  test('a frame that never reports Transmitted is held under 4*T1V then T1 is armed', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: const ModemCapabilities(adaptive: true, exactTransmitted: true));
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 1), n2: 10, acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    expect(modem.sent.length, 1);
    expect(link.timeRemaining('T1'), Duration.zero, reason: 'pending Transmitted');

    clock.advance(const Duration(seconds: 4));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 1), reason: 'ceiling passed and T1 is armed');
    expect(link.context.rc, 1);
    clock.advance(const Duration(seconds: 1));
    await settle();
    expect(link.context.rc, 2, reason: 'T1 armed at 4*T1V expired one T1V later');
    expect(modem.sent.length, 1, reason: 'the retry SABM is a duplicate of the still-outstanding original');
  });

  test('bound-dropped bracket close consumes the stale entry and does not close a newer bracket', () async {
    final clock = FakeClock();
    final modem = ManualModem(
      capabilities:
          const ModemCapabilities(adaptive: true, exactTransmitted: true, receivingBracket: true, channelBusy: true),
    );
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 10), acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final sabmTag = modem.sent.single.$1;
    modem.emit(_transmitted(sabmTag));
    await settle();
    final bobAddress = LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key);

    // Bracket A opens and is dropped at its 15.1 s bound.
    modem.emit(ReceivingEvent(from: bobAddress, expectedEnd: clock.now + const Duration(milliseconds: 100)));
    await settle();
    clock.advance(const Duration(seconds: 15, milliseconds: 200));
    await settle();
    expect(modem.sent.length, 1);
    expect(link.timeRemaining('T1'), const Duration(seconds: 9, milliseconds: 900));

    // Bracket B opens from the same sender; its slot is 15.1 s after its end.
    modem.emit(ReceivingEvent(from: bobAddress, expectedEnd: clock.now + const Duration(milliseconds: 100)));
    await settle();
    clock.advance(const Duration(milliseconds: 100));
    await settle();
    // Late close for A removes the stale entry (sequence <= droppedThrough)
    // and must leave B open.
    modem.emit(BurstFinishedEvent(from: bobAddress, decoded: true));
    await settle();
    expect(link.timeRemaining('T1'), const Duration(seconds: 9, milliseconds: 900), reason: 'B still holds T1');

    // Past the due time T1 would have had if that late close had wrongly closed B.
    clock.advance(const Duration(seconds: 10, milliseconds: 200));
    await settle();
    expect(modem.sent.length, 1, reason: 'late close for A did not release B');
    expect(link.timeRemaining('T1'), const Duration(seconds: 9, milliseconds: 900), reason: 'B still holds T1');

    // B's own close now matches B and releases T1, which expires 9.9 s later.
    modem.emit(BurstFinishedEvent(from: bobAddress, decoded: true));
    await settle();
    clock.advance(const Duration(seconds: 10));
    await settle();
    expect(modem.sent.length, 2, reason: 'B close released T1 and it expired');
  });

  test('a duplicate outstanding frame is suppressed until the original completes', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 5), acceptIncoming: false),
    );
    link.connect(extended: false);
    await settle();
    final sabmTag = modem.sent.single.$1;
    modem.emit(_transmitted(sabmTag));
    await settle();
    modem.emit(_received(Ax25Frame.ua(destination: alice, source: bob, pollFinal: true)));
    await settle();
    expect(link.state, 'Connected');

    link.sendData('dup'.codeUnits);
    await settle();
    Iterable<(int, int, SendPriority, List<int>)> iFrames() =>
        modem.sent.where((record) => _decode(record.$4).type == Ax25FrameType.i);
    expect(iFrames(), hasLength(1));
    final originalTag = iFrames().single.$1;

    final rej = Ax25Frame.rej(destination: alice, source: bob, nr: 0, isCommand: false, pollFinal: false);
    modem.emit(_received(rej));
    await settle();
    expect(iFrames(), hasLength(1), reason: 'duplicate outstanding copy is not handed to the modem');

    modem.emit(_transmitted(originalTag));
    await settle();
    modem.emit(_received(rej));
    await settle();
    expect(iFrames(), hasLength(2), reason: 'after completion the frame is sent again');
  });

  test('an adaptive modem with no tuning policy keeps configured K and T1 across link state and burst advice',
      () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 10), k: 6, acceptIncoming: false),
    );
    expect(link.context.k, 6, reason: 'configured K applies before any policy is selected');
    expect(link.context.t1vMs, 10000);
    expect(link.context.srtMs, 5000);
    link.connect(extended: false);
    await settle();
    final tag = modem.sent.single.$1;
    modem.emit(
      _linkState(
        located: true,
        outRate: 12500,
        backRate: 12500,
        burstRoom: 3574,
        replyUpper: const Duration(milliseconds: 2203),
      ),
    );
    await settle();
    expect(link.context.k, 6, reason: 'no policy: link state does not tune K');
    expect(link.context.t1vMs, 10000, reason: 'no policy: link state does not tune T1');
    expect(link.context.srtMs, 5000);

    modem.emit(
      TransmittedEvent(
        tag: tag,
        address: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 12500,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
        replyWaitTypical: Duration.zero,
        replyWaitUpper: const Duration(seconds: 5),
      ),
    );
    await settle();
    expect(link.context.k, 6);
    expect(link.context.t1vMs, 10000, reason: 'no policy: Transmitted advice does not tune T1');
    expect(link.context.srtMs, 5000);
    expect(link.timeRemaining('T1'), const Duration(seconds: 10));
  });

  test('flowOff while Disconnected and stray listener frames are discarded and reported', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.plainModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);
    addTearDown(modem.close);
    final link = host.addLink(bob, options: const Ax25LinkOptions(acceptIncoming: false));
    final unhandled = <String>[];
    link.onUnhandledEvent = (event, state) => unhandled.add('${event.name.canonical}@$state');
    expect(link.flowOff, returnsNormally);
    await settle();
    expect(unhandled, contains('DL_FLOW_OFF_request@Disconnected'));

    link.connect(extended: false);
    await settle();
    expect(link.state, 'AwaitingConnection');
    modem.emit(_received(Ax25Frame.rr(destination: alice, source: bob, nr: 0, isCommand: false, pollFinal: false)));
    await settle();
    expect(unhandled, contains('RR_received@AwaitingConnection'));

    final carol = Callsign('CAROL');
    final connectedLink = host.addLink(carol);
    final connectedUnhandled = <String>[];
    connectedLink.onUnhandledEvent = (event, state) => connectedUnhandled.add('${event.name.canonical}@$state');
    connectedLink.postEvent(
      SdlEvent.frame(
        Ax25Event.sabmReceived,
        Ax25Frame.sabm(destination: alice, source: carol, pollFinal: true),
      ),
    );
    await settle();
    expect(connectedLink.state, 'Connected');
    modem.emit(
      ReceivedEvent(
        datagram: Ax25Frame.test(destination: alice, source: carol, isCommand: true).toBytes(),
        from: LinkAddress.fromKey(LinkAddress.fromAscii(carol.toString()).key),
        protocol: 0,
        addressing: Addressing.toThisStation,
      ),
    );
    await settle();
    expect(connectedUnhandled, contains('TEST_received@Connected'));
  });
}
