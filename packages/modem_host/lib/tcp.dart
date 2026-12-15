/// TCP byte link for KISS over TCP.
///
/// This is the only library in `modem_host` that imports `dart:io`. Import
/// `package:modem_host/modem_host.dart` for web builds and this library only
/// on platforms with sockets.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'src/byte_link.dart';
import 'src/clock.dart';

/// A [ByteLink] over a TCP connection.
final class TcpByteLink implements ByteLink {
  /// Wraps an already connected [socket].
  ///
  /// [closeTimeout] bounds how long [close] waits for writes already accepted
  /// before it destroys the connection (default 5 seconds). On expiry the
  /// socket is destroyed and pending writes fail with a [TimeoutException].
  /// The timer uses [clock], which defaults to [SystemClock].
  ///
  /// Throws [ArgumentError] when [closeTimeout] is negative.
  TcpByteLink(
    Socket socket, {
    Duration closeTimeout = const Duration(seconds: 5),
    Clock? clock,
  })  : _socket = socket,
        _closeTimeout = _checkCloseTimeout(closeTimeout),
        _clock = clock ?? SystemClock() {
    _input = StreamController<Uint8List>(
      onPause: () {
        if (!_closed) {
          _socketSubscription.pause();
        }
      },
      onResume: () {
        if (!_closed) {
          _socketSubscription.resume();
        }
      },
    );
    _socketSubscription = _socket.listen(
      _onSocketData,
      onError: _onSocketError,
      onDone: _onSocketDone,
    );
  }

  /// Connects to [host] on [port] with a connect timeout.
  ///
  /// Throws [TimeoutException] when [timeout] passes before the connection is
  /// established, and [SocketException] (or another connection error) if the
  /// attempt fails sooner. The timeout timer uses the injected [Clock]; a host
  /// uses the default system clock and tests pass a [FakeClock].
  ///
  /// The connection attempt uses [Socket.startConnect]. On timeout the
  /// [ConnectionTask] is cancelled, so the OS attempt does not keep running;
  /// any socket that still arrives is destroyed.
  ///
  /// [closeTimeout] is passed to the [TcpByteLink] constructor and bounds how
  /// long [close] waits for writes already accepted.
  static Future<TcpByteLink> connect(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 5),
    Duration closeTimeout = const Duration(seconds: 5),
    Clock? clock,
  }) async {
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', 'A TCP port is 1 to 65535.');
    }
    if (host.isEmpty) {
      throw ArgumentError.value(host, 'host', 'A TCP host must not be empty.');
    }
    if (timeout.isNegative) {
      throw ArgumentError.value(timeout, 'timeout', 'A connect timeout must not be negative.');
    }
    _checkCloseTimeout(closeTimeout);
    final timerClock = clock ?? SystemClock();
    final completer = Completer<Socket>();
    ConnectionTask<Socket>? task;
    var timedOut = false;
    final timer = timerClock.schedule(timeout, () {
      if (completer.isCompleted) {
        return;
      }
      timedOut = true;
      final active = task;
      if (active != null) {
        try {
          active.cancel();
        } catch (_) {
          // Already finished.
        }
      }
      completer.completeError(TimeoutException('Timed out connecting to $host:$port.', timeout));
    });
    late final Future<ConnectionTask<Socket>> startedFuture;
    try {
      startedFuture = Socket.startConnect(host, port);
    } catch (error, stackTrace) {
      timer.cancel();
      Error.throwWithStackTrace(error, stackTrace);
    }
    unawaited(
      startedFuture.then<void>(
        (started) {
          task = started;
          if (timedOut) {
            unawaited(
              started.socket.then<void>(
                (socket) => socket.destroy(),
                onError: (Object _, StackTrace __) {},
              ),
            );
            try {
              started.cancel();
            } catch (_) {
              // Already finished.
            }
            return;
          }
          unawaited(
            started.socket.then<void>(
              (socket) {
                if (timedOut || completer.isCompleted) {
                  socket.destroy();
                  return;
                }
                timer.cancel();
                completer.complete(socket);
              },
              onError: (Object error, StackTrace stackTrace) {
                if (completer.isCompleted) {
                  return;
                }
                timer.cancel();
                completer.completeError(error, stackTrace);
              },
            ),
          );
        },
        onError: (Object error, StackTrace stackTrace) {
          if (completer.isCompleted) {
            return;
          }
          timer.cancel();
          completer.completeError(error, stackTrace);
        },
      ),
    );
    final socket = await completer.future;
    return TcpByteLink(socket, closeTimeout: closeTimeout, clock: timerClock);
  }

  static Duration _checkCloseTimeout(Duration value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'closeTimeout', 'A close timeout must not be negative.');
    }
    return value;
  }

  final Socket _socket;
  final Duration _closeTimeout;
  final Clock _clock;
  late final StreamController<Uint8List> _input;
  late final StreamSubscription<Uint8List> _socketSubscription;
  final Completer<void> _closedCompleter = Completer<void>();
  final Set<Completer<void>> _pendingWrites = <Completer<void>>{};
  Future<void> _writeTail = Future<void>.value();
  ClockTimer? _closeTimer;
  bool _closed = false;
  bool _closing = false;

  /// The address this link is connected to.
  InternetAddress get remoteAddress => _socket.remoteAddress;

  /// The port this link is connected to.
  int get remotePort => _socket.remotePort;

  /// The local address this link is connected from.
  InternetAddress get address => _socket.address;

  /// The local port this link is connected from.
  int get port => _socket.port;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closedCompleter.future;

  @override
  Future<void> write(List<int> data) {
    if (_closed || _closing) {
      return Future<void>.error(StateError('The TCP link is closed.'));
    }
    final bytes = Uint8List.fromList(data);
    final completer = Completer<void>();
    _pendingWrites.add(completer);
    final previous = _writeTail;
    _writeTail = previous.then<void>((_) async {
      if (_closed || completer.isCompleted) {
        _failWrite(completer, StateError('The TCP link is closed.'));
        return;
      }
      try {
        _socket.add(bytes);
        await _socket.flush();
        _completeWrite(completer);
      } catch (error, stackTrace) {
        _failWrite(completer, error, stackTrace);
        if (!_closed) {
          _completeClosed();
        }
      }
    });
    return completer.future;
  }

  void _completeWrite(Completer<void> completer) {
    if (_pendingWrites.remove(completer) && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _failWrite(Completer<void> completer, Object error, [StackTrace? stackTrace]) {
    if (_pendingWrites.remove(completer) && !completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }

  void _failPendingWrites(Object error) {
    final stackTrace = StackTrace.current;
    for (final completer in _pendingWrites.toList()) {
      if (_pendingWrites.remove(completer) && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      await _closedCompleter.future;
      return;
    }
    if (_closing) {
      await _closedCompleter.future;
      return;
    }
    _closing = true;
    final timeoutError = TimeoutException(
      'Close timed out after ${_closeTimeout.inMilliseconds} ms; pending writes failed.',
      _closeTimeout,
    );
    _closeTimer = _clock.schedule(_closeTimeout, () {
      if (_closed) {
        return;
      }
      _failPendingWrites(timeoutError);
      _completeClosed();
    });
    unawaited(_finishClose());
    await _closedCompleter.future;
  }

  Future<void> _finishClose() async {
    try {
      await _writeTail;
    } catch (_) {
      // A failed write already closed the link.
    }
    if (_closed) {
      return;
    }
    try {
      await _socket.flush();
    } catch (_) {
      // The far end may already be gone; still close.
    }
    if (_closed) {
      return;
    }
    try {
      await _socket.close();
    } catch (_) {
      // Already closed.
    }
    _completeClosed();
  }

  void _onSocketData(Uint8List data) {
    if (!_input.isClosed) {
      _input.add(Uint8List.fromList(data));
    }
  }

  void _onSocketError(Object error, StackTrace stackTrace) {
    if (!_input.isClosed) {
      _input.addError(error, stackTrace);
    }
    _completeClosed();
  }

  void _onSocketDone() {
    _completeClosed();
  }

  void _completeClosed() {
    if (_closed) {
      return;
    }
    _closed = true;
    final timer = _closeTimer;
    _closeTimer = null;
    timer?.cancel();
    try {
      _socket.destroy();
    } catch (_) {
      // Already destroyed.
    }
    unawaited(
      _socketSubscription.cancel().then<void>(
            (_) {},
            onError: (Object _, StackTrace __) {},
          ),
    );
    if (!_input.isClosed) {
      unawaited(_input.close());
    }
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
  }
}
