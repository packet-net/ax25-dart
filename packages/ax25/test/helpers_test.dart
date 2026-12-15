import 'package:ax25/ax25.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('nextHop selects destination when there are no digipeaters', () {
    final frame = decodeFrame(hex('8e 72 a8 9c a8 40 e2 8e 72 84 a0 a2 40 61 10 f0'));
    expect(frame.nextHop, Callsign('G9TNT', 1));
  });

  test('nextHop selects the first unrepeated digipeater when a later one is also clear', () {
    final frame = Ax25Frame.ui(
      destination: Callsign('M0LTE'),
      source: Callsign('G7XYZ'),
      digipeaters: <Callsign>[
        Callsign('DIGI1', 1),
        Callsign('DIGI2', 2),
        Callsign('DIGI3', 3),
      ],
    );
    expect(frame.nextHop, Callsign('DIGI1', 1));
    final bytes = frame.toBytes();
    bytes[20] |= 0x80;
    expect(decodeFrame(bytes).nextHop, Callsign('DIGI2', 2));
  });

  test('nextHop skips digipeaters whose H bit is already set', () {
    final wire = <int>[
      ...addressSlot('M0LTE', 0, bit7: true, extension: false),
      ...addressSlot('G7XYZ', 7, bit7: false, extension: false),
      ...addressSlot('DIGI1', 1, bit7: false, extension: false),
      ...addressSlot('DIGI2', 2, bit7: true, extension: false),
      ...addressSlot('DIGI3', 3, bit7: true, extension: true),
      0x3f,
    ];
    final frame = decodeFrame(wire);
    expect(frame.digipeaters, [
      Ax25Digipeater(Callsign('DIGI1', 1)),
      Ax25Digipeater(Callsign('DIGI2', 2), hasBeenRepeated: true),
      Ax25Digipeater(Callsign('DIGI3', 3), hasBeenRepeated: true),
    ]);
    expect(frame.nextHop, Callsign('DIGI1', 1));
  });
}
