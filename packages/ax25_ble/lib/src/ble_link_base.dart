part of 'ble_links.dart';

/// Shared [ByteLink] behaviour for one connected BLE peripheral.
///
/// The link exposes a single-subscription input stream, serialises writes
/// through a promise chain (the `TcpByteLink` model), chunks each write to the
/// configured payload, reports link loss once through [closed], bounds [close]
/// with `closeTimeout` on the injected clock, and makes [close] idempotent.
abstract class BleByteLinkBase implements ByteLink {
  BleByteLinkBase({
    required BlePeripheral peripheral,
    required String serviceUuid,
    required String txCharacteristicUuid,
    required Stream<Uint8List> dataStream,
    required List<String> subscribedCharacteristics,
    required int chunkSize,
    required bool writeWithResponse,
    required Clock clock,
    required Duration closeTimeout,
    Future<void> Function()? disposeData,
  })  : _peripheral = peripheral,
        _serviceUuid = serviceUuid,
        _txCharacteristicUuid = txCharacteristicUuid,
        _subscribedCharacteristics = List<String>.unmodifiable(subscribedCharacteristics),
        _chunkSize = chunkSize,
        _writeWithResponse = writeWithResponse,
        _clock = clock,
        _closeTimeout = closeTimeout,
        _disposeData = disposeData {
    _dataSubscription = dataStream.listen(
      _onData,
      onError: _onDataError,
      onDone: _onRemoteClosed,
    );
    _disconnectSubscription = _peripheral.disconnects.listen(
      _onDisconnect,
      onError: (Object error, StackTrace stackTrace) => _onDisconnect(BleDisconnectEvent(error: error)),
      onDone: _onRemoteClosed,
    );
  }

  final BlePeripheral _peripheral;
  final String _serviceUuid;
  final String _txCharacteristicUuid;
  final List<String> _subscribedCharacteristics;
  final int _chunkSize;
  final bool _writeWithResponse;
  final Clock _clock;
  final Duration _closeTimeout;
  final Future<void> Function()? _disposeData;

  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closedCompleter = Completer<void>();
  late final StreamSubscription<Uint8List> _dataSubscription;
  late final StreamSubscription<BleDisconnectEvent> _disconnectSubscription;

  final Set<Completer<void>> _pendingWrites = <Completer<void>>{};
  Future<void> _writeTail = Future<void>.value();
  Future<void>? _releaseFuture;
  ClockTimer? _closeTimer;
  bool _closed = false;
  bool _closing = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closedCompleter.future;

  @override
  Future<void> write(List<int> data) {
    if (_closed || _closing) {
      return Future<void>.error(StateError('The byte link is closed.'));
    }
    final bytes = Uint8List.fromList(data);
    final completer = Completer<void>();
    _pendingWrites.add(completer);
    final previous = _writeTail;
    _writeTail = previous.then<void>((_) async {
      if (_closed || completer.isCompleted) {
        _failWrite(completer, StateError('The byte link is closed.'));
        return;
      }
      try {
        for (var offset = 0; offset < bytes.length; offset += _chunkSize) {
          if (_closed || completer.isCompleted) {
            _failWrite(completer, StateError('The byte link is closed.'));
            return;
          }
          final end = offset + _chunkSize < bytes.length ? offset + _chunkSize : bytes.length;
          final chunk = bytes.sublist(offset, end);
          await _peripheral.write(
            _serviceUuid,
            _txCharacteristicUuid,
            chunk,
            withResponse: _writeWithResponse,
          );
        }
        if (_closed) {
          _failWrite(completer, StateError('The byte link is closed.'));
          return;
        }
        _completeWrite(completer);
      } catch (error, stackTrace) {
        _failWrite(completer, error, stackTrace);
        if (!_closed) {
          _finishClosed();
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

  void _onData(Uint8List data) {
    if (_closed || _input.isClosed) {
      return;
    }
    _input.add(Uint8List.fromList(data));
  }

  void _onDataError(Object error, StackTrace stackTrace) {
    if (!_closed && !_input.isClosed) {
      _input.addError(error, stackTrace);
    }
    _onRemoteClosed();
  }

  void _onDisconnect(BleDisconnectEvent event) {
    if (_closed) {
      return;
    }
    _finishClosed();
  }

  void _onRemoteClosed() {
    if (_closed) {
      return;
    }
    _finishClosed();
  }

  Future<void> _release() {
    final existing = _releaseFuture;
    if (existing != null) {
      return existing;
    }
    final future = _releaseNow();
    _releaseFuture = future;
    return future;
  }

  Future<void> _releaseNow() async {
    for (final characteristicUuid in _subscribedCharacteristics) {
      try {
        await _peripheral.unsubscribeNotifications(_serviceUuid, characteristicUuid);
      } catch (_) {
        // The link may already be gone; still disconnect.
      }
    }
    try {
      await _peripheral.disconnect();
    } catch (_) {
      // Already disconnected.
    }
  }

  void _disposeBufferedData() {
    final disposeData = _disposeData;
    if (disposeData == null) {
      return;
    }
    unawaited(disposeData().then<void>((_) {}, onError: (Object _, StackTrace __) {}));
  }

  void _finishClosed() {
    if (_closed) {
      return;
    }
    _closed = true;
    final timer = _closeTimer;
    _closeTimer = null;
    timer?.cancel();
    _failPendingWrites(StateError('The byte link is closed.'));
    unawaited(_dataSubscription.cancel().then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    unawaited(_disconnectSubscription.cancel().then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    _disposeBufferedData();
    if (!_input.isClosed) {
      unawaited(_input.close());
    }
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
    unawaited(_release());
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
      _finishClosed();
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
    await _release();
    if (_closed) {
      return;
    }
    _finishClosed();
  }
}
