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
final class Ax25Address {
  const Ax25Address(this.callsign, {this.commandResponseBit = false});

  final Callsign callsign;

  /// The C bit in bit 7 of the SSID octet.
  final bool commandResponseBit;

  @override
  bool operator ==(Object other) =>
      other is Ax25Address && other.callsign == callsign && other.commandResponseBit == commandResponseBit;

  @override
  int get hashCode => Object.hash(callsign, commandResponseBit);

  @override
  String toString() => '$callsign${commandResponseBit ? ' C=1' : ' C=0'}';
}

/// A Layer 2 repeater address slot.
///
/// AX.25 2.2 section 3.12.4: the H bit in bit 7 of the SSID octet is set by a
/// repeater after it has repeated the frame.
final class Ax25Digipeater {
  const Ax25Digipeater(this.callsign, {this.hasBeenRepeated = false});

  final Callsign callsign;

  /// The has-been-repeated H bit in bit 7 of the SSID octet.
  final bool hasBeenRepeated;

  @override
  bool operator ==(Object other) =>
      other is Ax25Digipeater && other.callsign == callsign && other.hasBeenRepeated == hasBeenRepeated;

  @override
  int get hashCode => Object.hash(callsign, hasBeenRepeated);

  @override
  String toString() => '$callsign${hasBeenRepeated ? '*' : ''}';
}
