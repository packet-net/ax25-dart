import 'dart:async';
import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

class EventCollector {
  final List<ModemEvent> all = <ModemEvent>[];
  bool done = false;
  late final StreamSubscription<ModemEvent> _subscription;

  EventCollector(Stream<ModemEvent> stream) {
    _subscription = stream.listen(
      all.add,
      onDone: () {
        done = true;
      },
    );
  }

  Future<List<ModemEvent>> take() async {
    await pumpEventQueue();
    final result = List<ModemEvent>.of(all);
    all.clear();
    return result;
  }

  Future<void> dispose() => _subscription.cancel();
}

final LinkAddress alice = LinkAddress.fromAscii('ALICE');
final LinkAddress bob = LinkAddress.fromAscii('BOB');
final LinkAddress carol = LinkAddress.fromAscii('CAROL');
final LinkAddress dave = LinkAddress.fromAscii('DAVE');

const int protocolAx25 = 0;

/// A controllable byte link for KISS tests.
class FakeByteLink implements ByteLink {
  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closed = Completer<void>();
  final List<Uint8List> writes = <Uint8List>[];
  final List<Completer<void>> _heldWrites = <Completer<void>>[];
  bool holdWrites = false;
  bool failNextWrite = false;
  bool _isClosed = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closed.future;

  bool get isClosed => _isClosed;

  int get heldWriteCount => _heldWrites.length;

  @override
  Future<void> write(List<int> data) async {
    if (_isClosed) {
      throw StateError('The byte link is closed.');
    }
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Simulated write failure.');
    }
    writes.add(Uint8List.fromList(data));
    if (holdWrites) {
      final completer = Completer<void>();
      _heldWrites.add(completer);
      await completer.future;
    }
  }

  void releaseNextWrite() {
    _heldWrites.removeAt(0).complete();
  }

  void releaseAllWrites() {
    while (_heldWrites.isNotEmpty) {
      _heldWrites.removeAt(0).complete();
    }
  }

  void feed(List<int> bytes) {
    if (!_isClosed) {
      _input.add(Uint8List.fromList(bytes));
    }
  }

  void feedChunks(List<List<int>> chunks) {
    for (final chunk in chunks) {
      feed(chunk);
    }
  }

  Future<void> remoteClose() async {
    if (_isClosed) {
      return;
    }
    _isClosed = true;
    for (final held in List<Completer<void>>.of(_heldWrites)) {
      if (!held.isCompleted) {
        held.completeError(StateError('The byte link was closed.'));
      }
    }
    _heldWrites.clear();
    if (!_closed.isCompleted) {
      _closed.complete();
    }
    if (!_input.isClosed) {
      await _input.close();
    }
  }

  @override
  Future<void> close() => remoteClose();
}

/// A minimal fake KISS TNC on the far end of a [ByteLink].
class FakeKissTnc implements ByteLink {
  FakeKissTnc({this.autoEchoAckMode = true});

  final bool autoEchoAckMode;
  final StreamController<Uint8List> _input = StreamController<Uint8List>();
  final Completer<void> _closed = Completer<void>();
  final KissDecoder _decoder = KissDecoder();
  final List<KissFrame> receivedFromHost = <KissFrame>[];
  final List<List<int>> rawWrites = <List<int>>[];
  bool _isClosed = false;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> write(List<int> data) async {
    if (_isClosed) {
      throw StateError('The byte link is closed.');
    }
    rawWrites.add(List<int>.of(data));
    for (final frame in _decoder.push(data)) {
      receivedFromHost.add(frame);
      if (autoEchoAckMode && frame.command == KissCommand.ackMode && frame.payload.length > 2) {
        final echo = KissFrame(
          port: frame.port,
          command: KissCommand.ackMode,
          payload: frame.payload.sublist(0, 2),
        );
        _input.add(KissCodec.encode(echo));
      }
    }
  }

  /// Sends a KISS frame from the TNC to the host.
  void sendToHost(KissFrame frame) {
    if (!_isClosed) {
      _input.add(KissCodec.encode(frame));
    }
  }

  /// Sends raw bytes from the TNC to the host.
  void feedRaw(List<int> bytes) {
    if (!_isClosed) {
      _input.add(Uint8List.fromList(bytes));
    }
  }

  Future<void> tncClose() async {
    if (_isClosed) {
      return;
    }
    _isClosed = true;
    if (!_closed.isCompleted) {
      _closed.complete();
    }
    if (!_input.isClosed) {
      await _input.close();
    }
  }

  @override
  Future<void> close() => tncClose();
}
