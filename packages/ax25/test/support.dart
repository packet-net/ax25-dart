import 'dart:typed_data';

Uint8List hex(String text) {
  final parts = text.trim().split(RegExp(r'\s+'));
  return Uint8List.fromList([for (final part in parts) int.parse(part, radix: 16)]);
}

String toHex(List<int> bytes) => bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join(' ');

Uint8List addressSlot(
  String base,
  int ssid, {
  required bool bit7,
  required bool extension,
}) {
  final out = Uint8List(7);
  final padded = base.padRight(6, ' ');
  for (var i = 0; i < 6; i++) {
    out[i] = (padded.codeUnitAt(i) << 1) & 0xff;
  }
  out[6] = (bit7 ? 0x80 : 0) | 0x60 | ((ssid & 0x0f) << 1) | (extension ? 1 : 0);
  return out;
}
