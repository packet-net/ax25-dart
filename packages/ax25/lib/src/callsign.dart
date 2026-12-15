/// An amateur radio callsign and its Secondary Station Identifier (SSID).
///
/// AX.25 2.2 section 3.12: the callsign is one to six upper-case ASCII letters
/// or digits; the SSID is a four-bit number from 0 to 15.
final class Callsign {
  /// Build a callsign from an upper-case base and an optional SSID.
  ///
  /// Throws [ArgumentError] if [base] is not one to six characters of A-Z and
  /// 0-9, or if [ssid] is outside 0 to 15.
  factory Callsign(String base, [int ssid = 0]) {
    if (!_isValidBase(base)) {
      throw ArgumentError.value(base, 'base', 'must be 1 to 6 characters of A-Z or 0-9');
    }
    if (ssid < 0 || ssid > 15) {
      throw ArgumentError.value(ssid, 'ssid', 'must be 0 to 15');
    }
    return Callsign._(base, ssid);
  }

  const Callsign._(this.base, this.ssid);

  /// Upper-case A-Z and 0-9, one to six characters.
  final String base;

  /// Secondary Station Identifier, 0 to 15.
  final int ssid;

  /// True when this callsign has a non-default SSID.
  bool get hasSsid => ssid != 0;

  /// Parse the text form `BASE` or `BASE-SSID`.
  ///
  /// Throws [FormatException] if [text] is not a valid callsign.
  static Callsign parse(String text) {
    final parsed = tryParse(text);
    if (parsed == null) {
      throw FormatException('Invalid callsign: $text');
    }
    return parsed;
  }

  /// Parse the text form `BASE` or `BASE-SSID`, or return null if invalid.
  ///
  /// The canonical text form omits `-0` and does not use leading zeros, so
  /// `BASE-0` and `BASE-05` are rejected: every accepted text round-trips to
  /// itself through [toString].
  static Callsign? tryParse(String text) {
    final dash = text.indexOf('-');
    String base;
    var ssid = 0;
    if (dash < 0) {
      base = text;
    } else {
      base = text.substring(0, dash);
      final suffix = text.substring(dash + 1);
      if (suffix.isEmpty || suffix.length > 2) return null;
      if (suffix == '0' || (suffix.length > 1 && suffix.codeUnitAt(0) == 0x30)) return null;
      for (var i = 0; i < suffix.length; i++) {
        final code = suffix.codeUnitAt(i);
        if (code < 0x30 || code > 0x39) return null;
      }
      ssid = int.parse(suffix);
      if (ssid > 15) return null;
    }
    if (!_isValidBase(base)) return null;
    return Callsign._(base, ssid);
  }

  static bool _isValidBase(String base) {
    if (base.isEmpty || base.length > 6) return false;
    for (var i = 0; i < base.length; i++) {
      final code = base.codeUnitAt(i);
      final upper = code >= 0x41 && code <= 0x5a;
      final digit = code >= 0x30 && code <= 0x39;
      if (!upper && !digit) return false;
    }
    return true;
  }

  @override
  String toString() => ssid == 0 ? base : '$base-$ssid';

  @override
  bool operator ==(Object other) => other is Callsign && other.base == base && other.ssid == ssid;

  @override
  int get hashCode => Object.hash(base, ssid);
}
