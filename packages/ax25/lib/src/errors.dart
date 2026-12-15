/// Reasons a frame or XID information field was rejected by the decoder.
enum Ax25DecodeError {
  /// The input is shorter than a frame or header must be.
  truncatedFrame,

  /// An address slot was cut short.
  truncatedAddress,

  /// An octet in the input was outside 0 to 255.
  invalidOctet,

  /// An address octet decoded to a character outside A-Z, 0-9 and space.
  invalidCallsignCharacter,

  /// An address had a non-space character after its space padding.
  callsignCharacterAfterSpace,

  /// An address had no callsign characters at all.
  emptyCallsign,

  /// Bit 0 of a callsign octet was set; it must be 0 because callsign
  /// characters are shifted left by one bit (section 3.12).
  callsignExtensionBitSet,

  /// The destination address had its end-of-address E bit set.
  destinationExtensionBitSet,

  /// The address chain continued after eight digipeaters.
  tooManyDigipeaters,

  /// The address field ended before the control octet.
  missingControl,

  /// An extended I or S frame had no second control octet.
  truncatedControl,

  /// The control octet is not one of the defined frame types, or an extended
  /// S-frame control octet carried non-zero reserved bits.
  invalidControlField,

  /// An I or UI frame had no PID octet.
  missingPid,

  /// A frame type that does not carry an information field had trailing bytes.
  infoNotPermitted,

  /// An FRMR information field was not 3 octets in modulo 8 or 5 octets in
  /// modulo 128.
  invalidFrmrInfoLength,

  /// An XID information field was shorter than FI, GI and GL.
  xidHeaderTruncated,

  /// The XID Format Identifier was not 0x82.
  xidBadFormatIdentifier,

  /// The XID Group Identifier was not 0x80.
  xidBadGroupIdentifier,

  /// The XID Group Length claimed more bytes than the information field had.
  xidGroupLengthOverrun,

  /// The XID information field had bytes after the parameter field named by
  /// Group Length.
  xidTrailingOctets,

  /// An XID parameter had no PL octet or its PV ran past the parameter field.
  xidTruncatedParameter,
}

/// Typed error raised for malformed AX.25 input.
///
/// Decoding throws this and nothing else; callers can switch on [error] to
/// tell a truncated frame from a bad address or a malformed XID field.
final class Ax25DecodeException implements Exception {
  const Ax25DecodeException(this.error, this.message, {this.offset});

  final Ax25DecodeError error;
  final String message;

  /// Octet offset in the input where the problem was found, when known.
  final int? offset;

  @override
  String toString() {
    final where = offset == null ? '' : ' at octet $offset';
    return 'Ax25DecodeException(${error.name}$where): $message';
  }
}
