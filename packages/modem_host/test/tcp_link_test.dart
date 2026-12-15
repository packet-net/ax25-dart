import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';
import 'package:modem_host/tcp.dart';
import 'package:test/test.dart';

Future<int> unusedPort() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = server.port;
  await server.close();
  return port;
}

/// Makes [socket] send a TCP reset when it is destroyed (SO_LINGER 0).
void resetSocket(Socket socket) {
  // Linux struct linger { int l_onoff; int l_linger; } and SO_LINGER is 13.
  final value = ByteData(8)
    ..setInt32(0, 1, Endian.host)
    ..setInt32(4, 0, Endian.host);
  socket.setRawOption(
    RawSocketOption(RawSocketOption.levelSocket, 13, value.buffer.asUint8List()),
  );
  socket.destroy();
}

class ByteCollector {
  ByteCollector(Stream<Uint8List> stream) {
    _subscription = stream.listen(
      (chunk) {
        bytes.addAll(chunk);
        _check();
      },
      onError: (Object error, StackTrace stackTrace) {
        errors.add(error);
        for (final completer in List<Completer<void>>.of(_errorWaiters)) {
          if (!completer.isCompleted) {
            completer.complete();
          }
        }
        _errorWaiters.clear();
      },
      onDone: () {
        done = true;
        _check();
      },
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  final List<int> bytes = <int>[];
  final List<Object> errors = <Object>[];
  bool done = false;
  final List<(int, Completer<void>)> _byteWaiters = <(int, Completer<void>)>[];
  final List<Completer<void>> _doneWaiters = <Completer<void>>[];
  final List<Completer<void>> _errorWaiters = <Completer<void>>[];

  void _check() {
    for (var i = _byteWaiters.length - 1; i >= 0; i--) {
      final (count, completer) = _byteWaiters[i];
      if (bytes.length >= count) {
        _byteWaiters.removeAt(i);
        completer.complete();
      }
    }
    if (done) {
      for (final completer in List<Completer<void>>.of(_doneWaiters)) {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
      _doneWaiters.clear();
    }
  }

  Future<void> waitForBytes(int count) {
    if (bytes.length >= count) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _byteWaiters.add((count, completer));
    return completer.future;
  }

  Future<void> waitDone() {
    if (done) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _doneWaiters.add(completer);
    return completer.future;
  }

  Future<void> waitForError() {
    if (errors.isNotEmpty) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _errorWaiters.add(completer);
    return completer.future;
  }

  Future<void> dispose() => _subscription.cancel();
}

class CountCollector {
  CountCollector(Stream<Uint8List> stream, this.expected) {
    _subscription = stream.listen(
      (chunk) {
        count += chunk.length;
        if (!_countReached.isCompleted && count >= expected) {
          _countReached.complete();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_done.isCompleted) {
          _done.completeError(error, stackTrace);
        }
      },
      onDone: () {
        done = true;
        if (!_done.isCompleted) {
          _done.complete();
        }
      },
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  final int expected;
  int count = 0;
  bool done = false;
  final Completer<void> _countReached = Completer<void>();
  final Completer<void> _done = Completer<void>();

  Future<void> waitForCount(int target) async {
    if (count >= target) {
      return;
    }
    await _countReached.future;
  }

  Future<void> waitDone() async {
    await _done.future;
    if (count < expected) {
      throw StateError('Stream ended at $count of $expected bytes.');
    }
  }

  Future<void> dispose() => _subscription.cancel();
}

/// A Socket wrapper whose sink can fail while its input side stays healthy.
class FailingSinkSocket implements Socket {
  FailingSinkSocket(this._inner);

  final Socket _inner;
  bool failAdd = false;
  bool failFlush = false;
  bool destroyed = false;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _inner.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  void add(List<int> data) {
    if (failAdd) {
      throw const SocketException('Simulated sink add failure.');
    }
    _inner.add(data);
  }

  @override
  Future flush() {
    if (failFlush) {
      return Future.error(const SocketException('Simulated sink flush failure.'));
    }
    return _inner.flush();
  }

  @override
  Future close() => _inner.close();

  @override
  void destroy() {
    destroyed = true;
    _inner.destroy();
  }

  @override
  Future get done => _inner.done;

  @override
  InternetAddress get address => _inner.address;

  @override
  InternetAddress get remoteAddress => _inner.remoteAddress;

  @override
  int get port => _inner.port;

  @override
  int get remotePort => _inner.remotePort;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('TcpByteLink against a local server socket', () {
    test('connects, carries bytes both ways, and closes cleanly', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(
        InternetAddress.loopbackIPv4.address,
        server.port,
        timeout: const Duration(seconds: 2),
      );
      final peer = await accepted.future;
      final link = await linkFuture;
      expect(link.remotePort, server.port);

      final serverBytes = ByteCollector(peer);
      final clientBytes = ByteCollector(link.input);
      addTearDown(serverBytes.dispose);
      addTearDown(clientBytes.dispose);

      await link.write(<int>[1, 2, 3, 4, 5]);
      await serverBytes.waitForBytes(5);
      expect(serverBytes.bytes, <int>[1, 2, 3, 4, 5]);

      peer.add(<int>[9, 8, 7, 6]);
      await peer.flush();
      await clientBytes.waitForBytes(4);
      expect(clientBytes.bytes, <int>[9, 8, 7, 6]);

      await link.close();
      await link.closed;
      await clientBytes.waitDone();
      await serverBytes.waitDone();
      expect(clientBytes.done, isTrue);
      expect(serverBytes.done, isTrue);
      await expectLater(link.write(<int>[1]), throwsStateError);
      await link.close();
    });

    test('far end closing ends input, destroys the socket and lets later close complete', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;
      final clientBytes = ByteCollector(link.input);
      final serverBytes = ByteCollector(peer);
      addTearDown(clientBytes.dispose);
      addTearDown(serverBytes.dispose);

      peer.add(<int>[0xAA, 0xBB]);
      await peer.flush();
      await peer.close();
      await clientBytes.waitForBytes(2);
      await clientBytes.waitDone();
      await link.closed;
      expect(clientBytes.bytes, <int>[0xAA, 0xBB]);
      expect(clientBytes.done, isTrue);
      await expectLater(link.write(<int>[1]), throwsStateError);

      // The client socket was destroyed on the far-end close, so calling
      // close() later completes and the server's peer sees its end.
      await link.close();
      await serverBytes.waitDone();
      expect(serverBytes.done, isTrue);
    });

    test('far-end reset reports an input error and closes the link', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;
      final clientBytes = ByteCollector(link.input);
      addTearDown(clientBytes.dispose);

      resetSocket(peer);
      await clientBytes.waitForError();
      expect(clientBytes.errors, hasLength(1));
      expect(clientBytes.errors.single, isA<SocketException>());
      await clientBytes.waitDone();
      expect(clientBytes.done, isTrue);
      await link.closed;
      await expectLater(link.write(<int>[1]), throwsStateError);
      await link.close();
    });

    test('a write failing mid-flush closes the link and reports the error', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;
      final clientBytes = ByteCollector(link.input);
      addTearDown(clientBytes.dispose);

      final resetDone = Completer<void>();
      peer.listen(
        (chunk) {
          if (!resetDone.isCompleted) {
            resetDone.complete();
            resetSocket(peer);
          }
        },
        onError: (Object _) {},
        onDone: () {
          if (!resetDone.isCompleted) {
            resetDone.complete();
          }
        },
      );
      final writeFuture = link.write(Uint8List(8 << 20));
      await resetDone.future;
      await expectLater(writeFuture, throwsA(isA<SocketException>()));
      await link.closed;
      await clientBytes.waitDone();
      expect(clientBytes.done, isTrue);
      await expectLater(link.write(<int>[1]), throwsStateError);
    });

    test('close waits for an in-flight write and delivers every byte', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;
      final size = 8 << 20;
      final counts = CountCollector(peer, size);
      addTearDown(counts.dispose);

      final writeFuture = link.write(Uint8List(size));
      final closeFuture = link.close();
      await Future.wait(<Future<void>>[writeFuture, closeFuture]);
      await counts.waitForCount(size);
      await counts.waitDone();
      expect(counts.count, size);
      expect(counts.done, isTrue);
      await link.closed;
    });

    test('overlapping writes queue in call order', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;
      final serverBytes = ByteCollector(peer);
      addTearDown(serverBytes.dispose);

      final first = link.write(<int>[1, 2, 3]);
      final second = link.write(<int>[4, 5, 6]);
      final third = link.write(<int>[7, 8]);
      await Future.wait(<Future<void>>[first, second, third]);
      await serverBytes.waitForBytes(8);
      expect(serverBytes.bytes, <int>[1, 2, 3, 4, 5, 6, 7, 8]);
      await link.close();
      await serverBytes.waitDone();
    });

    test('input backpressure pauses and resumes the socket stream', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final linkFuture = TcpByteLink.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      final link = await linkFuture;

      const total = 8 * 1024 * 1024;
      var received = 0;
      final first = Completer<void>();
      final all = Completer<void>();
      late final StreamSubscription<Uint8List> subscription;
      subscription = link.input.listen((chunk) {
        received += chunk.length;
        if (!first.isCompleted) {
          first.complete();
          subscription.pause();
        }
        if (received >= total && !all.isCompleted) {
          all.complete();
        }
      });
      addTearDown(subscription.cancel);

      peer.add(Uint8List(total));
      var flushed = false;
      final flushFuture = peer.flush().then((_) {
        flushed = true;
      });
      await first.future;
      await pumpEventQueue(times: 1000);
      // While the input subscription is paused, the socket stream is paused
      // too, so the server cannot flush all 8 MB into the client.
      expect(flushed, isFalse);

      subscription.resume();
      await flushFuture;
      await all.future;
      expect(received, total);
      await link.close();
    });

    test('connect failure throws and cancels the timeout', () async {
      final port = await unusedPort();
      final clock = FakeClock();
      final future = TcpByteLink.connect(
        InternetAddress.loopbackIPv4.address,
        port,
        timeout: const Duration(seconds: 5),
        clock: clock,
      );
      await expectLater(future, throwsA(isA<SocketException>()));
      expect(clock.activeTimers, 0);
    });

    test('connect timeout throws TimeoutException on the injected clock', () async {
      final port = await unusedPort();
      final clock = FakeClock();
      final future = TcpByteLink.connect(
        InternetAddress.loopbackIPv4.address,
        port,
        timeout: const Duration(seconds: 2),
        clock: clock,
      );
      clock.advance(const Duration(seconds: 2));
      await expectLater(future, throwsA(isA<TimeoutException>()));
      await pumpEventQueue();
    });

    test('timeout against a hanging connect cancels its ConnectionTask', () async {
      final clock = FakeClock();
      var cancelled = false;
      final neverSocket = Completer<Socket>();
      final task = ConnectionTask.fromSocket<Socket>(neverSocket.future, () {
        cancelled = true;
        if (!neverSocket.isCompleted) {
          neverSocket.completeError(const SocketException('Connection cancelled.'));
        }
      });
      await IOOverrides.runZoned(
        () async {
          final future = TcpByteLink.connect(
            '192.0.2.1',
            1234,
            timeout: const Duration(seconds: 2),
            clock: clock,
          );
          await pumpEventQueue();
          clock.advance(const Duration(seconds: 2));
          await expectLater(future, throwsA(isA<TimeoutException>()));
          expect(cancelled, isTrue);
          await pumpEventQueue();
        },
        socketStartConnect: (host, port, {sourceAddress, sourcePort = 0}) {
          return Future<ConnectionTask<Socket>>.value(task);
        },
      );
    });

    test('a late socket arriving after timeout is destroyed', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final lateSocket = await Socket.connect(InternetAddress.loopbackIPv4.address, server.port);
      final latePeer = await accepted.future;
      final latePeerClosed = Completer<void>();
      final latePeerSubscription = latePeer.listen(
        (_) {},
        onError: (Object _) {
          if (!latePeerClosed.isCompleted) {
            latePeerClosed.complete();
          }
        },
        onDone: () {
          if (!latePeerClosed.isCompleted) {
            latePeerClosed.complete();
          }
        },
      );
      addTearDown(latePeerSubscription.cancel);
      final lateCompleter = Completer<Socket>();
      final task = ConnectionTask.fromSocket<Socket>(lateCompleter.future, () {});
      await IOOverrides.runZoned(
        () async {
          final clock = FakeClock();
          final future = TcpByteLink.connect(
            '127.0.0.1',
            server.port,
            timeout: const Duration(seconds: 2),
            clock: clock,
          );
          await pumpEventQueue();
          clock.advance(const Duration(seconds: 2));
          await expectLater(future, throwsA(isA<TimeoutException>()));
          lateCompleter.complete(lateSocket);
          await latePeerClosed.future;
        },
        socketStartConnect: (host, port, {sourceAddress, sourcePort = 0}) {
          return Future<ConnectionTask<Socket>>.value(task);
        },
      );
    });

    test('a write failing without a read-side failure closes the link', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final realSocket = await Socket.connect(InternetAddress.loopbackIPv4.address, server.port);
      final peer = await accepted.future;
      addTearDown(peer.destroy);
      final wrapper = FailingSinkSocket(realSocket)..failFlush = true;
      expect(
        () => TcpByteLink(wrapper, closeTimeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      final link = TcpByteLink(wrapper, clock: FakeClock());
      final input = ByteCollector(link.input);
      addTearDown(input.dispose);

      // The read side is healthy before the write failure.
      peer.add(<int>[0x55]);
      await peer.flush();
      await input.waitForBytes(1);
      expect(input.bytes, <int>[0x55]);

      await expectLater(link.write(<int>[1]), throwsA(isA<SocketException>()));
      expect(wrapper.destroyed, isTrue);
      await link.closed;
      await input.waitDone();
      expect(input.done, isTrue);
      await expectLater(link.write(<int>[2]), throwsStateError);
    });

    test('close times out on a stalled peer, destroying the socket and failing pending writes', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final serverSubscription = server.listen(accepted.complete);
      addTearDown(serverSubscription.cancel);

      final clock = FakeClock();
      final linkFuture = TcpByteLink.connect(
        InternetAddress.loopbackIPv4.address,
        server.port,
        clock: clock,
        closeTimeout: const Duration(seconds: 3),
      );
      final peer = await accepted.future;
      addTearDown(peer.destroy);
      final link = await linkFuture;
      // The peer never listens, so it stops reading and the client write
      // cannot drain its send buffer.
      final writeFuture = link.write(Uint8List(16 << 20));
      final writeOutcome = writeFuture.then<Object?>((_) => null, onError: (Object error) => error);
      final closeFuture = link.close();
      await pumpEventQueue();
      clock.advance(const Duration(seconds: 3));
      await closeFuture;

      final writeError = await writeOutcome;
      expect(writeError, isA<TimeoutException>());
      expect(writeError.toString().contains('\n'), isFalse);
      await link.closed;
      expect(clock.activeTimers, 0);
      await expectLater(link.write(<int>[1]), throwsStateError);
    });

    test('validates connection arguments', () async {
      await expectLater(TcpByteLink.connect('', 1234), throwsArgumentError);
      await expectLater(TcpByteLink.connect('127.0.0.1', 0), throwsArgumentError);
      await expectLater(TcpByteLink.connect('127.0.0.1', 70000), throwsArgumentError);
      await expectLater(
        TcpByteLink.connect('127.0.0.1', 1234, timeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      await expectLater(
        TcpByteLink.connect('127.0.0.1', 1234, closeTimeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
    });
  });

  group('package boundary', () {
    test('only tcp.dart imports dart:io under lib', () {
      final lib = Directory('lib');
      expect(lib.existsSync(), isTrue);
      final offenders = <String>[];
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) {
          continue;
        }
        final normalized = entity.path.replaceAll('\\', '/');
        if (normalized == 'lib/tcp.dart') {
          continue;
        }
        final source = entity.readAsStringSync();
        if (source.contains("import 'dart:io'") || source.contains('import "dart:io"')) {
          offenders.add(normalized);
        }
      }
      expect(offenders, isEmpty);
      final mainSource = File('lib/modem_host.dart').readAsStringSync();
      expect(mainSource.contains("export 'tcp.dart'"), isFalse);
    });
  });
}
