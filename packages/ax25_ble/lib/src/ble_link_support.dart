part of 'ble_links.dart';

const int _defaultMtu = 23;
const int _defaultPayload = 20;
const int _attHeaderBytes = 3;

int _payloadForMtu(int mtu) {
  if (mtu <= _defaultMtu) {
    return _defaultPayload;
  }
  final payload = mtu - _attHeaderBytes;
  return payload > _defaultPayload ? payload : _defaultPayload;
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
  required bool Function(BleScannedDevice device) matches,
  required Duration timeout,
  required Clock clock,
  required String what,
}) async {
  final found = Completer<BleScannedDevice>();
  final timer = clock.schedule(timeout, () {
    if (!found.isCompleted) {
      found.completeError(TimeoutException('No $what found within $timeout.'));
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
    await central.startScan(withServices: withServices);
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

void _requireCharacteristic(BleGattService service, String characteristicUuid, String label) {
  if (!service.characteristicUuids.contains(characteristicUuid)) {
    throw BleLinkException('$label characteristic $characteristicUuid was not found.');
  }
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
