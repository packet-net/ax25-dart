import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:test/test.dart';

import 'support.dart';

final _m0lte = Callsign('M0LTE');
final _g7xyz = Callsign('G7XYZ', 7);

void main() {
  group('frame round-trip in modulo 8 and modulo 128', () {
    test('every defined frame type round-trips', () {
      final frames = <Ax25Frame>[
        Ax25Frame.i(
          destination: _m0lte,
          source: _g7xyz,
          nr: 3,
          ns: 5,
          info: [0xde, 0xad, 0xbe, 0xef],
          pid: Ax25Pid.noLayer3,
          pollFinal: true,
        ),
        Ax25Frame.rr(
          destination: _m0lte,
          source: _g7xyz,
          nr: 5,
          isCommand: true,
          pollFinal: true,
        ),
        Ax25Frame.rnr(
          destination: _m0lte,
          source: _g7xyz,
          nr: 2,
          isCommand: false,
          pollFinal: false,
        ),
        Ax25Frame.rej(
          destination: _m0lte,
          source: _g7xyz,
          nr: 6,
          isCommand: true,
          pollFinal: false,
        ),
        Ax25Frame.srej(
          destination: _m0lte,
          source: _g7xyz,
          nr: 4,
          isCommand: false,
          pollFinal: true,
        ),
        Ax25Frame.sabm(destination: _m0lte, source: _g7xyz),
        Ax25Frame.sabme(destination: _m0lte, source: _g7xyz, pollFinal: false),
        Ax25Frame.disc(destination: _m0lte, source: _g7xyz),
        Ax25Frame.dm(destination: _m0lte, source: _g7xyz),
        Ax25Frame.ua(destination: _m0lte, source: _g7xyz),
        Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [0x01, 0x02, 0x03]),
        Ax25Frame.ui(
          destination: _m0lte,
          source: _g7xyz,
          info: [0x41, 0x42],
          pid: Ax25Pid.netRom,
          pollFinal: true,
        ),
        Ax25Frame.xid(
          destination: _m0lte,
          source: _g7xyz,
          info: [0x82, 0x80, 0x00, 0x00],
          isCommand: true,
          pollFinal: true,
        ),
        Ax25Frame.test(
          destination: _m0lte,
          source: _g7xyz,
          info: [0x21, 0x22],
          isCommand: false,
          pollFinal: false,
        ),
      ];

      expect(frames.map((frame) => frame.type).toSet(), Ax25FrameType.values.toSet());

      for (final frame in frames) {
        final wire = frame.toBytes();
        final decoded = decodeFrame(wire, extended: frame.extended);
        expect(decoded, frame, reason: frame.type.mnemonic);
        expect(toHex(decoded.toBytes()), toHex(wire), reason: frame.type.mnemonic);
      }
    });

    test('modulo 128 carries 7-bit N(S), N(R) and P/F on I and S frames', () {
      for (var ns = 0; ns < 128; ns++) {
        final nr = 127 - ns;
        final pollFinal = ns.isOdd;
        final frame = Ax25Frame.i(
          destination: _m0lte,
          source: _g7xyz,
          nr: nr,
          ns: ns,
          info: [ns],
          pollFinal: pollFinal,
          extended: true,
        );
        final wire = frame.toBytes();
        expect(wire[14], (ns << 1) & 0xff, reason: 'octet 0 carries N(S)');
        expect(wire[15], (nr << 1) | (pollFinal ? 1 : 0), reason: 'octet 1 carries N(R) and P');
        expect(wire.length, 14 + 2 + 1 + 1);

        final decoded = decodeFrame(wire, extended: true);
        expect(decoded.type, Ax25FrameType.i);
        expect(decoded.ns, ns);
        expect(decoded.nr, nr);
        expect(decoded.pollFinal, pollFinal);
        expect(decoded.pid, Ax25Pid.noLayer3);
        expect(decoded.info, [ns]);
        expect(decoded.extended, isTrue);
      }
    });

    test('modulo 128 S frames put the base in octet 0 and N(R)/P-F in octet 1', () {
      const bases = {
        Ax25FrameType.rr: 0x01,
        Ax25FrameType.rnr: 0x05,
        Ax25FrameType.rej: 0x09,
        Ax25FrameType.srej: 0x0d,
      };
      for (final entry in bases.entries) {
        final frame = switch (entry.key) {
          Ax25FrameType.rr => Ax25Frame.rr(
              destination: _m0lte,
              source: _g7xyz,
              nr: 100,
              isCommand: false,
              pollFinal: true,
              extended: true,
            ),
          Ax25FrameType.rnr => Ax25Frame.rnr(
              destination: _m0lte,
              source: _g7xyz,
              nr: 100,
              isCommand: false,
              pollFinal: true,
              extended: true,
            ),
          Ax25FrameType.rej => Ax25Frame.rej(
              destination: _m0lte,
              source: _g7xyz,
              nr: 100,
              isCommand: false,
              pollFinal: true,
              extended: true,
            ),
          _ => Ax25Frame.srej(
              destination: _m0lte,
              source: _g7xyz,
              nr: 100,
              isCommand: false,
              pollFinal: true,
              extended: true,
            ),
        };
        final wire = frame.toBytes();
        expect(wire[14], entry.value);
        expect(wire[15], (100 << 1) | 1);
        expect(wire.length, 16);
        final decoded = decodeFrame(wire, extended: true);
        expect(decoded.type, entry.key);
        expect(decoded.nr, 100);
        expect(decoded.pollFinal, isTrue);
        expect(decoded.info, isEmpty);
      }
    });

    test('U frames keep one control octet when decoded as modulo 128', () {
      final frame = Ax25Frame.sabme(destination: _m0lte, source: _g7xyz);
      final wire = frame.toBytes();
      expect(wire.length, 15);
      final decoded = decodeFrame(wire, extended: true);
      expect(decoded.type, Ax25FrameType.sabme);
      expect(decoded.extended, isFalse);
      expect(decoded, frame);
    });

    test('extended I frame read at modulo 8 misframes, as expected from the control width', () {
      final frame = Ax25Frame.i(
        destination: _m0lte,
        source: _g7xyz,
        nr: 9,
        ns: 70,
        info: [0xaa],
        pollFinal: true,
        extended: true,
      );
      final wire = frame.toBytes();
      final wrong = decodeFrame(wire);
      expect(wrong.extended, isFalse);
      expect(wrong.pid, 0x13, reason: 'second control octet is read as the PID');
      expect(wrong.ns, isNot(70));
      final right = decodeFrame(wire, extended: true);
      expect(right.ns, 70);
      expect(right.nr, 9);
      expect(right.pollFinal, isTrue);
    });
  });

  group('control fields pinned to the spec', () {
    test('modulo 8 control octets', () {
      expect(
        Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 3, ns: 5, pollFinal: true).toBytes()[14],
        0x7a,
      );
      expect(
        Ax25Frame.rr(
          destination: _m0lte,
          source: _g7xyz,
          nr: 5,
          isCommand: false,
          pollFinal: true,
        ).toBytes()[14],
        0xb1,
      );
      expect(
        Ax25Frame.rej(destination: _m0lte, source: _g7xyz, nr: 3, isCommand: false, pollFinal: true).toBytes()[14],
        0x79,
      );
      expect(
        Ax25Frame.srej(destination: _m0lte, source: _g7xyz, nr: 3, isCommand: false, pollFinal: true).toBytes()[14],
        0x7d,
      );
    });

    test('unnumbered control octets', () {
      final cases = <Ax25Frame, int>{
        Ax25Frame.sabm(destination: _m0lte, source: _g7xyz): 0x3f,
        Ax25Frame.sabme(destination: _m0lte, source: _g7xyz): 0x7f,
        Ax25Frame.disc(destination: _m0lte, source: _g7xyz): 0x53,
        Ax25Frame.ua(destination: _m0lte, source: _g7xyz): 0x73,
        Ax25Frame.dm(destination: _m0lte, source: _g7xyz): 0x0f,
        Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3]): 0x87,
        Ax25Frame.ui(destination: _m0lte, source: _g7xyz): 0x03,
        Ax25Frame.ui(destination: _m0lte, source: _g7xyz, pollFinal: true): 0x13,
        Ax25Frame.xid(destination: _m0lte, source: _g7xyz, info: [], isCommand: true, pollFinal: true): 0xbf,
        Ax25Frame.test(destination: _m0lte, source: _g7xyz, isCommand: true, pollFinal: true): 0xf3,
      };
      for (final entry in cases.entries) {
        expect(entry.key.toBytes()[14], entry.value, reason: entry.key.type.mnemonic);
        expect(decodeFrame(entry.key.toBytes()).type, entry.key.type);
      }
    });

    test('frameTypeOf maps control octets and rejects undefined unnumbered modifiers', () {
      expect(frameTypeOf(0x00), Ax25FrameType.i);
      expect(frameTypeOf(0xfe), Ax25FrameType.i);
      expect(frameTypeOf(0x01), Ax25FrameType.rr);
      expect(frameTypeOf(0xb1), Ax25FrameType.rr);
      expect(frameTypeOf(0x05), Ax25FrameType.rnr);
      expect(frameTypeOf(0x11), Ax25FrameType.rr, reason: 'S subtype ignores bit 4');
      expect(frameTypeOf(0x09), Ax25FrameType.rej);
      expect(frameTypeOf(0x0d), Ax25FrameType.srej);
      expect(frameTypeOf(0x03), Ax25FrameType.ui);
      expect(frameTypeOf(0x13), Ax25FrameType.ui);
      expect(frameTypeOf(0x2f), Ax25FrameType.sabm);
      expect(frameTypeOf(0x3f), Ax25FrameType.sabm);
      expect(frameTypeOf(0x6f), Ax25FrameType.sabme);
      expect(frameTypeOf(0x43), Ax25FrameType.disc);
      expect(frameTypeOf(0x63), Ax25FrameType.ua);
      expect(frameTypeOf(0x0f), Ax25FrameType.dm);
      expect(frameTypeOf(0x87), Ax25FrameType.frmr);
      expect(frameTypeOf(0xaf), Ax25FrameType.xid);
      expect(frameTypeOf(0xbf), Ax25FrameType.xid);
      expect(frameTypeOf(0xe3), Ax25FrameType.test);
      expect(frameTypeOf(0x07), isNull);
      expect(frameTypeOf(0xff), isNull);
      expect(frameTypeOf(-1), isNull);
      expect(frameTypeOf(256), isNull);
    });
  });

  group('addresses and command/response bits', () {
    test('command and response C-bit encodings', () {
      final command = Ax25Frame.sabm(destination: _m0lte, source: _g7xyz);
      expect(command.isCommand, isTrue);
      expect(command.isResponse, isFalse);
      expect(command.isPreviousVersion, isFalse);
      expect(command.destination.commandResponseBit, isTrue);
      expect(command.source.commandResponseBit, isFalse);

      final response = Ax25Frame.ua(destination: _m0lte, source: _g7xyz);
      expect(response.isCommand, isFalse);
      expect(response.isResponse, isTrue);
      expect(response.isPreviousVersion, isFalse);
      expect(response.destination.commandResponseBit, isFalse);
      expect(response.source.commandResponseBit, isTrue);
    });

    test('isPreviousVersion recognises the v1 C-bit patterns 00 and 11', () {
      final command = Ax25Frame.ui(destination: _m0lte, source: _g7xyz);
      final bothZero = Uint8List.fromList(command.toBytes())..[6] &= 0x7f;
      final zeroFrame = decodeFrame(bothZero);
      expect(zeroFrame.isPreviousVersion, isTrue);
      expect(zeroFrame.isCommand, isFalse);
      expect(zeroFrame.isResponse, isFalse);

      final bothOne = Uint8List.fromList(command.toBytes())..[13] |= 0x80;
      final oneFrame = decodeFrame(bothOne);
      expect(oneFrame.isPreviousVersion, isTrue);
      expect(oneFrame.isCommand, isFalse);
      expect(oneFrame.isResponse, isFalse);
    });

    test('reserved SSID bits are exposed on decode and preserved on re-encode', () {
      final frame = Ax25Frame.ui(
        destination: _m0lte,
        source: _g7xyz,
        digipeaters: [Callsign('DIGI1', 1)],
      );
      final wire = frame.toBytes();
      expect((wire[6] >> 5) & 0x03, 3, reason: 'new destination defaults to R=11');
      expect((wire[13] >> 5) & 0x03, 3, reason: 'new source defaults to R=11');
      expect((wire[20] >> 5) & 0x03, 3, reason: 'new digipeater defaults to R=11');

      wire[6] = (wire[6] & ~0x60) | (0 << 5);
      wire[13] = (wire[13] & ~0x60) | (1 << 5);
      wire[20] = (wire[20] & ~0x60) | (2 << 5);
      final decoded = decodeFrame(wire);
      expect(decoded.destination.reservedBits, 0);
      expect(decoded.source.reservedBits, 1);
      expect(decoded.digipeaters.single.reservedBits, 2);
      expect(toHex(decoded.toBytes()), toHex(wire));

      expect(() => Ax25Address(_m0lte, reservedBits: 4), throwsArgumentError);
      expect(() => Ax25Digipeater(_m0lte, reservedBits: -1), throwsArgumentError);
    });

    test('rejects a callsign octet with bit 0 set', () {
      final base = Ax25Frame.ui(destination: _m0lte, source: _g7xyz).toBytes();
      for (var i = 0; i < 6; i++) {
        final mutated = Uint8List.fromList(base)..[i] |= 0x01;
        expect(
          () => decodeFrame(mutated),
          throwsA(
            isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.callsignExtensionBitSet),
          ),
          reason: 'destination octet $i',
        );
      }
      final sourceBit0 = Uint8List.fromList(base)..[7] |= 0x01;
      expect(
        () => decodeFrame(sourceBit0),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.callsignExtensionBitSet),
        ),
      );
      final digipeaterBase = Ax25Frame.ui(
        destination: _m0lte,
        source: _g7xyz,
        digipeaters: [Callsign('DIGI', 0)],
      ).toBytes();
      final digipeaterBit0 = Uint8List.fromList(digipeaterBase)..[14] |= 0x01;
      expect(
        () => decodeFrame(digipeaterBit0),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.callsignExtensionBitSet),
        ),
      );
    });

    test('digipeaters are padded with spaces and the E bit lands on the last slot only', () {
      final frame = Ax25Frame.ui(
        destination: Callsign('APRS'),
        source: Callsign('M0LTE', 9),
        digipeaters: [Callsign('WIDE1', 1), Callsign('WIDE2', 2)],
      );
      final wire = frame.toBytes();
      expect(wire.sublist(0, 7), hex('82 a0 a4 a6 40 40 e0'));
      expect(wire[13], 0x72, reason: 'M0LTE-9 SSID octet, C=0, E=0 because digipeaters follow');
      expect(wire[20], 0x62, reason: 'WIDE1-1 SSID octet, H=0 and E=0');
      expect(wire[27], 0x65, reason: 'WIDE2-2 SSID octet, H=0 and E=1');

      final decoded = decodeFrame(wire);
      expect(decoded.digipeaters, [
        Ax25Digipeater(Callsign('WIDE1', 1)),
        Ax25Digipeater(Callsign('WIDE2', 2)),
      ]);
      expect(decoded, frame);
    });

    test('eight digipeaters are accepted and nine are rejected', () {
      final eight = [for (var i = 0; i < 8; i++) Callsign('D$i')];
      final frame = Ax25Frame.ui(destination: _m0lte, source: _g7xyz, digipeaters: eight);
      expect(frame.digipeaters, hasLength(8));
      final decoded = decodeFrame(frame.toBytes());
      expect(decoded.digipeaters.map((d) => d.callsign), eight);

      final nine = [for (var i = 0; i < 9; i++) Callsign('D$i')];
      expect(() => Ax25Frame.ui(destination: _m0lte, source: _g7xyz, digipeaters: nine), throwsArgumentError);
    });

    test('rejects malformed address chains with typed errors', () {
      final base = Ax25Frame.ui(destination: _m0lte, source: _g7xyz).toBytes();

      final badDestE = Uint8List.fromList(base)..[6] |= 0x01;
      expect(
        () => decodeFrame(badDestE),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.destinationExtensionBitSet)),
      );

      final shortDest = Ax25Frame.ui(destination: Callsign('M0'), source: _g7xyz).toBytes();
      final badPadding = Uint8List.fromList(shortDest)..[3] = ('A'.codeUnitAt(0) << 1);
      expect(
        () => decodeFrame(badPadding),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.callsignCharacterAfterSpace),
        ),
      );

      final badChar = Uint8List.fromList(base)..[0] = ('a'.codeUnitAt(0) << 1);
      expect(
        () => decodeFrame(badChar),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidCallsignCharacter),
        ),
      );

      final empty = Uint8List.fromList(base);
      for (var i = 0; i < 6; i++) {
        empty[i] = 0x40;
      }
      expect(
        () => decodeFrame(empty),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.emptyCallsign)),
      );

      final truncated = Uint8List.fromList([
        ...addressSlot('M0LTE', 0, bit7: true, extension: false),
        ...addressSlot('G7XYZ', 7, bit7: false, extension: false),
        0x40,
        0x40,
        0x40,
        0x03,
        0xf0,
      ]);
      expect(
        () => decodeFrame(truncated),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.truncatedAddress)),
      );

      final tooMany = <int>[
        ...addressSlot('M0LTE', 0, bit7: true, extension: false),
        ...addressSlot('G7XYZ', 7, bit7: false, extension: false),
      ];
      for (var i = 0; i < 9; i++) {
        tooMany.addAll(addressSlot('D$i', 0, bit7: false, extension: i == 8));
      }
      tooMany.addAll([0x03, 0xf0]);
      expect(
        () => decodeFrame(tooMany),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.tooManyDigipeaters)),
      );
    });
  });

  group('PID handling', () {
    test('PID constants match section 3.4 Figure 3.2', () {
      expect(Ax25Pid.noLayer3, 0xf0);
      expect(Ax25Pid.netRom, 0xcf);
      expect(Ax25Pid.segmented, 0x08);
      expect(Ax25Pid.x25Plp, 0x01);
      expect(Ax25Pid.compressedTcpIp, 0x06);
      expect(Ax25Pid.uncompressedTcpIp, 0x07);
      expect(Ax25Pid.texnet, 0xc3);
      expect(Ax25Pid.linkQuality, 0xc4);
      expect(Ax25Pid.appletalk, 0xca);
      expect(Ax25Pid.appletalkArp, 0xcb);
      expect(Ax25Pid.ip, 0xcc);
      expect(Ax25Pid.arp, 0xcd);
      expect(Ax25Pid.flexnet, 0xce);
      expect(Ax25Pid.escape, 0xff);
      expect(Ax25Pid.name(Ax25Pid.noLayer3), 'no layer 3');
      expect(Ax25Pid.name(Ax25Pid.netRom), 'NET/ROM');
      expect(Ax25Pid.name(0x42), '0x42');
    });

    test('I and UI carry a PID; other frame types do not', () {
      final iFrame = Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 0, ns: 0, pid: 0xcf, info: [1]);
      final uiFrame = Ax25Frame.ui(destination: _m0lte, source: _g7xyz, pid: 0x08, info: [2]);
      expect(decodeFrame(iFrame.toBytes()).pid, 0xcf);
      expect(decodeFrame(uiFrame.toBytes()).pid, 0x08);

      final sabm = Ax25Frame.sabm(destination: _m0lte, source: _g7xyz);
      final wire = sabm.toBytes();
      expect(decodeFrame(wire).pid, isNull);
      expect(
        () => decodeFrame([...wire, 0x00]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.infoNotPermitted)),
      );

      for (final frame in [
        Ax25Frame.rr(destination: _m0lte, source: _g7xyz, nr: 0, isCommand: true),
        Ax25Frame.sabme(destination: _m0lte, source: _g7xyz),
        Ax25Frame.disc(destination: _m0lte, source: _g7xyz),
        Ax25Frame.ua(destination: _m0lte, source: _g7xyz),
        Ax25Frame.dm(destination: _m0lte, source: _g7xyz),
      ]) {
        final bytes = [...frame.toBytes(), 0x00];
        expect(
          () => decodeFrame(bytes),
          throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.infoNotPermitted)),
          reason: frame.type.mnemonic,
        );
      }
    });

    test('FRMR, XID and TEST carry an information field and no PID', () {
      for (final frame in [
        Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3]),
        Ax25Frame.xid(destination: _m0lte, source: _g7xyz, info: [4, 5], isCommand: true),
        Ax25Frame.test(destination: _m0lte, source: _g7xyz, info: [6, 7], isCommand: false),
      ]) {
        final decoded = decodeFrame(frame.toBytes());
        expect(decoded.pid, isNull);
        expect(decoded.info, frame.info);
        expect(decoded, frame);
      }
    });

    test('FRMR information field is 3 octets in modulo 8 and 5 in modulo 128', () {
      final mod8 = Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3]);
      expect(decodeFrame(mod8.toBytes()).info, [1, 2, 3]);
      final mod128 = Ax25Frame.frmr(
        destination: _m0lte,
        source: _g7xyz,
        info: [1, 2, 3, 4, 5],
        extended: true,
      );
      expect(decodeFrame(mod128.toBytes(), extended: true).info, [1, 2, 3, 4, 5]);

      expect(
        () => decodeFrame(mod128.toBytes()),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidFrmrInfoLength),
        ),
      );
      expect(
        () => decodeFrame(mod8.toBytes(), extended: true),
        throwsA(
          isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidFrmrInfoLength),
        ),
      );
      expect(
        () => Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2]),
        throwsArgumentError,
      );
      expect(
        () => Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3, 4]),
        throwsArgumentError,
      );
      expect(
        () => Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3], extended: true),
        throwsArgumentError,
      );
      expect(
        () => Ax25Frame.frmr(destination: _m0lte, source: _g7xyz, info: [1, 2, 3, 4, 5]),
        throwsArgumentError,
      );

      final address = mod8.toBytes().sublist(0, 14);
      for (final length in [0, 2, 4, 6]) {
        final bytes = [...address, 0x87, ...List<int>.filled(length, 0)];
        expect(
          () => decodeFrame(bytes),
          throwsA(isA<Ax25DecodeException>()),
          reason: 'FRMR length $length in modulo 8',
        );
        expect(
          () => decodeFrame(bytes, extended: true),
          throwsA(isA<Ax25DecodeException>()),
          reason: 'FRMR length $length in modulo 128',
        );
      }

      final destination = Ax25Address(_m0lte, commandResponseBit: false);
      final source = Ax25Address(_g7xyz, commandResponseBit: true);
      for (final info in [
        <int>[],
        [1],
        [1, 2],
        [1, 2, 3, 4],
        [1, 2, 3, 4, 5, 6],
      ]) {
        expect(
          () => UnnumberedFrame(
            destination: destination,
            source: source,
            type: Ax25FrameType.frmr,
            pollFinal: false,
            info: info,
          ),
          throwsArgumentError,
          reason: 'UnnumberedFrame FRMR info length ${info.length}',
        );
      }
      expect(
        UnnumberedFrame(
          destination: destination,
          source: source,
          type: Ax25FrameType.frmr,
          pollFinal: false,
          info: [1, 2, 3],
        ).info,
        [1, 2, 3],
      );
      expect(
        UnnumberedFrame(
          destination: destination,
          source: source,
          type: Ax25FrameType.frmr,
          pollFinal: false,
          info: [1, 2, 3, 4, 5],
        ).info,
        [1, 2, 3, 4, 5],
      );
    });

    test('decode rejects missing PID, unknown control and malformed extended S control', () {
      final addrOnly = [
        ...addressSlot('M0LTE', 0, bit7: true, extension: false),
        ...addressSlot('G7XYZ', 7, bit7: false, extension: true),
      ];
      expect(
        () => decodeFrame([...addrOnly, 0x03]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.missingPid)),
      );
      expect(
        () => decodeFrame([...addrOnly, 0x00]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.missingPid)),
      );
      expect(
        () => decodeFrame([...addrOnly, 0x07]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidControlField)),
      );
      expect(
        () => decodeFrame([...addrOnly, 0x11, 0x00], extended: true),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidControlField)),
      );
      expect(
        () => decodeFrame([...addrOnly, 0x00], extended: true),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.truncatedControl)),
      );
      expect(
        () => decodeFrame(addrOnly),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.truncatedFrame)),
      );
      final withDigi = [
        ...addressSlot('M0LTE', 0, bit7: true, extension: false),
        ...addressSlot('G7XYZ', 7, bit7: false, extension: false),
        ...addressSlot('DIGI', 0, bit7: false, extension: true),
      ];
      expect(
        () => decodeFrame(withDigi),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.missingControl)),
      );
      expect(
        () => decodeFrame([300]),
        throwsA(isA<Ax25DecodeException>().having((e) => e.error, 'error', Ax25DecodeError.invalidOctet)),
      );
    });
  });

  group('helpers', () {
    test('nextHop follows the first digipeater whose H bit is clear', () {
      final frame = Ax25Frame.ui(
        destination: _m0lte,
        source: _g7xyz,
        digipeaters: [Callsign('DIGI1', 1), Callsign('DIGI2', 2), Callsign('DIGI3', 3)],
      );
      expect(frame.nextHop, Callsign('DIGI1', 1));

      final wire = frame.toBytes();
      wire[14 + 6] |= 0x80;
      expect(decodeFrame(wire).nextHop, Callsign('DIGI2', 2));

      wire[21 + 6] |= 0x80;
      expect(decodeFrame(wire).nextHop, Callsign('DIGI3', 3));

      wire[28 + 6] |= 0x80;
      expect(decodeFrame(wire).nextHop, _m0lte);

      final direct = Ax25Frame.ui(destination: _m0lte, source: _g7xyz);
      expect(direct.nextHop, _m0lte);
    });

    test('reversePath reverses repeated digipeaters with H clear', () {
      final frame = Ax25Frame.ui(
        destination: _m0lte,
        source: _g7xyz,
        digipeaters: [Callsign('DIGI1', 1), Callsign('DIGI2', 2), Callsign('DIGI3', 3)],
      );
      final wire = frame.toBytes();
      for (final offset in [20, 27, 34]) {
        wire[offset] |= 0x80;
      }
      final received = decodeFrame(wire);
      expect(received.digipeaters.every((digipeater) => digipeater.hasBeenRepeated), isTrue);
      expect(received.reversePath, [
        Callsign('DIGI3', 3),
        Callsign('DIGI2', 2),
        Callsign('DIGI1', 1),
      ]);
      expect(received.reverseDigipeaters, [
        Ax25Digipeater(Callsign('DIGI3', 3)),
        Ax25Digipeater(Callsign('DIGI2', 2)),
        Ax25Digipeater(Callsign('DIGI1', 1)),
      ]);
      expect(received.reverseDigipeaters.every((digipeater) => !digipeater.hasBeenRepeated), isTrue);

      final reply = Ax25Frame.ui(
        destination: received.source.callsign,
        source: received.destination.callsign,
        digipeaters: received.reversePath,
      );
      final replyDecoded = decodeFrame(reply.toBytes());
      expect(replyDecoded.digipeaters, [
        Ax25Digipeater(Callsign('DIGI3', 3)),
        Ax25Digipeater(Callsign('DIGI2', 2)),
        Ax25Digipeater(Callsign('DIGI1', 1)),
      ]);
      expect(replyDecoded.digipeaters.every((digipeater) => !digipeater.hasBeenRepeated), isTrue);
      expect(Ax25Frame.sabm(destination: _m0lte, source: _g7xyz).reversePath, isEmpty);
    });

    test('isExpeditedResponse is true for response RR, RNR, REJ, SREJ, UA and DM only', () {
      final expedited = <Ax25Frame>[
        for (final frame in [
          Ax25Frame.rr(destination: _m0lte, source: _g7xyz, nr: 1, isCommand: false),
          Ax25Frame.rnr(destination: _m0lte, source: _g7xyz, nr: 2, isCommand: false),
          Ax25Frame.rej(destination: _m0lte, source: _g7xyz, nr: 3, isCommand: false),
          Ax25Frame.srej(destination: _m0lte, source: _g7xyz, nr: 4, isCommand: false),
          Ax25Frame.ua(destination: _m0lte, source: _g7xyz),
          Ax25Frame.dm(destination: _m0lte, source: _g7xyz),
        ])
          frame,
      ];
      for (final frame in expedited) {
        expect(frame.isExpeditedResponse, isTrue, reason: frame.type.mnemonic);
      }

      final notExpedited = <Ax25Frame>[
        Ax25Frame.rr(destination: _m0lte, source: _g7xyz, nr: 1, isCommand: true),
        Ax25Frame.rnr(destination: _m0lte, source: _g7xyz, nr: 2, isCommand: true),
        Ax25Frame.rej(destination: _m0lte, source: _g7xyz, nr: 3, isCommand: true),
        Ax25Frame.srej(destination: _m0lte, source: _g7xyz, nr: 4, isCommand: true),
        Ax25Frame.ui(destination: _m0lte, source: _g7xyz, isCommand: false),
        Ax25Frame.test(destination: _m0lte, source: _g7xyz, isCommand: false),
        Ax25Frame.xid(destination: _m0lte, source: _g7xyz, info: [], isCommand: false),
        Ax25Frame.sabm(destination: _m0lte, source: _g7xyz),
        Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 0, ns: 0),
      ];
      for (final frame in notExpedited) {
        expect(frame.isExpeditedResponse, isFalse, reason: frame.type.mnemonic);
      }
    });
  });

  group('known vectors', () {
    test('spec section 3.12.1 Figure 3.4: N7LEM to NJ7P I frame', () {
      final bytes = hex('9c 94 6e a0 40 40 e0 9c 6e 98 8a 9a 40 61 3e f0');
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.i);
      expect(frame.destination.callsign, Callsign('NJ7P'));
      expect(frame.source.callsign, Callsign('N7LEM'));
      expect(frame.digipeaters, isEmpty);
      expect(frame.isCommand, isTrue);
      expect(frame.nr, 1);
      expect(frame.ns, 7);
      expect(frame.pollFinal, isTrue);
      expect(frame.pid, Ax25Pid.noLayer3);
      expect(frame.info, isEmpty);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('spec section 3.12.4 Figure 3.8: repeated digipeater N7OO-1', () {
      final bytes = hex('9c 94 6e a0 40 40 e0 9c 6e 98 8a 9a 40 60 9c 6e 9e 9e 40 40 e3 3e f0');
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.i);
      expect(frame.digipeaters, [Ax25Digipeater(Callsign('N7OO', 1), hasBeenRepeated: true)]);
      expect(frame.nextHop, Callsign('NJ7P'));
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ 6.0.25.41 capture: UI NET/ROM NODES broadcast', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64/radio-capture.txt line 2,
      // 2026-10-11T22:53:30.010Z RX: transmitted by LinBPQ into the emulator.
      final bytes = hex(
        '9c 9e 88 8a a6 40 e0 8e 72 84 a0 a2 40 61 03 cf ff 42 50 51 4e 4f 44 '
        '8e 72 a8 9c a8 40 02 54 4e 45 54 20 20 8e 72 a8 9c a8 40 62 c0',
      );
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.ui);
      expect(frame.destination.callsign, Callsign('NODES'));
      expect(frame.source.callsign, Callsign('G9BPQ'));
      expect(frame.isCommand, isTrue);
      expect(frame.pollFinal, isFalse);
      expect(frame.pid, Ax25Pid.netRom);
      expect(frame.info.sublist(0, 6), [0xff, 0x42, 0x50, 0x51, 0x4e, 0x4f]);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ 6.0.25.41 capture: SABM to G9TNT-1', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64/radio-capture.txt line 3,
      // 2026-10-11T22:53:36.692Z RX.
      final bytes = hex('8e 72 a8 9c a8 40 e2 8e 72 84 a0 a2 40 61 3f');
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.sabm);
      expect(frame.destination.callsign, Callsign('G9TNT', 1));
      expect(frame.source.callsign, Callsign('G9BPQ'));
      expect(frame.isCommand, isTrue);
      expect(frame.pollFinal, isTrue);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ capture: RR response is an expedited response', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64/radio-capture.txt line 10,
      // 2026-10-11T22:53:53.021Z RX.
      final bytes = hex('8e 72 a8 9c a8 40 62 8e 72 82 84 86 40 e1 21');
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.rr);
      expect(frame.destination.callsign, Callsign('G9TNT', 1));
      expect(frame.source.callsign, Callsign('G9ABC'));
      expect(frame.isResponse, isTrue);
      expect(frame.nr, 1);
      expect(frame.pollFinal, isFalse);
      expect(frame.isExpeditedResponse, isTrue);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ capture: modulo 8 I frame with NET/ROM PID', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64/radio-capture.txt line 17,
      // 2026-10-11T22:54:04.712Z RX.
      final bytes = hex(
        '8e 72 a8 9c a8 40 e2 8e 72 84 a0 a2 40 61 10 cf 8e 72 84 a0 a2 40 60 '
        '8e 72 a8 9c a8 40 02 19 01 20 00 00 01 04 8e 72 82 84 86 40 60 '
        '8e 72 84 a0 a2 40 60 3c 00',
      );
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.i);
      expect(frame.destination.callsign, Callsign('G9TNT', 1));
      expect(frame.source.callsign, Callsign('G9BPQ'));
      expect(frame.isCommand, isTrue);
      expect(frame.nr, 0);
      expect(frame.ns, 0);
      expect(frame.pollFinal, isTrue);
      expect(frame.pid, Ax25Pid.netRom);
      expect(frame.info.length, 37);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ capture: UI ID beacon', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64/radio-capture.txt line 38,
      // 2026-10-11T22:54:31.124Z RX.
      final bytes = hex('92 88 40 40 40 40 e0 8e 72 84 a0 a2 40 65 03 f0');
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.ui);
      expect(frame.destination.callsign, Callsign('ID'));
      expect(frame.source.callsign, Callsign('G9BPQ', 2));
      expect(frame.pollFinal, isFalse);
      expect(frame.pid, Ax25Pid.noLayer3);
      expect(frame.info, isEmpty);
      expect(toHex(frame.toBytes()), toHex(bytes));
    });

    test('LinBPQ capture: XID command carries negotiate parameters', () {
      // tnc2-emu/evidence/linbpq-6.0.25.41-amd64-without-nov22/radio-capture.txt
      // line 3, 2026-10-11T22:56:48.705Z RX.
      final bytes = hex(
        '8e 72 a8 9c a8 40 e2 8e 72 84 a0 a2 40 61 bf 82 80 00 10 02 02 00 21 '
        '03 03 22 a4 86 06 02 08 00 08 01 07',
      );
      final frame = decodeFrame(bytes);
      expect(frame.type, Ax25FrameType.xid);
      expect(frame.destination.callsign, Callsign('G9TNT', 1));
      expect(frame.source.callsign, Callsign('G9BPQ'));
      expect(frame.isCommand, isTrue);
      expect(frame.pollFinal, isTrue);
      expect(frame.pid, isNull);
      expect(toHex(frame.toBytes()), toHex(bytes));

      final parameters = decodeXid(frame.info);
      expect(parameters.classesOfProcedures, ClassesOfProcedures.halfDuplexDefault);
      expect(parameters.hdlcOptionalFunctions?.reject, RejectMode.selectiveRejectReject);
      expect(parameters.hdlcOptionalFunctions?.modulo128, isFalse);
      expect(parameters.hdlcOptionalFunctions?.srejMultiframe, isTrue);
      expect(parameters.hdlcOptionalFunctions?.segmenterReassembler, isFalse);
      expect(parameters.iFieldLengthRxBits, 2048);
      expect(parameters.iFieldLengthRxOctets, 256);
      expect(parameters.windowSizeRx, 7);
      expect(parameters.ackTimerMillis, isNull);
      expect(parameters.retries, isNull);
      expect(toHex(encodeXid(parameters)), toHex(frame.info));
    });

    test('Dire Wolf gen_packets fixture frames (decoded from the committed WAV)', () {
      // packet-net/pdn-soundmodem tests/Packet.SoundModem.Tests/Fixtures/
      // direwolf-afsk1200-4frames.wav, generated by Dire Wolf 1.8.1
      // gen_packets -r 12000 from its built-in WB2OSZ-15>TEST messages.
      // Bytes below are the HDLC frames demodulated from that WAV, FCS removed.
      final first = hex(
        'a8 8a a6 a8 40 40 e0 ae 84 64 9e a6 b4 ff 03 f0 2c 54 68 65 20 71 75 '
        '69 63 6b 20 62 72 6f 77 6e 20 66 6f 78 20 6a 75 6d 70 73 20 6f 76 65 '
        '72 20 74 68 65 20 6c 61 7a 79 20 64 6f 67 21 20 20 31 20 6f 66 20 34',
      );
      final fourth = hex(
        'a8 8a a6 a8 40 40 e0 ae 84 64 9e a6 b4 ff 03 f0 2c 54 68 65 20 71 75 '
        '69 63 6b 20 62 72 6f 77 6e 20 66 6f 78 20 6a 75 6d 70 73 20 6f 76 65 '
        '72 20 74 68 65 20 6c 61 7a 79 20 64 6f 67 21 20 20 34 20 6f 66 20 34',
      );
      for (final entry in [(first, '1 of 4'), (fourth, '4 of 4')]) {
        final frame = decodeFrame(entry.$1);
        expect(frame.type, Ax25FrameType.ui);
        expect(frame.destination.callsign, Callsign('TEST'));
        expect(frame.source.callsign, Callsign('WB2OSZ', 15));
        expect(frame.isCommand, isFalse, reason: 'Dire Wolf sets both C bits');
        expect(frame.isResponse, isFalse);
        expect(frame.isPreviousVersion, isTrue);
        expect(frame.pollFinal, isFalse);
        expect(frame.pid, Ax25Pid.noLayer3);
        expect(String.fromCharCodes(frame.info), ',The quick brown fox jumps over the lazy dog!  ${entry.$2}');
        expect(toHex(frame.toBytes()), toHex(entry.$1));
      }
    });
  });

  group('decoder robustness', () {
    test('every truncation rejects with Ax25DecodeException and no other error', () {
      final frames = <(Uint8List, bool)>[
        (Ax25Frame.sabm(destination: _m0lte, source: _g7xyz).toBytes(), false),
        (Ax25Frame.ui(destination: _m0lte, source: _g7xyz).toBytes(), false),
        (Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 1, ns: 2).toBytes(), false),
        (Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 100, ns: 70, extended: true).toBytes(), true),
        (Ax25Frame.rr(destination: _m0lte, source: _g7xyz, nr: 100, isCommand: false, extended: true).toBytes(), true),
      ];
      for (final (full, extended) in frames) {
        for (var cut = 0; cut < full.length; cut++) {
          final truncated = full.sublist(0, cut);
          expect(
            () => decodeFrame(truncated, extended: extended),
            throwsA(isA<Ax25DecodeException>()),
            reason: 'cut $cut of ${full.length}',
          );
        }
      }
    });

    test('single-octet mutations either decode cleanly or throw Ax25DecodeException', () {
      final bases = <(Uint8List, bool)>[
        (Ax25Frame.sabm(destination: _m0lte, source: _g7xyz).toBytes(), false),
        (
          Ax25Frame.ui(destination: _m0lte, source: _g7xyz, info: [1, 2], digipeaters: [Callsign('D1')]).toBytes(),
          false
        ),
        (Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 3, ns: 5, info: [0xaa]).toBytes(), false),
        (
          Ax25Frame.i(destination: _m0lte, source: _g7xyz, nr: 100, ns: 70, info: [0xaa], extended: true).toBytes(),
          true
        ),
        (Ax25Frame.rr(destination: _m0lte, source: _g7xyz, nr: 100, isCommand: false, extended: true).toBytes(), true),
        (Ax25Frame.xid(destination: _m0lte, source: _g7xyz, info: [0x82], isCommand: true).toBytes(), false),
      ];
      for (final (base, extended) in bases) {
        for (var position = 0; position < base.length; position++) {
          for (var value = 0; value < 256; value++) {
            final mutated = Uint8List.fromList(base);
            mutated[position] = value;
            try {
              final decoded = decodeFrame(mutated, extended: extended);
              expect(decoded.toBytes(), isA<Uint8List>());
            } catch (error) {
              expect(error, isA<Ax25DecodeException>());
            }
          }
        }
      }
    });
  });
}
