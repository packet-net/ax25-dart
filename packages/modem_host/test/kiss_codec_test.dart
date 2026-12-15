import 'dart:math' as math;

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

void main() {
  group('KissCodec encode', () {
    test('data frame with port nibble and command nibble', () {
      final wire = KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[1, 2, 3]));
      expect(wire, <int>[0xC0, 0x00, 1, 2, 3, 0xC0]);
    });

    test('escapes FEND and FESC in payload', () {
      final wire = KissCodec.encode(
        KissFrame(port: 0, command: KissCommand.data, payload: <int>[0xC0, 0xDB, 0x41]),
      );
      expect(wire, <int>[0xC0, 0x00, 0xDB, 0xDC, 0xDB, 0xDD, 0x41, 0xC0]);
    });

    test('escapes a command byte that collides with FEND or FESC', () {
      // Port 12, command 0 gives command byte 0xC0; matches packet.net KissEncoderTests.
      final fendCommand = KissCodec.encode(KissFrame(port: 12, command: KissCommand.data, payload: <int>[]));
      expect(fendCommand, <int>[0xC0, 0xDB, 0xDC, 0xC0]);

      // Port 13, command 0x0B gives command byte 0xDB.
      final fescCommand = KissCodec.encode(KissFrame(port: 13, command: 0x0B, payload: <int>[]));
      expect(fescCommand, <int>[0xC0, 0xDB, 0xDD, 0xC0]);
    });

    test('multi-drop ACKMODE frame from the G8BPQ example', () {
      // multi-drop-kiss-operation.md: "$C0 $5C $aa $bb <data> $C0".
      final wire = KissCodec.encode(
        KissFrame(port: 5, command: KissCommand.ackMode, payload: <int>[0xAA, 0xBB, 0x41, 0x42]),
      );
      expect(wire, <int>[0xC0, 0x5C, 0xAA, 0xBB, 0x41, 0x42, 0xC0]);
    });

    test('validates port, command and payload byte ranges', () {
      expect(() => KissFrame(port: 16, command: 0, payload: <int>[]), throwsRangeError);
      expect(() => KissFrame(port: -1, command: 0, payload: <int>[]), throwsRangeError);
      expect(() => KissFrame(port: 0, command: 16, payload: <int>[]), throwsRangeError);
      expect(() => KissFrame(port: 0, command: 0, payload: <int>[256]), throwsRangeError);
      expect(() => KissFrame(port: 0, command: 0, payload: <int>[-1]), throwsRangeError);
    });
  });

  group('KissDecoder', () {
    test('decodes every byte value through an escaped round trip', () {
      final payload = List<int>.generate(256, (index) => index);
      final wire = KissCodec.encode(KissFrame(port: 7, command: KissCommand.txDelay, payload: payload));
      final frames = KissDecoder().push(wire);
      expect(frames, hasLength(1));
      expect(frames.single.port, 7);
      expect(frames.single.command, KissCommand.txDelay);
      expect(frames.single.payload.toList(), payload);
    });

    test('reassembles frames split across arbitrary chunks, including escape pairs', () {
      final wire = KissCodec.encode(
        KissFrame(port: 2, command: KissCommand.data, payload: <int>[1, 0xC0, 0xDB, 2, 3]),
      );
      for (final split in <List<int>>[
        <int>[1],
        <int>[2],
        <int>[3],
        <int>[2, 4],
      ]) {
        final decoder = KissDecoder();
        final frames = <KissFrame>[];
        var position = 0;
        var part = 0;
        while (position < wire.length) {
          final size = split[part % split.length];
          final end = math.min(position + size, wire.length);
          frames.addAll(decoder.push(wire.sublist(position, end)));
          position = end;
          part++;
        }
        expect(frames, hasLength(1), reason: 'split $split');
        expect(frames.single.payload.toList(), <int>[1, 0xC0, 0xDB, 2, 3]);
      }
    });

    test('handles a literal recorded byte stream split across chunks', () {
      // Literal wire bytes: FEND port0 data payload AA C0 DB 01 FEND, with
      // leading junk and an escape pair split between chunks.
      final decoder = KissDecoder();
      expect(decoder.push(<int>[0x55, 0x66, 0xC0, 0x00, 0xAA]), isEmpty);
      expect(decoder.push(<int>[0xDB]), isEmpty);
      var frames = decoder.push(<int>[0xDC, 0xDB, 0xDD, 0x01, 0xC0]);
      expect(frames.single.port, 0);
      expect(frames.single.command, KissCommand.data);
      expect(frames.single.payload.toList(), <int>[0xAA, 0xC0, 0xDB, 0x01]);

      // Back-to-back frames sharing a delimiter.
      frames = decoder.push(<int>[0xC0, 0x10, 0x01, 0xC0, 0x51, 0x02, 0xC0]);
      expect(frames, hasLength(2));
      expect(frames[0].port, 1);
      expect(frames[0].command, KissCommand.data);
      expect(frames[0].payload.toList(), <int>[0x01]);
      expect(frames[1].port, 5);
      expect(frames[1].command, KissCommand.txDelay);
      expect(frames[1].payload.toList(), <int>[0x02]);
    });

    test('ignores junk before the first FEND and empty frames between FENDs', () {
      final decoder = KissDecoder();
      expect(decoder.push(<int>[0x01, 0x02, 0x03]), isEmpty);
      expect(decoder.push(<int>[0xC0, 0xC0, 0xC0]), isEmpty);
      final frames = decoder.push(<int>[0x00, 0xAA, 0xC0]);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[0xAA]);
    });

    test('discards a malformed escape pair and continues the frame', () {
      final decoder = KissDecoder();
      final frames = decoder.push(<int>[0xC0, 0x00, 0x41, 0xDB, 0x00, 0x42, 0xC0]);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[0x41, 0x42]);
    });

    test('a FEND clears a pending escape and discards the partial frame', () {
      final decoder = KissDecoder();
      expect(decoder.push(<int>[0xC0, 0x00, 0x41, 0xDB]), isEmpty);
      final frames = decoder.push(<int>[0xC0, 0x00, 0x42, 0xC0]);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[0x42]);

      final oneChunk = KissDecoder().push(<int>[0xC0, 0x00, 0x41, 0xDB, 0xC0, 0x00, 0x42, 0xC0]);
      expect(oneChunk, hasLength(1));
      expect(oneChunk.single.payload.toList(), <int>[0x42]);
    });

    test('maxFrameBytes is inclusive and one more byte drops the frame', () {
      final decoder = KissDecoder(maxFrameBytes: 5);
      final exact = KissCodec.encode(
        KissFrame(port: 0, command: KissCommand.data, payload: <int>[1, 2, 3, 4]),
      );
      final over = KissCodec.encode(
        KissFrame(port: 0, command: KissCommand.data, payload: <int>[1, 2, 3, 4, 5]),
      );
      final next = KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[9]));
      var frames = decoder.push(exact);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[1, 2, 3, 4]);
      expect(decoder.push(over), isEmpty);
      frames = decoder.push(next);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[9]);
    });

    test('drops an oversize frame and resynchronises at the next FEND', () {
      final decoder = KissDecoder(maxFrameBytes: 4);
      final big = KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[1, 2, 3, 4]));
      expect(decoder.push(big), isEmpty);
      final small = KissCodec.encode(KissFrame(port: 0, command: KissCommand.data, payload: <int>[9]));
      final frames = decoder.push(small);
      expect(frames, hasLength(1));
      expect(frames.single.payload.toList(), <int>[9]);
      expect(() => KissDecoder(maxFrameBytes: 0), throwsArgumentError);
    });
  });
}
