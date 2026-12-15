import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

void main() {
  test('multiplexer sends frames in FIFO order and confirms the client', () {
    final clock = FakeClock();
    final sent = <(int, Ax25Frame, bool)>[];
    final confirms = <int>[];
    final indications = <Ax25Frame>[];
    var releases = 0;
    final mux = LinkMultiplexer(
      clock: clock,
      onPhData: (client, frame, {required expedited}) => sent.add((client, frame, expedited)),
      onLmSeizeConfirm: confirms.add,
      onLmDataIndication: indications.add,
      onPhRelease: () => releases++,
    );
    addTearDown(mux.dispose);

    final f1 = Ax25Frame.i(
      destination: Callsign('BOB'),
      source: Callsign('ALICE'),
      nr: 0,
      ns: 0,
      info: 'one'.codeUnits,
    );
    final f2 = Ax25Frame.i(
      destination: Callsign('BOB'),
      source: Callsign('ALICE'),
      nr: 0,
      ns: 1,
      info: 'two'.codeUnits,
    );
    mux.sendData(1, f1);
    expect(mux.state, 'Idle');
    mux.sendData(2, f2);
    expect(mux.state, 'Idle');
    expect(sent.map((e) => e.$1).toList(), [1, 2]);
    expect(sent.map((e) => e.$2.info).toList(), [f1.info, f2.info]);
    expect(sent.every((e) => e.$3 == false), isTrue);
    expect(confirms, [1, 2]);
    expect(releases, 2);

    final rr = Ax25Frame.rr(
      destination: Callsign('BOB'),
      source: Callsign('ALICE'),
      nr: 1,
      isCommand: false,
      pollFinal: true,
    );
    mux.receiveFrame(rr);
    expect(indications, [rr]);
  });

  test('requestSeize holds the channel until release and expedited marking passes through', () {
    final clock = FakeClock();
    final sent = <(int, Ax25Frame, bool)>[];
    final confirms = <int>[];
    var releases = 0;
    final mux = LinkMultiplexer(
      clock: clock,
      onPhData: (client, frame, {required expedited}) => sent.add((client, frame, expedited)),
      onLmSeizeConfirm: confirms.add,
      onLmDataIndication: (_) {},
      onPhRelease: () => releases++,
    );
    addTearDown(mux.dispose);

    mux.requestSeize(7);
    expect(mux.state, 'Seized');
    expect(confirms, [7]);
    expect(sent, isEmpty);
    mux.release(7);
    expect(mux.state, 'Idle');
    expect(releases, 1);

    final rr = Ax25Frame.rr(
      destination: Callsign('BOB'),
      source: Callsign('ALICE'),
      nr: 2,
      isCommand: false,
      pollFinal: true,
    );
    mux.sendData(7, rr, expedited: true);
    expect(sent.single.$3, isTrue);
    expect(sent.single.$2, rr);

    mux.setChannelBusy(true);
    mux.setChannelBusy(false);
    expect(mux.state, 'Idle');
  });
}
