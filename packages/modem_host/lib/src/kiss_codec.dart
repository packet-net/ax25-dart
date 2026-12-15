/// KISS framing codec: FEND/FESC transparency, port nibble, commands.
library;

import 'dart:typed_data';

/// KISS framing constants from the 1987 KISS TNC protocol (K3MC/KA9Q,
/// ax25spec `doc/kiss-tnc-protocol.md`, sections 2 and 3): FEND 0xC0,
/// FESC 0xDB, TFEND 0xDC, TFESC 0xDD.
const int kissFend = 0xC0;
const int kissFesc = 0xDB;
const int kissTfend = 0xDC;
const int kissTfesc = 0xDD;

/// KISS command codes, the low nibble of the command byte.
///
/// The high nibble of the command byte is the port number (0 to 15) in
/// `kiss-tnc-protocol.md` section 4 and `multi-drop-kiss-operation.md`.
abstract final class KissCommand {
  /// Data frame to transmit or received.
  static const int data = 0x00;

  /// Set TXDELAY, in 10 ms units.
  static const int txDelay = 0x01;

  /// Set persistence, 0 to 255.
  static const int persistence = 0x02;

  /// Set slot time, in 10 ms units.
  static const int slotTime = 0x03;

  /// Set TX tail, in 10 ms units.
  static const int txTail = 0x04;

  /// Set full duplex, 0 half, non-zero full.
  static const int fullDuplex = 0x05;

  /// Set hardware, TNC specific.
  static const int setHardware = 0x06;

  /// G8BPQ ACKMODE data frame.
  ///
  /// From `multi-drop-kiss-operation.md`, "Acknowledgment Mode": the host
  /// sends `FEND (port<<4)|0x0C idHi idLo data FEND`; the TNC does not
  /// transmit the two id bytes, and echoes
  /// `FEND (port<<4)|0x0C idHi idLo FEND` once the frame has been sent.
  static const int ackMode = 0x0C;
}

/// One decoded KISS frame: port, command and payload.
final class KissFrame {
  /// Makes a frame, copying and checking the payload bytes.
  factory KissFrame({required int port, required int command, required List<int> payload}) {
    RangeError.checkValueInInterval(port, 0, 15, 'port');
    RangeError.checkValueInInterval(command, 0, 15, 'command');
    final copy = Uint8List(payload.length);
    for (var i = 0; i < payload.length; i++) {
      final value = payload[i];
      RangeError.checkValueInInterval(value, 0, 255, 'payload');
      copy[i] = value;
    }
    return KissFrame._(port, command, copy);
  }

  KissFrame._(this.port, this.command, this.payload);

  /// The port nibble, 0 to 15 (upper nibble of the command byte).
  final int port;

  /// The command nibble, 0 to 15 (lower nibble of the command byte).
  final int command;

  /// The payload bytes, copied.
  final Uint8List payload;

  @override
  String toString() => 'KissFrame(port: $port, command: ${command.toRadixString(16)}, bytes: ${payload.length})';
}

/// Encodes and decodes KISS byte streams.
abstract final class KissCodec {
  /// Encodes one frame with an opening and closing FEND.
  ///
  /// Every byte between the delimiters, the command byte included, is
  /// escaped: FEND (0xC0) becomes FESC TFEND (0xDB 0xDC) and FESC (0xDB)
  /// becomes FESC TFESC (0xDD).
  static Uint8List encode(KissFrame frame) {
    final output = <int>[kissFend];
    _appendEscaped(output, (frame.port << 4) | (frame.command & 0x0F));
    for (final value in frame.payload) {
      _appendEscaped(output, value);
    }
    output.add(kissFend);
    return Uint8List.fromList(output);
  }

  static void _appendEscaped(List<int> output, int value) {
    if (value == kissFend) {
      output
        ..add(kissFesc)
        ..add(kissTfend);
    } else if (value == kissFesc) {
      output
        ..add(kissFesc)
        ..add(kissTfesc);
    } else {
      output.add(value);
    }
  }
}

/// Stateful KISS decoder tolerant of arbitrary chunk boundaries.
///
/// Bytes before the opening FEND are ignored. Back-to-back FEND bytes delimit
/// no empty frame. A frame that exceeds [maxFrameBytes] is dropped and the
/// decoder resynchronises at the next FEND. A malformed escape (FESC followed
/// by anything other than TFEND or TFESC) discards the two bytes and assembly
/// continues. A FEND while an escape is pending drops that partial frame and
/// starts a new frame.
final class KissDecoder {
  KissDecoder({this.maxFrameBytes = defaultMaxFrameBytes}) {
    if (maxFrameBytes < 1) {
      throw ArgumentError.value(maxFrameBytes, 'maxFrameBytes', 'Must be at least 1.');
    }
  }

  /// The default cap on one unescaped frame, command byte included.
  static const int defaultMaxFrameBytes = 8192;

  /// The most unescaped bytes one frame may hold, command byte included.
  final int maxFrameBytes;

  final List<int> _buffer = <int>[];
  bool _inFrame = false;
  bool _escaped = false;
  bool _discarding = false;

  /// Feeds raw bytes and returns every complete frame decoded by this chunk.
  List<KissFrame> push(List<int> bytes) {
    final frames = <KissFrame>[];
    for (final value in bytes) {
      if (value == kissFend) {
        if (_inFrame && !_discarding && !_escaped && _buffer.isNotEmpty) {
          frames.add(_finish());
        }
        _buffer.clear();
        _escaped = false;
        _discarding = false;
        _inFrame = true;
        continue;
      }
      if (!_inFrame || _discarding) {
        continue;
      }
      if (_escaped) {
        _escaped = false;
        if (value == kissTfend) {
          _add(kissFend);
        } else if (value == kissTfesc) {
          _add(kissFesc);
        }
        // Any other byte after FESC is a malformed escape pair: drop both
        // bytes and keep assembling the frame.
        continue;
      }
      if (value == kissFesc) {
        _escaped = true;
        continue;
      }
      _add(value);
    }
    return frames;
  }

  void _add(int value) {
    if (_buffer.length >= maxFrameBytes) {
      _buffer.clear();
      _discarding = true;
      return;
    }
    _buffer.add(value);
  }

  KissFrame _finish() {
    final commandByte = _buffer[0];
    final port = (commandByte >> 4) & 0x0F;
    final command = commandByte & 0x0F;
    final payload = List<int>.generate(_buffer.length - 1, (index) => _buffer[index + 1]);
    return KissFrame(port: port, command: command, payload: payload);
  }
}
