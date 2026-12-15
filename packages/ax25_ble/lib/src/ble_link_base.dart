part of 'ble_links.dart';

/// Shared [ByteLink] behaviour for one connected BLE peripheral.
///
/// The link exposes a single-subscription input stream, serialises writes
/// through a promise chain (the `TcpByteLink` model), chunks each write to the
/// negotiated ATT payload, reports link loss once through [closed], and makes
/// [close] idempotent.
abstract class BleByteLinkBase implements ByteLink {
  BleByteLinkBase({
    required BlePeripheral peripheral,
    required String serviceUuid,
    required String txCharacteristicUuid,
    required Stream<Uint8List> dataStream,
    required List<String> subscribedCharacteristics,
    required int chunkSize,
    required bool writeWithResponse,
  })  : _peripheral = peripheral,
        _serviceUuid = serviceUuid,
        _txCharacteristicUuid = txCharacteristicUuid,
        _subscribedCharacteristics = List<String>.unmodifiable(subscribedCharacteristics),
        _chunkSize = chunkSize,
        _writeWithResponse = writeWithResponse {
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

  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closedCompleter = Completer<void>();
  late final StreamSubscription<Uint8List> _dataSubscription;
  late final StreamSubscription<BleDisconnectEvent> _disconnectSubscription;

  Future<void> _writeTail = Future<void>.value();
  Future<void>? _releaseFuture;
  Completer<void>? _activeWrite;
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
    final previous = _writeTail;
    _writeTail = previous.then<void>((_) async {
      if (_closed) {
        _completeWriteError(completer, StateError('The byte link is closed.'));
        return;
      }
      _activeWrite = completer;
      try {
        for (var offset = 0; offset < bytes.length; offset += _chunkSize) {
          if (_closed) {
            _completeWriteError(completer, StateError('The byte link is closed.'));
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
          _completeWriteError(completer, StateError('The byte link is closed.'));
          return;
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      } catch (error, stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
        if (!_closed) {
          _finishClosed();
          unawaited(_release());
        }
      } finally {
        if (identical(_activeWrite, completer)) {
          _activeWrite = null;
        }
      }
    });
    return completer.future;
  }

  void _completeWriteError(Completer<void> completer, Object error) {
    if (!completer.isCompleted) {
      completer.completeError(error);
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
    if (_closing || _closed) {
      return;
    }
    _finishClosed();
  }

  void _onRemoteClosed() {
    if (_closing || _closed) {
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

  void _finishClosed() {
    if (_closed) {
      return;
    }
    _closed = true;
    final active = _activeWrite;
    if (active != null && !active.isCompleted) {
      active.completeError(StateError('The byte link is closed.'));
    }
    unawaited(_dataSubscription.cancel().then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    unawaited(_disconnectSubscription.cancel().then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    if (!_input.isClosed) {
      unawaited(_input.close());
    }
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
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
    // Let every write accepted before close finish (or fail) in order.
    await _writeTail;
    if (_closed) {
      final release = _releaseFuture;
      if (release != null) {
        await release;
      }
      await _closedCompleter.future;
      return;
    }
    await _release();
    _finishClosed();
    await _closedCompleter.future;
  }
}
