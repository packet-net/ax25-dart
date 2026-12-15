import 'package:ax25/ax25.dart';
import 'package:test/test.dart';

void main() {
  group('Callsign', () {
    test('parses base and SSID', () {
      final bare = Callsign.parse('M0LTE');
      expect(bare.base, 'M0LTE');
      expect(bare.ssid, 0);
      expect(bare.hasSsid, isFalse);
      expect(bare.toString(), 'M0LTE');

      final withSsid = Callsign.parse('GB7RDG-15');
      expect(withSsid.base, 'GB7RDG');
      expect(withSsid.ssid, 15);
      expect(withSsid.hasSsid, isTrue);
      expect(withSsid.toString(), 'GB7RDG-15');

      expect(Callsign.parse('M0LTE-0'), Callsign('M0LTE'));
      expect(Callsign('A').toString(), 'A');
      expect(Callsign('123456', 9).toString(), '123456-9');
    });

    test('rejects invalid text forms', () {
      for (final text in [
        '',
        'M0LTE-16',
        'M0LTE-',
        'M0LTE--1',
        'M0LTE-1-2',
        'm0lte',
        'M0LTE!',
        'TOOLONG',
        'M0LTE-1x',
        ' M0LTE',
        'M0LTE ',
        'M0_LTE',
      ]) {
        expect(Callsign.tryParse(text), isNull, reason: text);
        expect(() => Callsign.parse(text), throwsFormatException, reason: text);
      }
    });

    test('constructor rejects invalid base and SSID', () {
      expect(() => Callsign(''), throwsArgumentError);
      expect(() => Callsign('ABCDEFG'), throwsArgumentError);
      expect(() => Callsign('ab'), throwsArgumentError);
      expect(() => Callsign('A_1'), throwsArgumentError);
      expect(() => Callsign('M0LTE', -1), throwsArgumentError);
      expect(() => Callsign('M0LTE', 16), throwsArgumentError);
    });

    test('value equality and hash', () {
      expect(Callsign('M0LTE', 2), Callsign.parse('M0LTE-2'));
      expect(Callsign('M0LTE', 2).hashCode, Callsign.parse('M0LTE-2').hashCode);
      expect(Callsign('M0LTE', 2), isNot(Callsign('M0LTE', 3)));
    });
  });
}
