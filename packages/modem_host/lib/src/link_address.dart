/// Link addresses: opaque byte strings the host chooses and the modem only
/// compares.
library;

/// A link address, as the host gives it: 1 to 32 opaque bytes that are
/// compared and never interpreted, or an address known only by its CRC-32
/// key.
///
/// For AX.25 the bytes are the callsign and SSID in whatever form the host
/// likes. Equality between byte addresses is byte equality. The bytes are
/// copied in, so a value never changes after construction.
///
/// On the air an address travels as its [key], a CRC-32 over the bytes. A
/// host that learned an address only from a received burst has the key alone;
/// [LinkAddress.fromKey] makes a key-only address that [PacketModem.send] and
/// [PacketModem.cancelAddress] accept in place of the full address. Addresses
/// with the same key are one station to every modem: a key-only address
/// reaches the station first sent to by its full address, and events carry
/// the first address the host gave. A key-only address is equal only to
/// another key-only address with the same key, not to the byte address with
/// bytes hashing to that key.
final class LinkAddress {
  /// The most bytes an address has.
  static const int maxBytes = 32;

  final List<int> _bytes;
  final bool _everyone;
  final bool _keyOnly;
  final int _key;

  /// Makes an address from a copy of [bytes].
  ///
  /// Throws [ArgumentError] when there are no bytes, more than [maxBytes], or
  /// a value outside 0 to 255.
  factory LinkAddress(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw ArgumentError.value(bytes.length, 'bytes', 'A link address is 1 to $maxBytes bytes.');
    }
    final copy = List<int>.unmodifiable(bytes);
    for (final value in copy) {
      if (value < 0 || value > 255) {
        throw ArgumentError.value(value, 'bytes', 'Link address bytes are 0 to 255.');
      }
    }
    return LinkAddress._(copy, false, false, keyOf(copy));
  }

  const LinkAddress._(this._bytes, this._everyone, this._keyOnly, this._key);

  /// An address known only by its [key].
  ///
  /// Throws [ArgumentError] when [key] is outside 0 to 0xFFFFFFFF.
  factory LinkAddress.fromKey(int key) {
    if (key < 0 || key > 0xFFFFFFFF) {
      throw ArgumentError.value(key, 'key', 'A link key is 0 to 0xFFFFFFFF.');
    }
    return LinkAddress._(const <int>[], false, true, key);
  }

  /// The reserved address of everyone.
  ///
  /// A datagram sent to it goes out as a burst for every station. It is not
  /// equal to any address made from bytes or a key, and it is not a valid
  /// `from` address.
  static const LinkAddress everyone = LinkAddress._(<int>[], true, false, 0);

  /// Makes an address from the ASCII bytes of [text].
  ///
  /// Throws [ArgumentError] for a code unit above 0x7F or for an empty or
  /// over-long address.
  static LinkAddress fromAscii(String text) {
    for (final unit in text.codeUnits) {
      if (unit > 0x7F) {
        throw ArgumentError.value(text, 'text', 'A link address from ASCII contains only bytes 0 to 127.');
      }
    }
    return LinkAddress(text.codeUnits);
  }

  /// True for [everyone].
  bool get isEveryone => _everyone;

  /// True for an address made by [LinkAddress.fromKey].
  bool get isKeyOnly => _keyOnly;

  /// The address's bytes, unmodifiable and empty for [everyone] or a key-only
  /// address.
  List<int> get bytes => _bytes;

  /// The key the address travels as on the air: the payload's own CRC-32
  /// (polynomial 0x04C11DB7, started at all ones, most significant bit first,
  /// nothing reflected or inverted) run over the address's bytes, each byte
  /// most significant bit first. Sent most significant byte first.
  ///
  /// Throws [StateError] for [everyone], which has no key.
  int get key {
    if (_everyone) {
      throw StateError('Everyone has no key.');
    }
    return _key;
  }

  /// The key of an address made of [bytes], without making the address.
  ///
  /// Same algorithm as [key]. Throws [ArgumentError] for a byte outside 0 to
  /// 255.
  static int keyOf(List<int> bytes) {
    var reg = 0xFFFFFFFF;
    for (final byte in bytes) {
      if (byte < 0 || byte > 255) {
        throw ArgumentError.value(byte, 'bytes', 'Link address bytes are 0 to 255.');
      }
      for (var bit = 7; bit >= 0; bit--) {
        final input = (byte >> bit) & 1;
        final top = (reg >> 31) & 1;
        reg = (reg << 1) & 0xFFFFFFFF;
        if ((top ^ input) != 0) {
          reg = (reg ^ 0x04C11DB7) & 0xFFFFFFFF;
        }
      }
    }
    return reg & 0xFFFFFFFF;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! LinkAddress) {
      return false;
    }
    if (_everyone != other._everyone) {
      return false;
    }
    if (_everyone) {
      return true;
    }
    if (_keyOnly != other._keyOnly) {
      return false;
    }
    if (_keyOnly) {
      return _key == other._key;
    }
    if (_bytes.length != other._bytes.length) {
      return false;
    }
    for (var i = 0; i < _bytes.length; i++) {
      if (_bytes[i] != other._bytes[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode {
    if (_everyone) {
      return 0x1e0e;
    }
    if (_keyOnly) {
      return ((0x6b37 * 31) + _key) & 0x3fffffff;
    }
    var hash = 17;
    for (final value in _bytes) {
      hash = ((hash * 31) + value) & 0x3fffffff;
    }
    return hash;
  }

  /// The bytes in hex, `key` and the key in hex, or `everyone`.
  @override
  String toString() {
    if (_everyone) {
      return 'everyone';
    }
    if (_keyOnly) {
      return 'key ${_key.toRadixString(16).padLeft(8, '0').toUpperCase()}';
    }
    return _bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join();
  }
}
