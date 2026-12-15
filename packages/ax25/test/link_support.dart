import 'dart:async';

import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

final Callsign alice = Callsign('ALICE');
final Callsign bob = Callsign('BOB');

Future<void> settle() => pumpEventQueue();

Future<void> pumpUntil(
  FakeClock clock,
  bool Function() done, {
  Duration step = const Duration(milliseconds: 20),
  Duration max = const Duration(seconds: 10),
}) async {
  var elapsed = Duration.zero;
  while (!done() && elapsed < max) {
    clock.advance(step);
    elapsed += step;
    await settle();
  }
  if (!done()) {
    fail('pumpUntil timed out after $max');
  }
}

Future<void> pumpFor(
  FakeClock clock,
  Duration duration, {
  Duration step = const Duration(milliseconds: 20),
}) async {
  var elapsed = Duration.zero;
  while (elapsed < duration) {
    final delta = duration - elapsed < step ? duration - elapsed : step;
    clock.advance(delta);
    elapsed += delta;
    await settle();
  }
}

String text(List<int> bytes) => String.fromCharCodes(bytes);

final class Journal {
  final List<DataLinkSignal> signals = <DataLinkSignal>[];
  final List<String> data = <String>[];
  final List<int?> pids = <int?>[];

  void attach(Ax25Link link) {
    link.onSignal = (signal) {
      signals.add(signal);
      if (signal.type == DataLinkSignalType.dataIndication) {
        data.add(text(signal.data!));
        pids.add(signal.pid);
      }
    };
  }
}

final class Rig {
  Rig._(this.clock, this.aModem, this.bModem, this.aHost, this.bHost, this.a, this.b, this.aJournal, this.bJournal);

  final FakeClock clock;
  final FakeModem aModem;
  final FakeModem bModem;
  final Ax25Host aHost;
  final Ax25Host bHost;
  final Ax25Link a;
  final Ax25Link b;
  final Journal aJournal;
  final Journal bJournal;

  static Future<Rig> connected({
    bool extended = false,
    Ax25LinkOptions aOptions = const Ax25LinkOptions(),
    Ax25LinkOptions bOptions = const Ax25LinkOptions(),
    Duration airtime = const Duration(milliseconds: 20),
    ModemCapabilities? capabilities,
  }) async {
    final clock = FakeClock();
    final caps = capabilities ?? ModemCapabilities.adaptiveModem;
    final aModem = FakeModem(clock: clock, airtime: airtime, capabilities: caps);
    final bModem = FakeModem(clock: clock, airtime: airtime, capabilities: caps);
    aModem.pairWith(bModem);
    if (caps.adaptive) {
      aModem.configureLink(
        LinkAddress.fromAscii(bob.toString()),
        format: 0,
        rateBitsPerSecond: 1200,
        recommendedRateBitsPerSecond: 1200,
        datagramRoom: 256,
        burstRoom: 1100,
        replyWaitUpper: const Duration(milliseconds: 100),
      );
      bModem.configureLink(
        LinkAddress.fromAscii(alice.toString()),
        format: 0,
        rateBitsPerSecond: 1200,
        recommendedRateBitsPerSecond: 1200,
        datagramRoom: 256,
        burstRoom: 1100,
        replyWaitUpper: const Duration(milliseconds: 100),
      );
    }
    final aHost = Ax25Host(aModem, identity: alice, clock: clock);
    final bHost = Ax25Host(bModem, identity: bob, clock: clock);
    final a = aHost.addLink(bob, options: aOptions);
    final b = bHost.addLink(alice, options: bOptions);
    final aj = Journal()..attach(a);
    final bj = Journal()..attach(b);
    a.connect(extended: extended);
    await settle();
    await pumpUntil(
      clock,
      () => a.state == 'Connected' && b.state == 'Connected' && !a.isNegotiatingXid && !b.isNegotiatingXid,
      max: const Duration(seconds: 3),
    );
    return Rig._(clock, aModem, bModem, aHost, bHost, a, b, aj, bj);
  }

  Future<void> close() async {
    await aHost.close();
    await bHost.close();
  }
}
