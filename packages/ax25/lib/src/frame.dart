import 'dart:typed_data';

import 'address.dart';
import 'bytes.dart';
import 'callsign.dart';
import 'errors.dart';
import 'pid.dart';

/// The frame types defined by AX.25 2.2 section 4.3.
enum Ax25FrameType {
  i('I'),
  rr('RR'),
  rnr('RNR'),
  rej('REJ'),
  srej('SREJ'),
  sabm('SABM'),
  sabme('SABME'),
  disc('DISC'),
  dm('DM'),
  ua('UA'),
  frmr('FRMR'),
  ui('UI'),
  xid('XID'),
  test('TEST');

  const Ax25FrameType(this.mnemonic);

  /// The short name used in frame traces and monitor text.
  final String mnemonic;

  bool get isInformation => this == Ax25FrameType.i;

  bool get isSupervisory =>
      this == Ax25FrameType.rr || this == Ax25FrameType.rnr || this == Ax25FrameType.rej || this == Ax25FrameType.srej;

  bool get isUnnumbered => !isInformation && !isSupervisory;
}

const int _pfBit = 0x10;

const Set<Ax25FrameType> _expeditedResponseTypes = {
  Ax25FrameType.rr,
  Ax25FrameType.rnr,
  Ax25FrameType.rej,
  Ax25FrameType.srej,
  Ax25FrameType.ua,
  Ax25FrameType.dm,
};

/// Classify a first control octet into a frame type.
///
/// Returns null for an undefined unnumbered modifier. The P/F bit and, for
/// unnumbered frames, no other bit affects the answer; for I and S frames the
/// sequence and subtype bits are read per section 4.2.1 and section 4.3.
Ax25FrameType? frameTypeOf(int control) {
  if (control < 0 || control > 255) return null;
  if ((control & 0x01) == 0) return Ax25FrameType.i;
  if ((control & 0x03) == 0x01) {
    return switch (control & 0x0c) {
      0x00 => Ax25FrameType.rr,
      0x04 => Ax25FrameType.rnr,
      0x08 => Ax25FrameType.rej,
      _ => Ax25FrameType.srej,
    };
  }
  return switch (control & 0xef) {
    0x2f => Ax25FrameType.sabm,
    0x6f => Ax25FrameType.sabme,
    0x43 => Ax25FrameType.disc,
    0x63 => Ax25FrameType.ua,
    0x0f => Ax25FrameType.dm,
    0x87 => Ax25FrameType.frmr,
    0xaf => Ax25FrameType.xid,
    0xe3 => Ax25FrameType.test,
    0x03 => Ax25FrameType.ui,
    _ => null,
  };
}

/// One AX.25 frame in the form a KISS TNC delivers it: no opening or closing
/// flags and no FCS.
///
/// Layout per AX.25 2.2 section 3:
/// `[destination 7B] [source 7B] [digipeaters 0..8 x 7B] [control 1 or 2B]`
/// `[PID 0 or 1B] [info 0..N B]`.
sealed class Ax25Frame {
  Ax25Frame({
    required this.destination,
    required this.source,
    List<Ax25Digipeater> digipeaters = const [],
  }) : digipeaters = List<Ax25Digipeater>.unmodifiable(digipeaters) {
    if (digipeaters.length > maxDigipeaters) {
      throw ArgumentError.value(
        digipeaters.length,
        'digipeaters',
        'AX.25 allows at most $maxDigipeaters digipeaters',
      );
    }
  }

  final Ax25Address destination;
  final Ax25Address source;
  final List<Ax25Digipeater> digipeaters;

  Ax25FrameType get type;

  /// True for the P bit of a command or the F bit of a response.
  bool get pollFinal;

  /// N(R), on I and supervisory frames only.
  int? get nr => null;

  /// N(S), on I frames only.
  int? get ns => null;

  /// PID octet, on I and UI frames only.
  int? get pid => null;

  /// Information field bytes; empty when the frame carries none.
  Uint8List get info;

  /// True when an I or S frame has the two-octet modulo-128 control field
  /// (section 4.2.1, Figures 4.1b, 4.2b and 4.3b).
  bool get extended => false;

  /// True if the address C bits mark a command (section 6.1.2):
  /// destination C=1 and source C=0.
  bool get isCommand => destination.commandResponseBit && !source.commandResponseBit;

  /// True if the address C bits mark a response (section 6.1.2):
  /// destination C=0 and source C=1.
  bool get isResponse => !destination.commandResponseBit && source.commandResponseBit;

  /// True if the address C bits use a pre-v2.0 pattern (section 6.1.2,
  /// Figure 6.1): both C bits clear or both C bits set. Such a frame is
  /// neither a command nor a response.
  bool get isPreviousVersion =>
      (!destination.commandResponseBit && !source.commandResponseBit) ||
      (destination.commandResponseBit && source.commandResponseBit);

  /// True if this frame type is expedited on the modem host interface:
  /// RR, RNR, REJ, SREJ, UA or DM regardless of the command/response bit.
  /// Matches pdn-soundmodem `Kiss/Ax25Header.cs` `IsExpedited`.
  bool get isExpedited => _expeditedResponseTypes.contains(type);

  /// True if this is a response frame the link layer should expedite:
  /// RR, RNR, REJ, SREJ, UA or DM carrying response C bits.
  bool get isExpeditedResponse => isResponse && isExpedited;

  /// The next station the frame is for: the destination, or the first
  /// digipeater whose has-been-repeated H bit is clear (section 3.12.5).
  Callsign get nextHop {
    for (final digipeater in digipeaters) {
      if (!digipeater.hasBeenRepeated) return digipeater.callsign;
    }
    return destination.callsign;
  }

  /// Digipeater path for a reply: [digipeaters] reversed with every
  /// has-been-repeated H bit cleared (section 3.12.5). New digipeaters
  /// built from these callsigns start with H=0.
  List<Callsign> get reversePath =>
      List<Callsign>.unmodifiable(digipeaters.reversed.map((digipeater) => digipeater.callsign));

  /// The same reply path as digipeater address slots, each with H clear.
  List<Ax25Digipeater> get reverseDigipeaters => List<Ax25Digipeater>.unmodifiable(
        digipeaters.reversed.map((digipeater) => Ax25Digipeater(digipeater.callsign)),
      );

  /// Total length of [encodeFrame] output for this frame.
  int get encodedLength;

  /// Encode this frame to KISS-form bytes (no flags, no FCS).
  Uint8List toBytes() => encodeFrame(this);

  static InformationFrame i({
    required Callsign destination,
    required Callsign source,
    required int nr,
    required int ns,
    List<int> info = const [],
    int pid = Ax25Pid.noLayer3,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: true);
    return InformationFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      nr: nr,
      ns: ns,
      info: info,
      pid: pid,
      pollFinal: pollFinal,
      extended: extended,
    );
  }

  static SupervisoryFrame rr({
    required Callsign destination,
    required Callsign source,
    required int nr,
    required bool isCommand,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) =>
      _supervisory(
        Ax25FrameType.rr,
        destination: destination,
        source: source,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pollFinal,
        extended: extended,
        digipeaters: digipeaters,
      );

  static SupervisoryFrame rnr({
    required Callsign destination,
    required Callsign source,
    required int nr,
    required bool isCommand,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) =>
      _supervisory(
        Ax25FrameType.rnr,
        destination: destination,
        source: source,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pollFinal,
        extended: extended,
        digipeaters: digipeaters,
      );

  static SupervisoryFrame rej({
    required Callsign destination,
    required Callsign source,
    required int nr,
    required bool isCommand,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) =>
      _supervisory(
        Ax25FrameType.rej,
        destination: destination,
        source: source,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pollFinal,
        extended: extended,
        digipeaters: digipeaters,
      );

  /// Build a Selective Reject (SREJ) frame (section 4.3.2.4). SREJ is sent as
  /// a response; [isCommand] is accepted for symmetry with the other S frames.
  static SupervisoryFrame srej({
    required Callsign destination,
    required Callsign source,
    required int nr,
    required bool isCommand,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) =>
      _supervisory(
        Ax25FrameType.srej,
        destination: destination,
        source: source,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pollFinal,
        extended: extended,
        digipeaters: digipeaters,
      );

  static SupervisoryFrame _supervisory(
    Ax25FrameType type, {
    required Callsign destination,
    required Callsign source,
    required int nr,
    required bool isCommand,
    required bool pollFinal,
    required bool extended,
    required List<Callsign> digipeaters,
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: isCommand);
    return SupervisoryFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: type,
      nr: nr,
      pollFinal: pollFinal,
      extended: extended,
    );
  }

  /// Build a Set Asynchronous Balanced Mode command (section 4.3.3.1).
  static UnnumberedFrame sabm({
    required Callsign destination,
    required Callsign source,
    bool pollFinal = true,
    List<Callsign> digipeaters = const [],
  }) =>
      _unnumbered(
        Ax25FrameType.sabm,
        destination: destination,
        source: source,
        isCommand: true,
        pollFinal: pollFinal,
        digipeaters: digipeaters,
      );

  /// Build a Set Asynchronous Balanced Mode Extended command (section 4.3.3.2).
  static UnnumberedFrame sabme({
    required Callsign destination,
    required Callsign source,
    bool pollFinal = true,
    List<Callsign> digipeaters = const [],
  }) =>
      _unnumbered(
        Ax25FrameType.sabme,
        destination: destination,
        source: source,
        isCommand: true,
        pollFinal: pollFinal,
        digipeaters: digipeaters,
      );

  /// Build a Disconnect command (section 4.3.3.3).
  static UnnumberedFrame disc({
    required Callsign destination,
    required Callsign source,
    bool pollFinal = true,
    List<Callsign> digipeaters = const [],
  }) =>
      _unnumbered(
        Ax25FrameType.disc,
        destination: destination,
        source: source,
        isCommand: true,
        pollFinal: pollFinal,
        digipeaters: digipeaters,
      );

  /// Build a Unnumbered Acknowledge response (section 4.3.3.4).
  static UnnumberedFrame ua({
    required Callsign destination,
    required Callsign source,
    bool pollFinal = true,
    List<Callsign> digipeaters = const [],
  }) =>
      _unnumbered(
        Ax25FrameType.ua,
        destination: destination,
        source: source,
        isCommand: false,
        pollFinal: pollFinal,
        digipeaters: digipeaters,
      );

  /// Build a Disconnected Mode response (section 4.3.3.5).
  static UnnumberedFrame dm({
    required Callsign destination,
    required Callsign source,
    bool pollFinal = false,
    List<Callsign> digipeaters = const [],
  }) =>
      _unnumbered(
        Ax25FrameType.dm,
        destination: destination,
        source: source,
        isCommand: false,
        pollFinal: pollFinal,
        digipeaters: digipeaters,
      );

  /// Build a Frame Reject response (section 4.3.3.9).
  ///
  /// [info] must be 3 octets for modulo 8 or 5 octets for modulo 128; pass
  /// `extended: true` for the 5-octet modulo-128 form.
  static UnnumberedFrame frmr({
    required Callsign destination,
    required Callsign source,
    required List<int> info,
    bool pollFinal = false,
    bool extended = false,
    List<Callsign> digipeaters = const [],
  }) {
    final expectedLength = extended ? 5 : 3;
    if (info.length != expectedLength) {
      throw ArgumentError.value(
        info.length,
        'info',
        'FRMR information field must be $expectedLength octets for modulo ${extended ? 128 : 8}',
      );
    }
    final chain = _addressChain(destination, source, digipeaters, isCommand: false);
    return UnnumberedFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: Ax25FrameType.frmr,
      pollFinal: pollFinal,
      info: info,
    );
  }

  /// Build a UI frame (section 4.3.3.6). UI carries PID and information fields.
  static UnnumberedFrame ui({
    required Callsign destination,
    required Callsign source,
    List<int> info = const [],
    int pid = Ax25Pid.noLayer3,
    bool isCommand = true,
    bool pollFinal = false,
    List<Callsign> digipeaters = const [],
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: isCommand);
    return UnnumberedFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: Ax25FrameType.ui,
      pollFinal: pollFinal,
      pid: pid,
      info: info,
    );
  }

  /// Build an XID command or response (section 4.3.3.7).
  static UnnumberedFrame xid({
    required Callsign destination,
    required Callsign source,
    required List<int> info,
    required bool isCommand,
    bool pollFinal = false,
    List<Callsign> digipeaters = const [],
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: isCommand);
    return UnnumberedFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: Ax25FrameType.xid,
      pollFinal: pollFinal,
      info: info,
    );
  }

  /// Build a TEST command or response (section 4.3.3.8).
  static UnnumberedFrame test({
    required Callsign destination,
    required Callsign source,
    required bool isCommand,
    List<int> info = const [],
    bool pollFinal = false,
    List<Callsign> digipeaters = const [],
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: isCommand);
    return UnnumberedFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: Ax25FrameType.test,
      pollFinal: pollFinal,
      info: info,
    );
  }

  static UnnumberedFrame _unnumbered(
    Ax25FrameType type, {
    required Callsign destination,
    required Callsign source,
    required bool isCommand,
    required bool pollFinal,
    required List<Callsign> digipeaters,
  }) {
    final chain = _addressChain(destination, source, digipeaters, isCommand: isCommand);
    return UnnumberedFrame(
      destination: chain.destination,
      source: chain.source,
      digipeaters: chain.digipeaters,
      type: type,
      pollFinal: pollFinal,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! Ax25Frame || other.runtimeType != runtimeType) return false;
    if (destination != other.destination || source != other.source) return false;
    if (digipeaters.length != other.digipeaters.length) return false;
    for (var i = 0; i < digipeaters.length; i++) {
      if (digipeaters[i] != other.digipeaters[i]) return false;
    }
    if (type != other.type ||
        pollFinal != other.pollFinal ||
        nr != other.nr ||
        ns != other.ns ||
        pid != other.pid ||
        extended != other.extended) {
      return false;
    }
    final mine = info;
    final theirs = other.info;
    if (mine.length != theirs.length) return false;
    for (var i = 0; i < mine.length; i++) {
      if (mine[i] != theirs[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        destination,
        source,
        Object.hashAll(digipeaters),
        type,
        pollFinal,
        nr,
        ns,
        pid,
        extended,
        Object.hashAll(info),
      );

  @override
  String toString() {
    final via = digipeaters.isEmpty ? '' : ' via ${digipeaters.join(',')}';
    return '${type.mnemonic} ${source.callsign}>${destination.callsign}$via';
  }
}

/// An Information (I) frame (section 4.3.1). Always a command.
final class InformationFrame extends Ax25Frame {
  InformationFrame({
    required super.destination,
    required super.source,
    super.digipeaters = const [],
    required int nr,
    required int ns,
    required List<int> info,
    int pid = Ax25Pid.noLayer3,
    this.pollFinal = false,
    this.extended = false,
  })  : nr = _checkSequence(nr, extended ? 127 : 7, 'nr'),
        ns = _checkSequence(ns, extended ? 127 : 7, 'ns'),
        pid = _checkByte(pid, 'pid'),
        _info = encodeOctets(info, 'info');

  @override
  Ax25FrameType get type => Ax25FrameType.i;

  @override
  final int nr;

  @override
  final int ns;

  @override
  final int pid;

  @override
  final bool pollFinal;

  @override
  final bool extended;

  final Uint8List _info;

  @override
  Uint8List get info => Uint8List.fromList(_info);

  @override
  int get encodedLength => ((2 + digipeaters.length) * addressLength) + (extended ? 2 : 1) + 1 + _info.length;
}

/// A supervisory frame: RR, RNR, REJ or SREJ (section 4.3.2).
final class SupervisoryFrame extends Ax25Frame {
  SupervisoryFrame({
    required super.destination,
    required super.source,
    super.digipeaters = const [],
    required this.type,
    required int nr,
    required this.pollFinal,
    required this.extended,
  }) : nr = _checkSequence(nr, extended ? 127 : 7, 'nr') {
    if (!type.isSupervisory) {
      throw ArgumentError.value(type, 'type', 'must be RR, RNR, REJ or SREJ');
    }
  }

  @override
  final Ax25FrameType type;

  @override
  final int nr;

  @override
  final bool pollFinal;

  @override
  final bool extended;

  @override
  Uint8List get info => Uint8List(0);

  @override
  int get encodedLength => ((2 + digipeaters.length) * addressLength) + (extended ? 2 : 1);
}

/// An unnumbered frame: SABM, SABME, DISC, DM, UA, FRMR, UI, XID or TEST
/// (section 4.3.3).
final class UnnumberedFrame extends Ax25Frame {
  UnnumberedFrame({
    required super.destination,
    required super.source,
    super.digipeaters = const [],
    required this.type,
    required this.pollFinal,
    int? pid,
    List<int> info = const [],
  })  : _pid = pid == null ? null : _checkByte(pid, 'pid'),
        _info = encodeOctets(info, 'info') {
    if (!type.isUnnumbered) {
      throw ArgumentError.value(type, 'type', 'must be an unnumbered frame type');
    }
    if (type == Ax25FrameType.ui) {
      if (_pid == null) {
        throw ArgumentError('UI frame requires a PID');
      }
    } else if (_pid != null) {
      throw ArgumentError('only UI frames carry a PID');
    }
    final carriesInfo = type == Ax25FrameType.ui ||
        type == Ax25FrameType.frmr ||
        type == Ax25FrameType.xid ||
        type == Ax25FrameType.test;
    if (!carriesInfo && _info.isNotEmpty) {
      throw ArgumentError('${type.mnemonic} frame does not carry an information field');
    }
    if (type == Ax25FrameType.frmr && _info.length != 3 && _info.length != 5) {
      throw ArgumentError(
        'FRMR information field must be 3 octets for modulo 8 or 5 octets for modulo 128',
      );
    }
  }

  @override
  final Ax25FrameType type;

  @override
  final bool pollFinal;

  final int? _pid;
  final Uint8List _info;

  @override
  int? get pid => _pid;

  @override
  Uint8List get info => Uint8List.fromList(_info);

  @override
  int get encodedLength =>
      ((2 + digipeaters.length) * addressLength) + 1 + (type == Ax25FrameType.ui ? 1 : 0) + _info.length;
}

/// Encode a frame to KISS-form octets (no opening or closing flags, no FCS).
Uint8List encodeFrame(Ax25Frame frame) {
  final out = Uint8List(frame.encodedLength);
  var offset = 0;

  _writeAddressSlot(
    out,
    offset,
    frame.destination.callsign,
    bit7: frame.destination.commandResponseBit,
    reservedBits: frame.destination.reservedBits,
    extensionBit: false,
  );
  offset += addressLength;

  _writeAddressSlot(
    out,
    offset,
    frame.source.callsign,
    bit7: frame.source.commandResponseBit,
    reservedBits: frame.source.reservedBits,
    extensionBit: frame.digipeaters.isEmpty,
  );
  offset += addressLength;

  for (var i = 0; i < frame.digipeaters.length; i++) {
    final digipeater = frame.digipeaters[i];
    _writeAddressSlot(
      out,
      offset,
      digipeater.callsign,
      bit7: digipeater.hasBeenRepeated,
      reservedBits: digipeater.reservedBits,
      extensionBit: i == frame.digipeaters.length - 1,
    );
    offset += addressLength;
  }

  switch (frame) {
    case InformationFrame():
      if (frame.extended) {
        out[offset++] = (frame.ns << 1) & 0xfe;
        out[offset++] = ((frame.nr << 1) | (frame.pollFinal ? 1 : 0)) & 0xff;
      } else {
        out[offset++] = (((frame.nr << 5) & 0xe0) | (frame.pollFinal ? _pfBit : 0) | ((frame.ns << 1) & 0x0e)) & 0xff;
      }
      out[offset++] = frame.pid;
      out.setAll(offset, frame._info);
      offset += frame._info.length;
    case SupervisoryFrame():
      final base = _supervisoryBase(frame.type);
      if (frame.extended) {
        out[offset++] = base;
        out[offset++] = ((frame.nr << 1) | (frame.pollFinal ? 1 : 0)) & 0xff;
      } else {
        out[offset++] = (((frame.nr << 5) & 0xe0) | (frame.pollFinal ? _pfBit : 0) | base) & 0xff;
      }
    case UnnumberedFrame():
      final base = _unnumberedBase(frame.type);
      out[offset++] = (base | (frame.pollFinal ? _pfBit : 0)) & 0xff;
      if (frame.type == Ax25FrameType.ui) {
        out[offset++] = frame._pid!;
      }
      out.setAll(offset, frame._info);
      offset += frame._info.length;
  }

  return out;
}

/// Decode KISS-form octets (no flags, no FCS) into a frame.
///
/// [extended] is the link's negotiated modulo: false for modulo 8, true for
/// modulo 128. An I or S frame's control field is two octets under modulo 128
/// (Figure 4.1b) and the width cannot be told from the octets alone, so the
/// caller supplies it. U frames are one control octet in both modes.
///
/// Throws [Ax25DecodeException] for any malformed input; no other exception
/// escapes this function.
Ax25Frame decodeFrame(List<int> input, {bool extended = false}) {
  final bytes = checkedOctets(input);
  if (bytes.length < (2 * addressLength) + 1) {
    throw Ax25DecodeException(
      Ax25DecodeError.truncatedFrame,
      'frame needs at least ${(2 * addressLength) + 1} octets; got ${bytes.length}',
      offset: bytes.length,
    );
  }

  var offset = 0;
  final destinationSlot = _readAddressSlot(bytes, offset, 'destination');
  offset += addressLength;
  if (destinationSlot.extension) {
    throw Ax25DecodeException(
      Ax25DecodeError.destinationExtensionBitSet,
      'destination address has its end-of-address bit set before the source address',
      offset: offset - 1,
    );
  }

  final sourceSlot = _readAddressSlot(bytes, offset, 'source');
  offset += addressLength;

  final digipeaters = <Ax25Digipeater>[];
  var lastExtension = sourceSlot.extension;
  while (!lastExtension) {
    if (digipeaters.length >= maxDigipeaters) {
      throw Ax25DecodeException(
        Ax25DecodeError.tooManyDigipeaters,
        'address chain continues after $maxDigipeaters digipeaters',
        offset: offset,
      );
    }
    final slot = _readAddressSlot(bytes, offset, 'digipeater ${digipeaters.length + 1}');
    offset += addressLength;
    digipeaters.add(
      Ax25Digipeater(
        slot.callsign,
        hasBeenRepeated: slot.bit7,
        reservedBits: slot.reservedBits,
      ),
    );
    lastExtension = slot.extension;
  }

  if (bytes.length <= offset) {
    throw Ax25DecodeException(
      Ax25DecodeError.missingControl,
      'address field is not followed by a control octet',
      offset: offset,
    );
  }
  final controlOffset = offset;
  final control = bytes[offset++];
  final isUnnumbered = (control & 0x03) == 0x03;

  int? controlExtension;
  if (extended && !isUnnumbered) {
    if (bytes.length <= offset) {
      throw Ax25DecodeException(
        Ax25DecodeError.truncatedControl,
        'extended control field needs a second octet',
        offset: offset,
      );
    }
    controlExtension = bytes[offset++];
  }

  final type = frameTypeOf(control);
  if (type == null) {
    throw Ax25DecodeException(
      Ax25DecodeError.invalidControlField,
      'control octet 0x${_hex2(control)} is not a defined frame type',
      offset: controlOffset,
    );
  }

  final destination = Ax25Address(
    destinationSlot.callsign,
    commandResponseBit: destinationSlot.bit7,
    reservedBits: destinationSlot.reservedBits,
  );
  final source = Ax25Address(
    sourceSlot.callsign,
    commandResponseBit: sourceSlot.bit7,
    reservedBits: sourceSlot.reservedBits,
  );

  switch (type) {
    case Ax25FrameType.i:
      final int nr;
      final int ns;
      final bool pollFinal;
      if (extended) {
        final extension = controlExtension!;
        ns = (control >> 1) & 0x7f;
        nr = (extension >> 1) & 0x7f;
        pollFinal = (extension & 0x01) != 0;
      } else {
        nr = (control >> 5) & 0x07;
        pollFinal = (control & _pfBit) != 0;
        ns = (control >> 1) & 0x07;
      }
      if (bytes.length <= offset) {
        throw Ax25DecodeException(
          Ax25DecodeError.missingPid,
          'I frame has no PID octet',
          offset: offset,
        );
      }
      final pid = bytes[offset++];
      return InformationFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        nr: nr,
        ns: ns,
        info: bytes.sublist(offset),
        pid: pid,
        pollFinal: pollFinal,
        extended: extended,
      );

    case Ax25FrameType.rr:
    case Ax25FrameType.rnr:
    case Ax25FrameType.rej:
    case Ax25FrameType.srej:
      if (extended && (control & 0xf0) != 0) {
        throw Ax25DecodeException(
          Ax25DecodeError.invalidControlField,
          'extended S frame has non-zero bits in the high nibble of its first control octet',
          offset: controlOffset,
        );
      }
      final int nr;
      final bool pollFinal;
      if (extended) {
        final extension = controlExtension!;
        nr = (extension >> 1) & 0x7f;
        pollFinal = (extension & 0x01) != 0;
      } else {
        nr = (control >> 5) & 0x07;
        pollFinal = (control & _pfBit) != 0;
      }
      if (offset != bytes.length) {
        throw Ax25DecodeException(
          Ax25DecodeError.infoNotPermitted,
          '${type.mnemonic} frame cannot carry an information field',
          offset: offset,
        );
      }
      return SupervisoryFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        type: type,
        nr: nr,
        pollFinal: pollFinal,
        extended: extended,
      );

    case Ax25FrameType.ui:
      final pollFinal = (control & _pfBit) != 0;
      if (bytes.length <= offset) {
        throw Ax25DecodeException(
          Ax25DecodeError.missingPid,
          'UI frame has no PID octet',
          offset: offset,
        );
      }
      final pid = bytes[offset++];
      return UnnumberedFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        type: type,
        pollFinal: pollFinal,
        pid: pid,
        info: bytes.sublist(offset),
      );

    case Ax25FrameType.frmr:
      final info = bytes.sublist(offset);
      final expectedLength = extended ? 5 : 3;
      if (info.length != expectedLength) {
        throw Ax25DecodeException(
          Ax25DecodeError.invalidFrmrInfoLength,
          'FRMR information field must be $expectedLength octets for modulo ${extended ? 128 : 8}; got ${info.length}',
          offset: offset,
        );
      }
      return UnnumberedFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        type: type,
        pollFinal: (control & _pfBit) != 0,
        info: info,
      );

    case Ax25FrameType.xid:
    case Ax25FrameType.test:
      return UnnumberedFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        type: type,
        pollFinal: (control & _pfBit) != 0,
        info: bytes.sublist(offset),
      );

    case Ax25FrameType.sabm:
    case Ax25FrameType.sabme:
    case Ax25FrameType.disc:
    case Ax25FrameType.dm:
    case Ax25FrameType.ua:
      if (offset != bytes.length) {
        throw Ax25DecodeException(
          Ax25DecodeError.infoNotPermitted,
          '${type.mnemonic} frame cannot carry an information field',
          offset: offset,
        );
      }
      return UnnumberedFrame(
        destination: destination,
        source: source,
        digipeaters: digipeaters,
        type: type,
        pollFinal: (control & _pfBit) != 0,
      );
  }
}

({Ax25Address destination, Ax25Address source, List<Ax25Digipeater> digipeaters}) _addressChain(
  Callsign destination,
  Callsign source,
  List<Callsign> digipeaters, {
  required bool isCommand,
}) {
  if (digipeaters.length > maxDigipeaters) {
    throw ArgumentError.value(
      digipeaters.length,
      'digipeaters',
      'AX.25 allows at most $maxDigipeaters digipeaters',
    );
  }
  return (
    destination: Ax25Address(destination, commandResponseBit: isCommand),
    source: Ax25Address(source, commandResponseBit: !isCommand),
    digipeaters: [for (final callsign in digipeaters) Ax25Digipeater(callsign)],
  );
}

void _writeAddressSlot(
  Uint8List out,
  int offset,
  Callsign callsign, {
  required bool bit7,
  required int reservedBits,
  required bool extensionBit,
}) {
  final base = callsign.base;
  for (var i = 0; i < 6; i++) {
    final code = i < base.length ? base.codeUnitAt(i) : 0x20;
    out[offset + i] = (code << 1) & 0xff;
  }
  out[offset + 6] =
      ((bit7 ? 0x80 : 0) | ((reservedBits & 0x03) << 5) | ((callsign.ssid & 0x0f) << 1) | (extensionBit ? 0x01 : 0)) &
          0xff;
}

({bool bit7, bool extension, int reservedBits, Callsign callsign}) _readAddressSlot(
  Uint8List bytes,
  int offset,
  String role,
) {
  if (bytes.length - offset < addressLength) {
    throw Ax25DecodeException(
      Ax25DecodeError.truncatedAddress,
      '$role address needs $addressLength octets; got ${bytes.length - offset}',
      offset: offset,
    );
  }

  final chars = StringBuffer();
  var afterPadding = false;
  for (var i = 0; i < 6; i++) {
    final octet = bytes[offset + i];
    if ((octet & 0x01) != 0) {
      throw Ax25DecodeException(
        Ax25DecodeError.callsignExtensionBitSet,
        '$role address octet $i has bit 0 set; callsign characters must have bit 0 clear',
        offset: offset + i,
      );
    }
    final code = octet >> 1;
    if (code == 0x20) {
      afterPadding = true;
      continue;
    }
    if (afterPadding) {
      throw Ax25DecodeException(
        Ax25DecodeError.callsignCharacterAfterSpace,
        '$role address has a character after space padding',
        offset: offset + i,
      );
    }
    final upper = code >= 0x41 && code <= 0x5a;
    final digit = code >= 0x30 && code <= 0x39;
    if (!upper && !digit) {
      throw Ax25DecodeException(
        Ax25DecodeError.invalidCallsignCharacter,
        '$role address octet $i is not A-Z, 0-9 or space',
        offset: offset + i,
      );
    }
    chars.writeCharCode(code);
  }
  if (chars.length == 0) {
    throw Ax25DecodeException(
      Ax25DecodeError.emptyCallsign,
      '$role address has an empty callsign',
      offset: offset,
    );
  }

  final ssidOctet = bytes[offset + 6];
  final ssid = (ssidOctet >> 1) & 0x0f;
  return (
    bit7: (ssidOctet & 0x80) != 0,
    extension: (ssidOctet & 0x01) != 0,
    reservedBits: (ssidOctet >> 5) & 0x03,
    callsign: Callsign(chars.toString(), ssid),
  );
}

int _checkSequence(int value, int max, String name) {
  if (value < 0 || value > max) {
    throw ArgumentError.value(value, name, 'must be 0 to $max');
  }
  return value;
}

int _checkByte(int value, String name) {
  if (value < 0 || value > 255) {
    throw ArgumentError.value(value, name, 'must be 0 to 255');
  }
  return value;
}

int _supervisoryBase(Ax25FrameType type) => switch (type) {
      Ax25FrameType.rr => 0x01,
      Ax25FrameType.rnr => 0x05,
      Ax25FrameType.rej => 0x09,
      Ax25FrameType.srej => 0x0d,
      _ => throw ArgumentError.value(type, 'type', 'not a supervisory frame type'),
    };

int _unnumberedBase(Ax25FrameType type) => switch (type) {
      Ax25FrameType.sabm => 0x2f,
      Ax25FrameType.sabme => 0x6f,
      Ax25FrameType.disc => 0x43,
      Ax25FrameType.ua => 0x63,
      Ax25FrameType.dm => 0x0f,
      Ax25FrameType.frmr => 0x87,
      Ax25FrameType.xid => 0xaf,
      Ax25FrameType.test => 0xe3,
      Ax25FrameType.ui => 0x03,
      _ => throw ArgumentError.value(type, 'type', 'not an unnumbered frame type'),
    };

String _hex2(int value) => value.toRadixString(16).padLeft(2, '0').toUpperCase();
