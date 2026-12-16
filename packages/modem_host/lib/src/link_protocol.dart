/// Link protocol byte constants.
library;

/// The protocol byte of a datagram, which says what it is so that hosts of
/// different protocols can share a channel.
///
/// The modem does nothing with it but carry it: no filtering. The values are
/// borrowed from AX.25's PID field, with 0x00 added. A host may use any other
/// value.
abstract final class LinkProtocol {
  /// A whole AX.25 frame (AX.25's PID field has no value for this; 0x00 is
  /// added).
  static const int ax25Frame = 0x00;

  /// Internet Protocol (AX.25 PID 0xCC).
  static const int ip = 0xCC;

  /// Address Resolution Protocol (AX.25 PID 0xCD).
  static const int arp = 0xCD;

  /// NET/ROM (AX.25 PID 0xCF).
  static const int netRom = 0xCF;

  /// No layer 3 protocol (AX.25 PID 0xF0).
  static const int noLayer3 = 0xF0;
}
