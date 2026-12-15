import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ax25/ax25.dart';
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

final class ManualModem implements Modem {
  ManualModem({this.capabilities = ModemCapabilities.plainModem});

  @override
  final ModemCapabilities capabilities;

  final StreamController<ModemEvent> _events = StreamController<ModemEvent>.broadcast();
  final List<(int, int, SendPriority, List<int>)> sent = <(int, int, SendPriority, List<int>)>[];
  String? _identity;
  bool _closed = false;
  int _key = 1;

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
  int? burstRoom,
  Duration? replyUpper,
  LinkKnowledge knowledge = LinkKnowledge.ownEstimate,
}) =>
    LinkStateEvent(
      address: LinkAddress.fromAscii(bob.toString()),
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

ReceivedEvent _received(Ax25Frame frame) => ReceivedEvent(
      datagram: frame.toBytes(),
      from: LinkAddress.fromKey(LinkAddress.fromAscii(bob.toString()).key),
      protocol: 0,
      addressing: Addressing.toThisStation,
    );

void main() {
  test('ChannelBusy suspends timers only when the modem capability reports it', () async {
    for (final capability in [true, false]) {
      final clock = FakeClock();
      final modem = ManualModem(
        capabilities: ModemCapabilities(channelBusy: capability),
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
          to: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 1200,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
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

  test('adaptive tuning uses LinkTuner first contact and retunes on connect from newest link state', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(t1: Duration(seconds: 6), k: 2, acceptIncoming: false),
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
        to: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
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

  test('Transmitted uses the burst reply wait and a link-state update cannot shorten it', () async {
    final clock = FakeClock();
    final modem = ManualModem(capabilities: ModemCapabilities.adaptiveModem);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    final link = host.addLink(
      bob,
      options: const Ax25LinkOptions(acceptIncoming: false),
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
        to: LinkAddress.fromAscii(bob.toString()),
        burst: 1,
        format: 0,
        rateBitsPerSecond: 70400,
        airtime: const Duration(milliseconds: 100),
        time: const Duration(milliseconds: 100),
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
          to: LinkAddress.fromAscii(bob.toString()),
          burst: 1,
          format: 0,
          rateBitsPerSecond: 1200,
          airtime: const Duration(milliseconds: 100),
          time: const Duration(milliseconds: 100),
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
}
