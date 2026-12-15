@Tags(<String>['interop'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:modem_host/tcp.dart';
import 'package:test/test.dart';

void main() {
  test('connects, exchanges data and disconnects against a real AX.25 stack over KISS TCP', () async {
    final host = Platform.environment['AX25_INTEROP_HOST'] ?? '127.0.0.1';
    final port = int.parse(Platform.environment['AX25_INTEROP_PORT'] ?? '8100');
    final local = Callsign.parse(Platform.environment['AX25_INTEROP_CALLSIGN'] ?? 'M0LTE');
    final peer = Callsign.parse(Platform.environment['AX25_INTEROP_PEER'] ?? 'PN0TST');

    final link = await TcpByteLink.connect(host, port, timeout: const Duration(seconds: 5));
    final modem = KissModem(
      link: link,
      configuration: const KissConfiguration(datagramRoom: 4096, rateBitsPerSecond: 1200),
    );
    final station = Ax25Station(
      modem,
      callsign: local,
      options: const Ax25LinkOptions(
        n1: 256,
        k: 1,
        t1: Duration(seconds: 8),
        n2: 4,
        t2: Duration(milliseconds: 500),
      ),
    );
    addTearDown(() async {
      await station.close();
    });

    final session = await station.connect(peer).timeout(const Duration(seconds: 20));
    expect(session.local, local);
    expect(session.remote, peer);

    final received = <int>[];
    final firstData = Completer<void>();
    var waitingAfterWrite = false;
    Completer<void>? reply;
    final dataSubscription = session.data.listen((Uint8List chunk) {
      received.addAll(chunk);
      if (!firstData.isCompleted) {
        firstData.complete();
      }
      if (waitingAfterWrite && reply != null && !reply.isCompleted) {
        reply.complete();
      }
    });
    addTearDown(dataSubscription.cancel);

    await firstData.future.timeout(const Duration(seconds: 10));
    expect(received, isNotEmpty, reason: 'the stack sends its banner on connection');

    final beforeWrite = received.length;
    reply = Completer<void>();
    waitingAfterWrite = true;
    await session.write('INFO\r'.codeUnits);
    await reply.future.timeout(const Duration(seconds: 10));
    expect(received.length, greaterThan(beforeWrite), reason: 'the stack answers a command with data');

    await session.disconnect().timeout(const Duration(seconds: 10));
    expect(await session.done, Ax25CloseReason.localDisconnect);
  }, timeout: const Timeout(Duration(seconds: 45)));
}
