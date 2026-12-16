import 'dart:async';

import 'package:ax25/ax25.dart';
import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'link_support.dart';

final class SentRecord {
  SentRecord(this.priority, this.frame);

  final SendPriority priority;
  final Ax25Frame frame;
}

final class RecordingModem implements PacketModem {
  RecordingModem(this._fake);

  final FakeModem _fake;
  final List<SentRecord> sent = <SentRecord>[];

  @override
  ModemCapabilities get capabilities => _fake.capabilities;

  @override
  Duration get now => _fake.now;

  @override
  Stream<ModemEvent> get events => _fake.events;

  @override
  IdentityResult setIdentity(String callsign) => _fake.setIdentity(callsign);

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
    Ax25Frame frame;
    try {
      frame = decodeFrame(datagram);
    } catch (_) {
      frame = decodeFrame(datagram, extended: true);
    }
    sent.add(SentRecord(priority, frame));
    return _fake.send(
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
  int cancelTag(int tag) => _fake.cancelTag(tag);

  @override
  int cancelAddress(LinkAddress address) => _fake.cancelAddress(address);

  @override
  List<LinkStateEvent> snapshot() => _fake.snapshot();

  @override
  Future<void> close() => _fake.close();
}

Ax25Frame _inboundI(Ax25FrameType type,
    {required int nr, required bool isCommand, required bool pf, int ns = 0, List<int> info = const []}) {
  switch (type) {
    case Ax25FrameType.i:
      return Ax25Frame.i(
        destination: alice,
        source: bob,
        nr: nr,
        ns: ns,
        info: info,
        pid: Ax25Pid.noLayer3,
        pollFinal: pf,
      );
    case Ax25FrameType.rr:
      return Ax25Frame.rr(destination: alice, source: bob, nr: nr, isCommand: isCommand, pollFinal: pf);
    default:
      throw ArgumentError(type);
  }
}

void main() {
  test('expedited marking follows the literal frame type table, commands included', () async {
    final clock = FakeClock();
    final fake = FakeModem(
      clock: clock,
      airtime: const Duration(milliseconds: 10),
      capabilities: ModemCapabilities.plainModem,
    );
    final modem = RecordingModem(fake);
    final host = Ax25Host(modem, identity: alice, clock: clock);
    addTearDown(host.close);

    final a = host.addLink(bob, options: const Ax25LinkOptions(t2: Duration.zero));
    a.connect(extended: false);
    await settle();
    a.postEvent(
      SdlEvent.frame(
        Ax25Event.uaReceived,
        Ax25Frame.ua(destination: alice, source: bob, pollFinal: true),
      ),
    );
    expect(a.state, 'Connected');
    await pumpFor(clock, const Duration(milliseconds: 30), step: const Duration(milliseconds: 10));
    a.sendData('i'.codeUnits);
    await settle();

    final b = host.addLink(alice, local: bob, options: const Ax25LinkOptions(t2: Duration.zero));
    b.postEvent(
      SdlEvent.frame(
        Ax25Event.sabmReceived,
        Ax25Frame.sabm(destination: bob, source: alice, pollFinal: true),
      ),
    );
    expect(b.state, 'Connected');
    // UA response was sent.
    b.postEvent(
      SdlEvent.frame(
        Ax25Event.iReceived,
        _inboundI(Ax25FrameType.i, nr: 0, isCommand: true, pf: false, ns: 0, info: 'x'.codeUnits),
      ),
    );
    await settle(); // RR response from the delayed acknowledgement
    b.flowOff();
    await settle(); // RNR response
    b.flowOn();
    await settle(); // RR command

    final rej = host.addLink(alice, local: Callsign('RJ'), options: const Ax25LinkOptions(t2: Duration.zero));
    rej.postEvent(
      SdlEvent.frame(
        Ax25Event.sabmReceived,
        Ax25Frame.sabm(destination: Callsign('RJ'), source: alice, pollFinal: true),
      ),
    );
    rej.context.srejEnabled = false;
    rej.postEvent(
      SdlEvent.frame(
        Ax25Event.iReceived,
        _inboundI(Ax25FrameType.i, nr: 0, isCommand: true, pf: false, ns: 2, info: 'o'.codeUnits),
      ),
    );
    await settle(); // REJ response

    final srej = host.addLink(alice, local: Callsign('SJ'), options: const Ax25LinkOptions(t2: Duration.zero));
    srej.postEvent(
      SdlEvent.frame(
        Ax25Event.sabmReceived,
        Ax25Frame.sabm(destination: Callsign('SJ'), source: alice, pollFinal: true),
      ),
    );
    srej.context.srejEnabled = true;
    srej.context.rejectMode = RejectMode.selective;
    srej.postEvent(
      SdlEvent.frame(
        Ax25Event.iReceived,
        _inboundI(Ax25FrameType.i, nr: 0, isCommand: true, pf: false, ns: 1, info: 's'.codeUnits),
      ),
    );
    await settle(); // SREJ response

    final dmLink = host.addLink(
      alice,
      local: Callsign('DM'),
      options: const Ax25LinkOptions(acceptIncoming: false, t2: Duration.zero),
    );
    dmLink.postEvent(
      SdlEvent.frame(
        Ax25Event.sabmReceived,
        Ax25Frame.sabm(destination: Callsign('DM'), source: alice, pollFinal: true),
      ),
    );
    await settle(); // DM response

    const expeditedTypes = <Ax25FrameType>{
      Ax25FrameType.rr,
      Ax25FrameType.rnr,
      Ax25FrameType.rej,
      Ax25FrameType.srej,
      Ax25FrameType.ua,
      Ax25FrameType.dm,
    };
    for (final record in modem.sent) {
      final expected = expeditedTypes.contains(record.frame.type) ? SendPriority.expedited : SendPriority.ordinary;
      expect(record.priority, expected, reason: '${record.frame.type.mnemonic} ${record.frame}');
    }
    final responseTypes = <Ax25FrameType>{
      for (final r in modem.sent)
        if (r.priority == SendPriority.expedited) r.frame.type,
    };
    expect(
        responseTypes,
        containsAll(<Ax25FrameType>{
          Ax25FrameType.ua,
          Ax25FrameType.rr,
          Ax25FrameType.rnr,
          Ax25FrameType.rej,
          Ax25FrameType.srej,
          Ax25FrameType.dm,
        }));
    final ordinaryTypes = <Ax25FrameType>{
      for (final r in modem.sent)
        if (r.priority == SendPriority.ordinary) r.frame.type,
    };
    expect(
        ordinaryTypes,
        containsAll(<Ax25FrameType>{
          Ax25FrameType.sabm,
          Ax25FrameType.i,
        }));
    // The RR command from FLOW-ON is expedited by frame type, as C#
    // Ax25Header.IsExpedited ignores the command/response bit.
    final rrCommands = modem.sent.where((r) => r.frame.type == Ax25FrameType.rr && r.frame.isCommand).toList();
    expect(rrCommands, isNotEmpty);
    expect(rrCommands.every((r) => r.priority == SendPriority.expedited), isTrue);
  });

  test('frame predicates distinguish response-only from the C# expedited set', () {
    final iCmd = Ax25Frame.i(destination: alice, source: bob, nr: 0, ns: 0);
    final iResp = Ax25Frame.i(
      destination: bob,
      source: Callsign('X'),
      nr: 0,
      ns: 0,
    );
    expect(iCmd.isExpeditedResponse, isFalse);
    expect(iCmd.isExpedited, isFalse);
    expect(iResp.isCommand || iResp.isResponse, isTrue);
    expect(iResp.isExpedited, isFalse);
    final sabm = Ax25Frame.sabm(destination: alice, source: bob);
    expect(sabm.isExpedited, isFalse);
    final frmr = Ax25Frame.frmr(
      destination: alice,
      source: bob,
      info: const <int>[0, 0, 0],
    );
    expect(frmr.isExpedited, isFalse);
    for (final type in <Ax25FrameType>[
      Ax25FrameType.rr,
      Ax25FrameType.rnr,
      Ax25FrameType.rej,
      Ax25FrameType.srej,
    ]) {
      for (final command in <bool>[true, false]) {
        final frame = switch (type) {
          Ax25FrameType.rr => Ax25Frame.rr(destination: alice, source: bob, nr: 0, isCommand: command),
          Ax25FrameType.rnr => Ax25Frame.rnr(destination: alice, source: bob, nr: 0, isCommand: command),
          Ax25FrameType.rej => Ax25Frame.rej(destination: alice, source: bob, nr: 0, isCommand: command),
          _ => Ax25Frame.srej(destination: alice, source: bob, nr: 0, isCommand: command),
        };
        expect(frame.isExpedited, isTrue, reason: '${type.mnemonic} command=$command');
        expect(frame.isExpeditedResponse, command ? isFalse : isTrue);
      }
    }
    for (final frame in <Ax25Frame>[
      Ax25Frame.ua(destination: alice, source: bob, pollFinal: false),
      Ax25Frame.dm(destination: alice, source: bob, pollFinal: false),
    ]) {
      expect(frame.isExpedited, isTrue);
      expect(frame.isExpeditedResponse, isTrue);
    }
  });
}
