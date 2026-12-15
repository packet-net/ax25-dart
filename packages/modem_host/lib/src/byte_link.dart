/// Abstract byte link for KISS modems.
library;

import 'dart:typed_data';

/// A bidirectional byte stream a KISS modem runs over.
///
/// TCP, serial and Bluetooth links plug in by implementing this interface.
/// The KISS shim writes one complete frame per [write] call and waits for each
/// write to complete before the next, so frames never interleave.
abstract interface class ByteLink {
  /// Incoming bytes from the far end, in arbitrary chunks.
  ///
  /// Single-subscription. The stream closes when the link closes.
  Stream<Uint8List> get input;

  /// Writes [data] to the far end.
  ///
  /// [data] may be any length; the link splits a long write to its
  /// transport's limit and writes the bytes in order. Completes when the
  /// transport has accepted the bytes. Throws if the link is closed or the
  /// write fails.
  Future<void> write(List<int> data);

  /// Closes this side. Idempotent.
  Future<void> close();

  /// Completes once when the link is closed, whether by this side or the far
  /// end. Never errors.
  Future<void> get closed;
}
