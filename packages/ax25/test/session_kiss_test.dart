import 'dart:async';
import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

import 'link_support.dart';

final class _TncSide implements ByteLink {
  _TncSide(this._tnc, this._index);

  final _FakeTnc _tnc;
  final int _index;
  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closed = Completer<void>();
  bool _isClosed = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> write(List<int> data) async {
    _tnc._receive(_index, Uint8List.fromList(data));
  }

  @override
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    if (!_closed.isCompleted) _closed.complete();
    if (!_input.isClosed) await _input.close();
  }

  void _deliver(List<int> bytes) {
    if (!_isClosed && !_input.isClosed) {
      _input.add(Uint8List.fromList(bytes));
    }
  }
}

final class _FakeTnc {
  _FakeTnc() {
    sides = <_TncSide>[_TncSide(this, 0), _TncSide(this, 1)];
  }

  late final List<_TncSide> sides;
  final List<KissDecoder> _decoders = <KissDecoder>[KissDecoder(), KissDecoder()];
  int forwarded = 0;

  void _receive(int from, Uint8List bytes) {
    for (final frame in _decoders[from].push(bytes)) {
      if (frame.command != KissCommand.data) continue;
      final wire = KissCodec.encode(
        KissFrame(port: frame.port, command: KissCommand.data, payload: frame.payload),
      );
      forwarded++;
      final to = sides[1 - from];
      for (var offset = 0; offset < wire.length; offset += 3) {
        final end = offset + 3 < wire.length ? offset + 3 : wire.length;
        to._deliver(wire.sublist(offset, end));
      }
    }
  }
}

List<int> _pattern(int length, int seed) => <int>[for (var i = 0; i < length; i++) (i * 29 + seed) & 0xff];

void main() {
  test('KissModem pair over a fake TNC connects, exchanges data both ways and disconnects', () async {
    final clock = FakeClock();
    final tnc = _FakeTnc();
    final aModem = KissModem(
      link: tnc.sides[0],
      configuration: const KissConfiguration(datagramRoom: 4096, rateBitsPerSecond: 1200),
      clock: clock,
    );
    final bModem = KissModem(
      link: tnc.sides[1],
      configuration: const KissConfiguration(datagramRoom: 4096, rateBitsPerSecond: 1200),
      clock: clock,
    );
    final options = const Ax25LinkOptions(
      n1: 2048,
      k: 2,
      t1: Duration(seconds: 10),
      t2: Duration(milliseconds: 50),
    );
    final a = Ax25Station(aModem, callsign: alice, clock: clock, options: options);
    final b = Ax25Station(bModem, callsign: bob, clock: clock, options: options);
    addTearDown(() async {
      await a.close();
      await b.close();
    });

    final inbound = <Ax25Session>[];
    b.listen().listen(inbound.add);
    Ax25Session? aSession;
    Object? connectFailure;
    var connectSettled = false;
    final connectFuture = a.connect(bob).then<void>(
      (session) {
        aSession = session;
        connectSettled = true;
      },
      onError: (Object error) {
        connectFailure = error;
        connectSettled = true;
      },
    );
    await pumpUntil(
      clock,
      () => inbound.length == 1 && connectSettled,
      step: const Duration(milliseconds: 50),
      max: const Duration(seconds: 15),
    );
    await connectFuture;
    expect(connectFailure, isNull);
    final aS = aSession!;
    final bSession = inbound.single;
    expect(aS.local, alice);
    expect(aS.remote, bob);
    expect(bSession.local, bob);
    expect(bSession.remote, alice);

    final aPayload = _pattern(2048 * 3 - 53, 7);
    final bPayload = _pattern(2048 * 9 - 41, 9);
    final atB = <int>[];
    final atA = <int>[];
    bSession.data.listen(atB.addAll);
    aS.data.listen(atA.addAll);
    await aS.write(aPayload);
    await bSession.write(bPayload);
    await pumpUntil(
      clock,
      () => atB.length == aPayload.length && atA.length == bPayload.length,
      step: const Duration(milliseconds: 50),
      max: const Duration(seconds: 30),
    );
    expect(atB, orderedEquals(aPayload));
    expect(atA, orderedEquals(bPayload));
    expect(tnc.forwarded, greaterThan(2), reason: 'frames passed through the fake TNC as KISS bytes');

    Ax25CloseReason? aReason;
    Ax25CloseReason? bReason;
    aS.done.then((reason) => aReason = reason);
    bSession.done.then((reason) => bReason = reason);
    final disconnect = bSession.disconnect();
    await pumpUntil(
      clock,
      () => aReason != null && bReason != null,
      step: const Duration(milliseconds: 50),
      max: const Duration(seconds: 15),
    );
    await disconnect;
    expect(bReason, Ax25CloseReason.localDisconnect);
    expect(aReason, Ax25CloseReason.remoteDisconnect);
  });
}
