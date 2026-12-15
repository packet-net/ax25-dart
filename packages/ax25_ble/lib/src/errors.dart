/// Errors raised while setting up or running a Bluetooth LE byte link.
library;

/// A Bluetooth LE link could not be set up or the far end violated the protocol.
final class BleLinkException implements Exception {
  const BleLinkException(this.message);

  /// One-line description of what went wrong.
  final String message;

  @override
  String toString() => 'BleLinkException: $message';
}
