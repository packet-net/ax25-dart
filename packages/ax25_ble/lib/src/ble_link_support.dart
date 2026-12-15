part of 'ble_links.dart';

const int _defaultMtu = 23;
const int _defaultPayload = 20;
const int _attHeaderBytes = 3;
const int _maxAttPayload = 512;

int _payloadForMtu(int mtu) {
  if (mtu <= _defaultMtu) {
    return _defaultPayload;
  }
  final payload = mtu - _attHeaderBytes;
  if (payload <= _defaultPayload) {
    return _defaultPayload;
  }
  return payload > _maxAttPayload ? _maxAttPayload : payload;
}

void _validateDuration(Duration value, String name) {
  if (value.isNegative) {
    throw ArgumentError.value(value, name, 'A duration must not be negative.');
  }
}

void _validateMtu(int preferredMtu) {
  if (preferredMtu < _defaultMtu) {
    throw ArgumentError.value(preferredMtu, 'preferredMtu', 'An ATT MTU is at least 23.');
  }
}

Future<void> _delay(Clock clock, Duration duration) {
  if (duration <= Duration.zero) {
    return Future<void>.value();
  }
  final completer = Completer<void>();
  clock.schedule(duration, () {
    if (!completer.isCompleted) {
      completer.complete();
    }
  });
  return completer.future;
}

Future<BleScannedDevice> _scanFirst(
  BleBackend central, {
  List<String> withServices = const <String>[],
  String? namePrefix,
  required bool Function(BleScannedDevice device) matches,
  required Duration timeout,
  required Clock clock,
  required String what,
}) async {
  final found = Completer<BleScannedDevice>();
  final timer = clock.schedule(timeout, () {
    if (!found.isCompleted) {
      found.completeError(TimeoutException('No $what found within ${timeout.inMilliseconds} ms.', timeout));
    }
  });
  final subscription = central.scanResults.listen(
    (BleScannedDevice device) {
      if (!found.isCompleted && matches(device)) {
        found.complete(device);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!found.isCompleted) {
        found.completeError(error, stackTrace);
      }
    },
    onDone: () {
      if (!found.isCompleted) {
        found.completeError(StateError('Scan stopped before a $what was found.'));
      }
    },
  );
  try {
    await central.startScan(withServices: withServices, namePrefix: namePrefix);
  } catch (error, stackTrace) {
    if (!found.isCompleted) {
      found.completeError(error, stackTrace);
    }
  }
  try {
    return await found.future;
  } finally {
    timer.cancel();
    await subscription.cancel();
    try {
      await central.stopScan();
    } catch (_) {
      // A cleanup error must not replace the scan result.
    }
  }
}

BleGattService _requireService(List<BleGattService> services, String serviceUuid, String label) {
  for (final service in services) {
    if (service.uuid == serviceUuid) {
      return service;
    }
  }
  throw BleLinkException('$label service $serviceUuid was not found.');
}

BleGattCharacteristic _requireCharacteristic(
  BleGattService service,
  String characteristicUuid,
  String label,
) {
  for (final characteristic in service.characteristics) {
    if (characteristic.uuid == characteristicUuid) {
      return characteristic;
    }
  }
  throw BleLinkException('$label characteristic $characteristicUuid was not found.');
}

Future<void> _disconnectPeripheral(
  BlePeripheral peripheral,
  String serviceUuid,
  Iterable<String> subscribedCharacteristics, {
  bool unsubscribe = true,
}) async {
  if (unsubscribe) {
    for (final characteristicUuid in subscribedCharacteristics) {
      try {
        await peripheral.unsubscribeNotifications(serviceUuid, characteristicUuid);
      } catch (_) {
        // Keep releasing the rest.
      }
    }
  }
  try {
    await peripheral.disconnect();
  } catch (_) {
    // Already disconnected.
  }
}

/// Watches a peripheral's disconnect stream during link setup.
final class _SetupWatch {
  _SetupWatch(BlePeripheral peripheral, this._label) {
    _subscription = peripheral.disconnects.listen(
      (_) => _drop(),
      onError: (Object error, StackTrace stackTrace) => _drop(),
      onDone: _drop,
    );
  }

  final String _label;
  late final StreamSubscription<BleDisconnectEvent> _subscription;
  final Completer<void> _dropped = Completer<void>();

  bool get hasDropped => _dropped.isCompleted;

  Future<void> get dropped => _dropped.future;

  BleLinkException get dropException => BleLinkException('$_label disconnected during setup.');

  void _drop() {
    if (!hasDropped) {
      _dropped.complete();
    }
  }

  void check() {
    if (hasDropped) {
      throw dropException;
    }
  }

  Future<void> dispose() async {
    try {
      await _subscription.cancel();
    } catch (_) {
      // Already cancelled.
    }
  }
}

/// Buffers notification chunks received before the link's input listener exists.
final class _DataBuffer {
  _DataBuffer(Stream<Uint8List> source) {
    _subscription = source.listen(
      (Uint8List chunk) {
        if (!_controller.isClosed) {
          _controller.add(Uint8List.fromList(chunk));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_controller.isClosed) {
          _controller.addError(error, stackTrace);
        }
      },
      onDone: () {
        if (!_controller.isClosed) {
          unawaited(_controller.close());
        }
      },
    );
  }

  final StreamController<Uint8List> _controller = StreamController<Uint8List>();
  late final StreamSubscription<Uint8List> _subscription;

  Stream<Uint8List> get stream => _controller.stream;

  Future<void> dispose() async {
    try {
      await _subscription.cancel();
    } catch (_) {
      // Already cancelled.
    }
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
