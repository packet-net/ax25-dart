import 'dart:typed_data';

import 'errors.dart';

/// Copy [input] to a [Uint8List], rejecting values outside 0 to 255 with a
/// typed decode error rather than letting a later index or mask hide them.
Uint8List checkedOctets(List<int> input) {
  final out = Uint8List(input.length);
  for (var i = 0; i < input.length; i++) {
    final value = input[i];
    if (value < 0 || value > 255) {
      throw Ax25DecodeException(
        Ax25DecodeError.invalidOctet,
        'octet $i is $value; expected 0 to 255',
        offset: i,
      );
    }
    out[i] = value;
  }
  return out;
}

/// Copy an information field for encoding, throwing [ArgumentError] for a
/// value outside 0 to 255.
Uint8List encodeOctets(List<int> input, String name) {
  final out = Uint8List(input.length);
  for (var i = 0; i < input.length; i++) {
    final value = input[i];
    if (value < 0 || value > 255) {
      throw ArgumentError.value(value, '$name[$i]', 'must be 0 to 255');
    }
    out[i] = value;
  }
  return out;
}
