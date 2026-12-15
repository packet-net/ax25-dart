import 'package:ax25/ax25.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('XID information field', () {
    test('pins the header and PI constants from section 4.3.3.7 and Figure 4.5', () {
      expect(xidFormatIdentifier, 0x82);
      expect(xidGroupIdentifier, 0x80);
      expect(xidHeaderLength, 4);
      expect(xidPiClassesOfProcedures, 0x02);
      expect(xidPiHdlcOptionalFunctions, 0x03);
      expect(xidPiIFieldLengthTx, 0x05);
      expect(xidPiIFieldLengthRx, 0x06);
      expect(xidPiWindowSizeTx, 0x07);
      expect(xidPiWindowSizeRx, 0x08);
      expect(xidPiAckTimer, 0x09);
      expect(xidPiRetries, 0x0a);
    });

    test('empty parameters encode as FI GI GL=0 and decode back to all absent', () {
      final encoded = encodeXid(const XidParameters());
      expect(toHex(encoded), '82 80 00 00');
      expect(decodeXid(encoded), const XidParameters());
    });

    test('emits parameters in ascending PI order with GL excluding the header', () {
      final bytes = encodeXid(
        const XidParameters(
          classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
          hdlcOptionalFunctions: HdlcOptionalFunctions(),
          iFieldLengthRxBits: 2048,
          windowSizeRx: 32,
          ackTimerMillis: 3000,
          retries: 10,
        ),
      );
      expect(
        toHex(bytes),
        '82 80 00 17 '
        '02 02 00 21 '
        '03 03 02 a8 84 '
        '06 02 08 00 '
        '08 01 20 '
        '09 02 0b b8 '
        '0a 01 0a',
      );
      expect(
          decodeXid(bytes),
          const XidParameters(
            classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
            hdlcOptionalFunctions: HdlcOptionalFunctions(),
            iFieldLengthRxBits: 2048,
            windowSizeRx: 32,
            ackTimerMillis: 3000,
            retries: 10,
          ));

      final onlyWindow = encodeXid(const XidParameters(windowSizeRx: 7));
      expect(toHex(onlyWindow), '82 80 00 03 08 01 07');
      final reordered = encodeXid(
        const XidParameters(
          retries: 5,
          windowSizeRx: 4,
          ackTimerMillis: 3000,
          classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
        ),
      );
      final pis = <int>[];
      var pos = xidHeaderLength;
      while (pos < reordered.length) {
        pis.add(reordered[pos]);
        pos += 2 + reordered[pos + 1];
      }
      expect(pis, [0x02, 0x08, 0x09, 0x0a]);
    });

    test('Classes of Procedures bit layout (Figure 4.5) is high-order octet first', () {
      final half = encodeXid(const XidParameters(classesOfProcedures: ClassesOfProcedures.halfDuplexDefault));
      expect(toHex(half), '82 80 00 04 02 02 00 21');
      final halfField = (half[6] << 8) | half[7];
      expect(halfField, 0x0021);
      expect(halfField & 0x01, 1, reason: 'Balanced-ABM bit 0 is always 1');
      expect(halfField & 0x20, 0x20, reason: 'half duplex bit 5');
      expect(halfField & 0x40, 0, reason: 'full duplex bit 6 clear');

      final full = encodeXid(
        const XidParameters(classesOfProcedures: ClassesOfProcedures.fullDuplex),
      );
      expect(toHex(full), '82 80 00 04 02 02 00 41');
      expect(decodeXid(half).classesOfProcedures, ClassesOfProcedures.halfDuplexDefault);
      expect(decodeXid(full).classesOfProcedures, ClassesOfProcedures.fullDuplex);
    });

    test('HDLC Optional Functions bit layout (Figure 4.5) is high-order octet first', () {
      final defaults = encodeXid(
        const XidParameters(hdlcOptionalFunctions: HdlcOptionalFunctions()),
      );
      expect(toHex(defaults), '82 80 00 05 03 03 02 a8 84');
      final field = (defaults[6] << 16) | (defaults[7] << 8) | defaults[8];
      expect(field, 0x02a884);
      expect(field & (1 << 2), 1 << 2, reason: 'SREJ bit 2');
      expect(field & (1 << 1), 0);
      expect(field & (1 << 7), 1 << 7, reason: 'extended address bit 7');
      expect(field & (1 << 10), 0);
      expect(field & (1 << 11), 1 << 11, reason: 'modulo 128 bit 11');
      expect(field & (1 << 13), 1 << 13, reason: 'TEST bit 13');
      expect(field & (1 << 15), 1 << 15, reason: '16-bit FCS bit 15');
      expect(field & (1 << 17), 1 << 17, reason: 'sync Tx bit 17');

      final other = encodeXid(
        const XidParameters(
          hdlcOptionalFunctions: HdlcOptionalFunctions(
            reject: RejectMode.implicit,
            modulo128: false,
            srejMultiframe: true,
            segmenterReassembler: true,
          ),
        ),
      );
      expect(toHex(other), '82 80 00 05 03 03 62 a4 82');
      final otherDecoded = decodeXid(other).hdlcOptionalFunctions!;
      expect(otherDecoded.reject, RejectMode.implicit);
      expect(otherDecoded.modulo128, isFalse);
      expect(otherDecoded.srejMultiframe, isTrue);
      expect(otherDecoded.segmenterReassembler, isTrue);
    });

    test('selective reject-reject sets both reject bits and round-trips LinBPQ byte-exactly', () {
      final info = hex('82 80 00 05 03 03 22 a4 86');
      final decoded = decodeXid(info);
      expect(decoded.hdlcOptionalFunctions!.reject, RejectMode.selectiveRejectReject);
      expect(decoded.hdlcOptionalFunctions!.modulo128, isFalse);
      expect(decoded.hdlcOptionalFunctions!.srejMultiframe, isTrue);
      expect(toHex(encodeXid(decoded)), toHex(info));

      final direct = encodeXid(
        const XidParameters(
          hdlcOptionalFunctions: HdlcOptionalFunctions(
            reject: RejectMode.selectiveRejectReject,
            modulo128: false,
            srejMultiframe: true,
          ),
        ),
      );
      expect(toHex(direct), toHex(info));
    });

    test('window size reads the whole PV as a multi-octet number and flags values above 127', () {
      final valid = decodeXid(hex('82 80 00 04 08 02 00 05'));
      expect(valid.windowSizeRx, 5);
      expect(valid.rawParameters[8], [0x00, 0x05]);
      expect(valid.invalidParameters, isEmpty);

      final over = decodeXid(hex('82 80 00 04 08 02 01 05'));
      expect(over.windowSizeRx, isNull);
      expect(over.rawParameters[8], [0x01, 0x05]);
      expect(over.invalidParameters, hasLength(1));
      expect(over.invalidParameters.single.pi, 0x08);
      expect(over.invalidParameters.single.rawValue, [0x01, 0x05]);
      expect(over.invalidParameters.single.error, XidParameterError.outOfRange);

      final bit7 = decodeXid(hex('82 80 00 03 08 01 85'));
      expect(bit7.windowSizeRx, isNull);
      expect(bit7.rawParameters[8], [0x85]);
      expect(bit7.invalidParameters, hasLength(1));
      expect(bit7.invalidParameters.single.pi, 0x08);
      expect(bit7.invalidParameters.single.rawValue, [0x85]);
      expect(bit7.invalidParameters.single.error, XidParameterError.outOfRange);
    });

    test('duplicate PI keeps the first occurrence and flags later repeats', () {
      final plZeroRepeat = decodeXid(hex('82 80 00 05 08 01 07 08 00'));
      expect(plZeroRepeat.windowSizeRx, 7);
      expect(plZeroRepeat.rawParameters[8], [0x07]);
      expect(plZeroRepeat.invalidParameters, hasLength(1));
      expect(plZeroRepeat.invalidParameters.single.pi, 0x08);
      expect(plZeroRepeat.invalidParameters.single.rawValue, isEmpty);
      expect(plZeroRepeat.invalidParameters.single.error, XidParameterError.duplicate);

      final valueRepeat = decodeXid(hex('82 80 00 06 08 01 07 08 01 00'));
      expect(valueRepeat.windowSizeRx, 7);
      expect(valueRepeat.rawParameters[8], [0x07]);
      expect(valueRepeat.invalidParameters, hasLength(1));
      expect(valueRepeat.invalidParameters.single.pi, 0x08);
      expect(valueRepeat.invalidParameters.single.rawValue, [0x00]);
      expect(valueRepeat.invalidParameters.single.error, XidParameterError.duplicate);

      final invalidFirst = decodeXid(hex('82 80 00 08 02 02 00 61 02 02 00 21'));
      expect(invalidFirst.classesOfProcedures, isNull);
      expect(invalidFirst.rawParameters[2], [0x00, 0x61]);
      expect(invalidFirst.invalidParameters.map((entry) => entry.error), [
        XidParameterError.illegalDuplex,
        XidParameterError.duplicate,
      ]);
      expect(invalidFirst.invalidParameters.map((entry) => entry.rawValue), [
        [0x00, 0x61],
        [0x00, 0x21],
      ]);
    });

    test('window size 0 is accepted and encoded as a single zero octet', () {
      final info = encodeXid(const XidParameters(windowSizeRx: 0));
      expect(toHex(info), '82 80 00 03 08 01 00');
      expect(decodeXid(info).windowSizeRx, 0);
    });

    test('every decoded parameter keeps its raw PV bytes', () {
      final info = encodeXid(
        const XidParameters(
          classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
          hdlcOptionalFunctions: HdlcOptionalFunctions(),
          iFieldLengthRxBits: 2048,
          windowSizeRx: 32,
          ackTimerMillis: 3000,
          retries: 10,
        ),
      );
      final decoded = decodeXid(info);
      expect(decoded.rawParameters[2], [0x00, 0x21]);
      expect(decoded.rawParameters[3], [0x02, 0xa8, 0x84]);
      expect(decoded.rawParameters[6], [0x08, 0x00]);
      expect(decoded.rawParameters[8], [0x20]);
      expect(decoded.rawParameters[9], [0x0b, 0xb8]);
      expect(decoded.rawParameters[10], [0x0a]);
      expect(decoded.rawValueOf(8), [0x20]);
      expect(decoded.rawValueOf(0x42), isNull);
    });

    test('invalid Classes of Procedures PVs become invalid entries, not guessed values', () {
      final cases = <String, (List<int>, XidParameterError)>{
        'both duplex bits set': ([0x00, 0x61], XidParameterError.illegalDuplex),
        'neither duplex bit set': ([0x00, 0x01], XidParameterError.illegalDuplex),
        'ABM bit clear': ([0x00, 0x20], XidParameterError.requiredBitNotSet),
        'reserved bit set': ([0x00, 0x23], XidParameterError.reservedBitSet),
        'wrong length': ([0x21], XidParameterError.badLength),
      };
      for (final entry in cases.entries) {
        final raw = entry.value.$1;
        final info = <int>[
          0x82,
          0x80,
          0x00,
          2 + raw.length,
          0x02,
          raw.length,
          ...raw,
        ];
        final decoded = decodeXid(info);
        expect(decoded.classesOfProcedures, isNull, reason: entry.key);
        expect(decoded.invalidParameters, hasLength(1), reason: entry.key);
        final invalid = decoded.invalidParameters.single;
        expect(invalid.pi, 0x02, reason: entry.key);
        expect(invalid.rawValue, raw, reason: entry.key);
        expect(invalid.error, entry.value.$2, reason: entry.key);
        expect(decoded.rawParameters[0x02], raw, reason: entry.key);
      }
    });

    test('invalid HDLC Optional Functions PVs become invalid entries and are preserved raw', () {
      final cases = <String, (List<int>, XidParameterError)>{
        'reject bits both clear': ([0x02, 0xa8, 0x80], XidParameterError.illegalRejectMode),
        'modulo bits both clear': ([0x02, 0xa0, 0x84], XidParameterError.illegalModulo),
        'modulo bits both set': ([0x02, 0xac, 0x84], XidParameterError.illegalModulo),
        'reserved bit set': ([0x02, 0xa8, 0x85], XidParameterError.reservedBitSet),
        'required bit clear': ([0x02, 0xa8, 0x04], XidParameterError.requiredBitNotSet),
        'wrong length': ([0x02, 0xa8], XidParameterError.badLength),
      };
      for (final entry in cases.entries) {
        final raw = entry.value.$1;
        final info = <int>[
          0x82,
          0x80,
          0x00,
          2 + raw.length,
          0x03,
          raw.length,
          ...raw,
        ];
        final decoded = decodeXid(info);
        expect(decoded.hdlcOptionalFunctions, isNull, reason: entry.key);
        expect(decoded.invalidParameters, hasLength(1), reason: entry.key);
        final invalid = decoded.invalidParameters.single;
        expect(invalid.pi, 0x03, reason: entry.key);
        expect(invalid.rawValue, raw, reason: entry.key);
        expect(invalid.error, entry.value.$2, reason: entry.key);
        expect(decoded.rawParameters[0x03], raw, reason: entry.key);
      }
    });

    test('Dire Wolf low-order-first HDLC PV is reported invalid with its raw bytes', () {
      // Dire Wolf xid.c sends PI=3 low-order octet first: value 0x02A886 is
      // bytes 86 a8 02 on the wire. Read high-order first it violates the
      // fixed bit-7=1 rule (and has reserved bits set), so it must not be
      // silently interpreted; the raw PV is kept for the link layer.
      final info = hex('82 80 00 05 03 03 86 a8 02');
      final decoded = decodeXid(info);
      expect(decoded.hdlcOptionalFunctions, isNull);
      expect(decoded.invalidParameters, hasLength(1));
      final invalid = decoded.invalidParameters.single;
      expect(invalid.pi, 0x03);
      expect(invalid.rawValue, [0x86, 0xa8, 0x02]);
      expect(invalid.error, XidParameterError.requiredBitNotSet);
      expect(decoded.rawParameters[0x03], [0x86, 0xa8, 0x02]);

      // Both low-order-first Dire Wolf PVs in one information field: neither
      // is interpreted, both keep PI and raw bytes.
      final both = decodeXid(hex('82 80 00 09 02 02 21 00 03 03 86 a8 02'));
      expect(both.classesOfProcedures, isNull);
      expect(both.hdlcOptionalFunctions, isNull);
      expect(both.invalidParameters.map((entry) => entry.pi), [0x02, 0x03]);
      expect(both.invalidParameters.map((entry) => entry.rawValue), [
        [0x21, 0x00],
        [0x86, 0xa8, 0x02],
      ]);
      expect(both.rawParameters[0x02], [0x21, 0x00]);
      expect(both.rawParameters[0x03], [0x86, 0xa8, 0x02]);
    });

    test('one invalid parameter does not discard valid parameters in the same XID', () {
      final info = hex('82 80 00 07 02 02 00 61 08 01 05');
      final decoded = decodeXid(info);
      expect(decoded.classesOfProcedures, isNull);
      expect(decoded.invalidParameters.single.pi, 0x02);
      expect(decoded.windowSizeRx, 5);
      expect(decoded.rawParameters[0x02], [0x00, 0x61]);
      expect(decoded.rawParameters[0x08], [0x05]);
    });

    test('every HDLC Optional Functions combination round-trips', () {
      for (final reject in RejectMode.values) {
        for (final modulo128 in [true, false]) {
          for (final srejMultiframe in [true, false]) {
            for (final segmenter in [true, false]) {
              final parameters = XidParameters(
                hdlcOptionalFunctions: HdlcOptionalFunctions(
                  reject: reject,
                  modulo128: modulo128,
                  srejMultiframe: srejMultiframe,
                  segmenterReassembler: segmenter,
                ),
              );
              final decoded = decodeXid(encodeXid(parameters));
              expect(decoded, parameters);
            }
          }
        }
      }
    });

    test('numeric and window parameters round-trip at their boundaries', () {
      for (final n1 in [0, 1, 255, 256, 1024, 2048, 0x010000]) {
        final decoded = decodeXid(encodeXid(XidParameters(iFieldLengthRxBits: n1)));
        expect(decoded.iFieldLengthRxBits, n1);
        expect(decoded.iFieldLengthRxOctets, n1 ~/ 8);
      }
      for (final window in [0, 1, 2, 127]) {
        expect(decodeXid(encodeXid(XidParameters(windowSizeRx: window))).windowSizeRx, window);
      }
      for (final timer in [0, 1, 255, 256, 3000, 4096]) {
        expect(decodeXid(encodeXid(XidParameters(ackTimerMillis: timer))).ackTimerMillis, timer);
      }
      for (final retries in [0, 1, 3, 255, 256]) {
        expect(decodeXid(encodeXid(XidParameters(retries: retries))).retries, retries);
      }

      expect(toHex(encodeXid(const XidParameters(retries: 0))), '82 80 00 03 0a 01 00');
      expect(toHex(encodeXid(const XidParameters(retries: 255))), '82 80 00 03 0a 01 ff');
      expect(toHex(encodeXid(const XidParameters(retries: 256))), '82 80 00 04 0a 02 01 00');
      expect(toHex(encodeXid(const XidParameters(ackTimerMillis: 4096))), '82 80 00 04 09 02 10 00');
    });

    test('spec Figure 4.6 parameters encode high-order octet first and round-trip', () {
      // Figure 4.6's printed PVs are 22 00 for Classes of Procedures and
      // 82 A8 22 for HDLC Optional Functions, and its ABM bit is off by one
      // from the Figure 4.5 table. Section 3.8 says "high-order octet first";
      // this package follows that wording and the Figure 4.5 bit map, giving
      // 00 21 and 22 A8 82.
      const parameters = XidParameters(
        classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
        hdlcOptionalFunctions: HdlcOptionalFunctions(
          reject: RejectMode.implicit,
          modulo128: true,
          srejMultiframe: true,
        ),
        iFieldLengthRxBits: 1024,
        windowSizeRx: 2,
        ackTimerMillis: 4096,
        retries: 3,
      );
      final encoded = encodeXid(parameters);
      expect(
        toHex(encoded),
        '82 80 00 17 '
        '02 02 00 21 '
        '03 03 22 a8 82 '
        '06 02 04 00 '
        '08 01 02 '
        '09 02 10 00 '
        '0a 01 03',
      );
      expect(decodeXid(encoded), parameters);
    });

    test('decodes the real LinBPQ XID information field from the capture', () {
      final info = hex(
        '82 80 00 10 02 02 00 21 03 03 22 a4 86 06 02 08 00 08 01 07',
      );
      final parameters = decodeXid(info);
      expect(parameters.classesOfProcedures!.halfDuplex, isTrue);
      expect(parameters.hdlcOptionalFunctions!.reject, RejectMode.selectiveRejectReject);
      expect(parameters.hdlcOptionalFunctions!.modulo128, isFalse);
      expect(parameters.hdlcOptionalFunctions!.srejMultiframe, isTrue);
      expect(parameters.hdlcOptionalFunctions!.segmenterReassembler, isFalse);
      expect(parameters.iFieldLengthRxBits, 2048);
      expect(parameters.windowSizeRx, 7);
      expect(parameters.ackTimerMillis, isNull);
      expect(parameters.retries, isNull);
      expect(parameters.invalidParameters, isEmpty);
      expect(parameters.rawParameters[2], [0x00, 0x21]);
      expect(parameters.rawParameters[3], [0x22, 0xa4, 0x86]);
      expect(parameters.rawParameters[6], [0x08, 0x00]);
      expect(parameters.rawParameters[8], [0x07]);
      expect(toHex(encodeXid(parameters)), toHex(info), reason: 'LinBPQ XID re-encodes byte-exactly');
    });

    test('skips unrecognised and ISO-only PI values, and treats PL=0 as absent', () {
      expect(
        decodeXid(hex('82 80 00 07 42 02 de ad 08 01 05')).windowSizeRx,
        5,
      );
      expect(
        decodeXid(hex('82 80 00 0a 05 02 08 00 07 01 10 08 01 05')).windowSizeRx,
        5,
      );
      final plZero = decodeXid(hex('82 80 00 02 08 00'));
      expect(plZero.windowSizeRx, isNull);
      expect(plZero.rawParameters.containsKey(8), isTrue);
      expect(plZero.rawParameters[8], isEmpty);
      expect(plZero.rawValueOf(8), isEmpty);
      expect(plZero.invalidParameters, isEmpty);
      expect(decodeXid(hex('82 80 00 02 42 00')).rawParameters, isEmpty);
    });

    test('rejects malformed XID input with typed errors and no other error', () {
      for (final short in [
        <int>[],
        [0x82],
        [0x82, 0x80],
        [0x82, 0x80, 0x00]
      ]) {
        expect(
          () => decodeXid(short),
          throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidHeaderTruncated)),
        );
      }
      expect(
        () => decodeXid([0x81, 0x80, 0x00, 0x00]),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidBadFormatIdentifier),
        ),
      );
      expect(
        () => decodeXid([0x82, 0x81, 0x00, 0x00]),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidBadGroupIdentifier),
        ),
      );
      expect(
        () => decodeXid(hex('82 80 00 08 08 01 05')),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidGroupLengthOverrun),
        ),
      );
      expect(
        () => decodeXid(hex('82 80 00 04 08 01 05 09')),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidTruncatedParameter),
        ),
      );
      expect(
        () => decodeXid(hex('82 80 00 03 09 03 10')),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidTruncatedParameter),
        ),
      );
      expect(
        () => decodeXid(hex('82 80 00 00 00')),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidTrailingOctets),
        ),
      );
      expect(
        () => decodeXid([...encodeXid(const XidParameters(retries: 3)), 0x00]),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.xidTrailingOctets),
        ),
      );
      expect(
        () => decodeXid([300]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidOctet)),
      );

      final valid = encodeXid(
        const XidParameters(
          classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
          hdlcOptionalFunctions: HdlcOptionalFunctions(),
          iFieldLengthRxBits: 2048,
          windowSizeRx: 32,
          ackTimerMillis: 3000,
          retries: 10,
        ),
      );
      for (var cut = 0; cut < valid.length; cut++) {
        final truncated = valid.sublist(0, cut);
        expect(
          () => decodeXid(truncated),
          throwsA(isA<Ax25DecodeException>()),
          reason: 'cut $cut of ${valid.length}',
        );
      }
      expect(decodeXid(valid), isA<XidParameters>());
    });

    test('rejects invalid encode inputs with ArgumentError', () {
      expect(() => encodeXid(const XidParameters(iFieldLengthRxBits: -1)), throwsArgumentError);
      expect(() => encodeXid(const XidParameters(ackTimerMillis: -1)), throwsArgumentError);
      expect(() => encodeXid(const XidParameters(retries: -1)), throwsArgumentError);
      expect(() => encodeXid(const XidParameters(windowSizeRx: 128)), throwsArgumentError);
      expect(() => encodeXid(const XidParameters(windowSizeRx: -1)), throwsArgumentError);
    });

    test('XID info field round-trips through an XID frame', () {
      final destination = Callsign('M0LTE');
      final source = Callsign('G7XYZ', 7);
      final info = encodeXid(const XidParameters(
        classesOfProcedures: ClassesOfProcedures.halfDuplexDefault,
        hdlcOptionalFunctions: HdlcOptionalFunctions(),
        iFieldLengthRxBits: 2048,
        windowSizeRx: 32,
        ackTimerMillis: 3000,
        retries: 10,
      ));
      final frame = Ax25Frame.xid(
        destination: destination,
        source: source,
        info: info,
        isCommand: true,
        pollFinal: true,
      );
      final decodedFrame = decodeFrame(frame.toBytes());
      expect(decodedFrame.type, Ax25FrameType.xid);
      expect(decodedFrame.info, info);
      expect(decodeXid(decodedFrame.info), decodeXid(info));
    });
  });
}
