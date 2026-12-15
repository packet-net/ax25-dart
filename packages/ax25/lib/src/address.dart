import 'callsign.dart';

/// Octets in one AX.25 address slot: six callsign octets and the SSID octet.
const int addressLength = 7;

/// Maximum number of Layer 2 repeater slots in an address field
/// (AX.25 2.2 section 3.12.5).
const int maxDigipeaters = 8;

/// A destination or source address slot.
///
/// AX.25 2.2 section 3.12.2 and section 3.12.3: the C bit is stored in bit 7
/// of the SSID octet. On a destination slot it marks a command when set; on a
/// source slot it marks a response when set. A command has destination C=1
/// and source C=0; a response has destination C=0 and source C=1
/// (section 6.1.2). Pre-v2.0 peers may set both bits to the same value.
///
/// Bits 6 and 5 of the SSID octet are the two reserved R bits. Section 3.12.2
/// and section 3.12.3 say they are set to one when not implemented; [reservedBits]
/// therefore defaults to 3 (binary 11) for new frames. A decoded address keeps
/// the received value so re-encoding it reproduces the original bits.
final class Ax25Address {
  factory Ax25Address(
    Callsign callsign, {
    bool commandResponseBit = false,
    int reservedBits = 3,
  }) {
    if (reservedBits < 0 || reservedBits > 3) {
      throw ArgumentError.value(reservedBits, 'reservedBits', 'must be 0 to 3');
    }
    return Ax25Address._(callsign, commandResponseBit, reservedBits);
  }

  const Ax25Address._(this.callsign, this.commandResponseBit, this.reservedBits);

  final Callsign callsign;

  /// The C bit in bit 7 of the SSID octet.
  final bool commandResponseBit;

  /// The two reserved R bits in bits 6 and 5 of the SSID octet, 0 to 3.
  final int reservedBits;

  @override
  bool operator ==(Object other) =>
      other is Ax25Address &&
      other.callsign == callsign &&
      other.commandResponseBit == commandResponseBit &&
      other.reservedBits == reservedBits;

  @override
  int get hashCode => Object.hash(callsign, commandResponseBit, reservedBits);

  @override
  String toString() => '$callsign${commandResponseBit ? ' C=1' : ' C=0'}${reservedBits == 3 ? '' : ' R=$reservedBits'}';
}

/// A Layer 2 repeater address slot.
///
/// AX.25 2.2 section 3.12.4: the H bit in bit 7 of the SSID octet is set by a
/// repeater after it has repeated the frame. Bits 6 and 5 are the reserved R
/// bits; [reservedBits] defaults to 3 (binary 11) for new frames and preserves
/// the received value when decoded.
final class Ax25Digipeater {
  factory Ax25Digipeater(
    Callsign callsign, {
    bool hasBeenRepeated = false,
    int reservedBits = 3,
  }) {
    if (reservedBits < 0 || reservedBits > 3) {
      throw ArgumentError.value(reservedBits, 'reservedBits', 'must be 0 to 3');
    }
    return Ax25Digipeater._(callsign, hasBeenRepeated, reservedBits);
  }

  const Ax25Digipeater._(this.callsign, this.hasBeenRepeated, this.reservedBits);

  final Callsign callsign;

  /// The has-been-repeated H bit in bit 7 of the SSID octet.
  final bool hasBeenRepeated;

  /// The two reserved R bits in bits 6 and 5 of the SSID octet, 0 to 3.
  final int reservedBits;

  @override
  bool operator ==(Object other) =>
      other is Ax25Digipeater &&
      other.callsign == callsign &&
      other.hasBeenRepeated == hasBeenRepeated &&
      other.reservedBits == reservedBits;

  @override
  int get hashCode => Object.hash(callsign, hasBeenRepeated, reservedBits);

  @override
  String toString() => '$callsign${hasBeenRepeated ? '*' : ''}${reservedBits == 3 ? '' : ' R=$reservedBits'}';
}
