import 'dart:typed_data';

import 'bytes.dart';
import 'errors.dart';

/// Format Identifier for general-purpose XID information (section 4.3.3.7).
const int xidFormatIdentifier = 0x82;

/// Group Identifier for parameter negotiation (section 4.3.3.7).
const int xidGroupIdentifier = 0x80;

/// Smallest encoded XID information field: FI, GI and the two GL octets.
const int xidHeaderLength = 4;

/// PI=2, Classes of Procedures (Figure 4.5).
const int xidPiClassesOfProcedures = 0x02;

/// PI=3, HDLC Optional Functions (Figure 4.5).
const int xidPiHdlcOptionalFunctions = 0x03;

/// PI=5, I Field Length Transmit (bits); ISO 8885 only.
const int xidPiIFieldLengthTx = 0x05;

/// PI=6, I Field Length Receive (bits) (Figure 4.5).
const int xidPiIFieldLengthRx = 0x06;

/// PI=7, Window Size Transmit; ISO 8885 only.
const int xidPiWindowSizeTx = 0x07;

/// PI=8, Window Size Receive, in frames (Figure 4.5).
const int xidPiWindowSizeRx = 0x08;

/// PI=9, Acknowledge Timer T1, in milliseconds (Figure 4.5).
const int xidPiAckTimer = 0x09;

/// PI=10, Retries N2 (Figure 4.5 and Figure 4.6).
const int xidPiRetries = 0x0a;

/// Which reject scheme the HDLC Optional Functions parameter selects.
enum RejectMode {
  /// Implicit reject, REJ: bit 1 set, bit 2 clear.
  implicit,

  /// Selective reject, SREJ: bit 1 clear, bit 2 set.
  selective,

  /// Both REJ and SREJ bits set, written "selective reject-reject" in the
  /// section 4.3.3.7 PI=8 paragraph and shown as "SREJ/REJ" in Figure 4.6.
  selectiveRejectReject,
}

/// Why a decoded XID parameter PV failed validation.
enum XidParameterError {
  /// PL did not match the parameter's fixed length.
  badLength,

  /// A bit that must always be one was clear.
  requiredBitNotSet,

  /// A bit that must always be zero was set.
  reservedBitSet,

  /// Both reject bits were clear; one reject scheme must be selected.
  illegalRejectMode,

  /// Modulo 8 and modulo 128 were both set or both clear.
  illegalModulo,

  /// Half duplex and full duplex were both set or both clear.
  illegalDuplex,

  /// A numeric parameter value was outside the range Figure 4.5 allows; for
  /// Window Size that is above 127 (bit 7 is fixed at 0).
  outOfRange,

  /// A later PI/PL/PV triple repeated a PI whose first occurrence was kept.
  duplicate,
}

/// The XID Classes of Procedures parameter (PI=2, PL=2, 16-bit field).
///
/// Figure 4.5 and section 6.3.2: bit 0 (Balanced-ABM) is always 1, bits 1 to
/// 4 and 7 to 15 are 0, and exactly one of bit 5 (half duplex) and bit 6
/// (full duplex) is set. The default is half duplex.
final class ClassesOfProcedures {
  const ClassesOfProcedures({this.halfDuplex = true});

  /// Half-duplex default from section 6.3.2.
  static const ClassesOfProcedures halfDuplexDefault = ClassesOfProcedures();

  /// Full duplex.
  static const ClassesOfProcedures fullDuplex = ClassesOfProcedures(halfDuplex: false);

  final bool halfDuplex;

  @override
  bool operator ==(Object other) => other is ClassesOfProcedures && other.halfDuplex == halfDuplex;

  @override
  int get hashCode => halfDuplex.hashCode;

  @override
  String toString() => halfDuplex ? 'ClassesOfProcedures(halfDuplex)' : 'ClassesOfProcedures(fullDuplex)';
}

/// The XID HDLC Optional Functions parameter (PI=3, PL=3, 24-bit field).
///
/// Bit positions are from Figure 4.5 and the rules in section 6.3.2:
/// bit 1 REJ, bit 2 SREJ, bit 7 extended address (always 1), bit 10 modulo 8,
/// bit 11 modulo 128, bit 13 TEST (always 1), bit 15 16-bit FCS (always 1),
/// bit 17 synchronous transmit (always 1), bit 21 SREJ multiframe, bit 22
/// segmenter/reassembler. All other bits are fixed 0; bit 23 reserved is 0.
///
/// Multi-octet fields go on the wire high-order octet first (section 3.8,
/// Figure 4.1's bit transmission rule and the Group Length rule in section
/// 4.3.3.7). Section 3.8's parenthetical "(little endian)" contradicts the
/// sentence before it, and Figure 4.6 prints its example PVs in the opposite
/// order; this codec follows the high-order-first wording.
final class HdlcOptionalFunctions {
  const HdlcOptionalFunctions({
    this.reject = RejectMode.selective,
    this.modulo128 = true,
    this.srejMultiframe = false,
    this.segmenterReassembler = false,
  });

  /// Defaults from section 6.3.2: selective reject, modulo 128, no segmenter.
  static const HdlcOptionalFunctions defaults = HdlcOptionalFunctions();

  final RejectMode reject;
  final bool modulo128;
  final bool srejMultiframe;
  final bool segmenterReassembler;

  @override
  bool operator ==(Object other) =>
      other is HdlcOptionalFunctions &&
      other.reject == reject &&
      other.modulo128 == modulo128 &&
      other.srejMultiframe == srejMultiframe &&
      other.segmenterReassembler == segmenterReassembler;

  @override
  int get hashCode => Object.hash(reject, modulo128, srejMultiframe, segmenterReassembler);

  @override
  String toString() => 'HdlcOptionalFunctions(${reject.name}, ${modulo128 ? 'mod128' : 'mod8'}, '
      'srejMultiframe: $srejMultiframe, segmenter: $segmenterReassembler)';
}

/// A decoded XID parameter whose PV failed validation.
///
/// It carries the Parameter Identifier and raw PV octets, and no interpreted
/// value; the matching interpreted field on [XidParameters] stays null.
final class XidInvalidParameter {
  XidInvalidParameter({
    required this.pi,
    required List<int> rawValue,
    required this.error,
  }) : rawValue = List<int>.unmodifiable(rawValue);

  final int pi;

  /// Raw PV octets from the XID information field.
  final List<int> rawValue;

  /// Why the PV failed validation.
  final XidParameterError error;

  @override
  bool operator ==(Object other) =>
      other is XidInvalidParameter && other.pi == pi && other.error == error && _listsEqual(other.rawValue, rawValue);

  @override
  int get hashCode => Object.hash(pi, error, Object.hashAll(rawValue));

  @override
  String toString() => 'XidInvalidParameter(pi: $pi, raw: $rawValue, error: ${error.name})';
}

/// Decoded XID negotiation parameters from section 4.3.3.7 Figure 4.5.
///
/// A null interpreted field means the PI/PL/PV triple was absent from the
/// frame (currently negotiated value retained) or its PV failed validation
/// (in which case [invalidParameters] holds an entry for it).
final class XidParameters {
  const XidParameters({
    this.classesOfProcedures,
    this.hdlcOptionalFunctions,
    this.iFieldLengthRxBits,
    this.windowSizeRx,
    this.ackTimerMillis,
    this.retries,
    this.invalidParameters = const [],
    this.rawParameters = const {},
  });

  final ClassesOfProcedures? classesOfProcedures;
  final HdlcOptionalFunctions? hdlcOptionalFunctions;

  /// PI=6, in bits; the wire unit is N1*8 bits.
  final int? iFieldLengthRxBits;

  /// PI=8, frames.
  final int? windowSizeRx;

  /// PI=9, milliseconds.
  final int? ackTimerMillis;

  /// PI=10, N2 retry count.
  final int? retries;

  /// Parameters whose PV failed validation, carrying PI, raw PV bytes and the
  /// validation error. Their interpreted fields above remain null.
  final List<XidInvalidParameter> invalidParameters;

  /// Raw PV octets of every decoded AX.25 parameter (PI 2, 3, 6, 8, 9, 10),
  /// keyed by PI, including invalid ones. Unrecognised PIs and the ISO-only
  /// Tx parameters (PI=5 and PI=7) are skipped and do not appear. This is
  /// provenance metadata and is not compared by `==` or [hashCode].
  final Map<int, List<int>> rawParameters;

  /// Raw PV octets for [pi], or null if that PI was not present.
  List<int>? rawValueOf(int pi) => rawParameters[pi];

  /// [iFieldLengthRxBits] converted to octets, or null when absent.
  int? get iFieldLengthRxOctets {
    final bits = iFieldLengthRxBits;
    return bits == null ? null : bits ~/ 8;
  }

  @override
  bool operator ==(Object other) =>
      other is XidParameters &&
      other.classesOfProcedures == classesOfProcedures &&
      other.hdlcOptionalFunctions == hdlcOptionalFunctions &&
      other.iFieldLengthRxBits == iFieldLengthRxBits &&
      other.windowSizeRx == windowSizeRx &&
      other.ackTimerMillis == ackTimerMillis &&
      other.retries == retries &&
      _listsEqual(other.invalidParameters, invalidParameters);

  @override
  int get hashCode => Object.hash(
        classesOfProcedures,
        hdlcOptionalFunctions,
        iFieldLengthRxBits,
        windowSizeRx,
        ackTimerMillis,
        retries,
        Object.hashAll(invalidParameters),
      );

  @override
  String toString() => 'XidParameters(classes: $classesOfProcedures, hdlc: $hdlcOptionalFunctions, '
      'iFieldLengthRxBits: $iFieldLengthRxBits, windowSizeRx: $windowSizeRx, '
      'ackTimerMillis: $ackTimerMillis, retries: $retries, '
      'invalid: $invalidParameters)';
}

/// Encode XID negotiation parameters into the information field of an XID
/// frame (section 4.3.3.7).
///
/// Emits FI=0x82, GI=0x80, the two-octet Group Length and the PI/PL/PV triples
/// in ascending PI order. Only non-null fields are emitted; decode-only
/// metadata ([XidParameters.invalidParameters] and
/// [XidParameters.rawParameters]) is not encoded. Multi-octet fields,
/// including the 16-bit and 24-bit bit-fields and Type B numerics, are written
/// high-order octet first (section 3.8); the Group Length puts its high-order
/// bits in the first octet (section 4.3.3.7).
///
/// Throws [ArgumentError] for a negative numeric value, a window size outside
/// 0 to 127, or a parameter field longer than 65535 octets. Window size 0 is
/// accepted: Figure 4.5 gives its range as 0 to 127.
Uint8List encodeXid(XidParameters parameters) {
  final parameterField = <int>[];

  final classes = parameters.classesOfProcedures;
  if (classes != null) {
    final field = (1 << 0) | (1 << (classes.halfDuplex ? 5 : 6));
    _writeParameter(parameterField, xidPiClassesOfProcedures, [((field >> 8) & 0xff), field & 0xff]);
  }

  final hdlc = parameters.hdlcOptionalFunctions;
  if (hdlc != null) {
    var field = (1 << 7) | (1 << 13) | (1 << 15) | (1 << 17);
    field |= switch (hdlc.reject) {
      RejectMode.implicit => 1 << 1,
      RejectMode.selective => 1 << 2,
      RejectMode.selectiveRejectReject => (1 << 1) | (1 << 2),
    };
    field |= hdlc.modulo128 ? (1 << 11) : (1 << 10);
    if (hdlc.srejMultiframe) field |= 1 << 21;
    if (hdlc.segmenterReassembler) field |= 1 << 22;
    _writeParameter(parameterField, xidPiHdlcOptionalFunctions, [
      (field >> 16) & 0xff,
      (field >> 8) & 0xff,
      field & 0xff,
    ]);
  }

  final n1Bits = parameters.iFieldLengthRxBits;
  if (n1Bits != null) {
    _writeParameter(parameterField, xidPiIFieldLengthRx, _encodeUnsignedXid(n1Bits, 'iFieldLengthRxBits'));
  }

  final window = parameters.windowSizeRx;
  if (window != null) {
    if (window < 0 || window > 127) {
      throw ArgumentError.value(window, 'windowSizeRx', 'must be 0 to 127');
    }
    _writeParameter(parameterField, xidPiWindowSizeRx, [window]);
  }

  final timer = parameters.ackTimerMillis;
  if (timer != null) {
    _writeParameter(parameterField, xidPiAckTimer, _encodeUnsignedXid(timer, 'ackTimerMillis'));
  }

  final retries = parameters.retries;
  if (retries != null) {
    _writeParameter(parameterField, xidPiRetries, _encodeUnsignedXid(retries, 'retries'));
  }

  if (parameterField.length > 0xffff) {
    throw ArgumentError.value(
      parameterField.length,
      'parameters',
      'XID parameter field is longer than 65535 octets',
    );
  }

  final out = Uint8List(xidHeaderLength + parameterField.length);
  out[0] = xidFormatIdentifier;
  out[1] = xidGroupIdentifier;
  out[2] = (parameterField.length >> 8) & 0xff;
  out[3] = parameterField.length & 0xff;
  out.setAll(xidHeaderLength, parameterField);
  return out;
}

/// Decode the information field of an XID frame into [XidParameters].
///
/// Unrecognised PIs and the ISO-only Tx parameters (PI=5 and PI=7) are skipped
/// per section 4.3.3.7. A PL of zero leaves that parameter absent (null).
/// Invalid parameter PVs do not fail the whole XID: they appear in
/// [XidParameters.invalidParameters] with their PI and raw PV bytes, their
/// interpreted field stays null, and every decoded parameter's raw PV bytes
/// are kept in [XidParameters.rawParameters]. Bytes after the Group Length
/// parameter field are an error. Throws [Ax25DecodeException] for malformed
/// framing; no other exception escapes this function.
XidParameters decodeXid(List<int> input) {
  final bytes = checkedOctets(input);
  if (bytes.length < xidHeaderLength) {
    throw Ax25DecodeException(
      Ax25DecodeError.xidHeaderTruncated,
      'XID information field needs at least $xidHeaderLength octets; got ${bytes.length}',
      offset: bytes.length,
    );
  }
  if (bytes[0] != xidFormatIdentifier) {
    throw Ax25DecodeException(
      Ax25DecodeError.xidBadFormatIdentifier,
      'XID Format Identifier 0x${_hex2(bytes[0])} is not 0x82',
      offset: 0,
    );
  }
  if (bytes[1] != xidGroupIdentifier) {
    throw Ax25DecodeException(
      Ax25DecodeError.xidBadGroupIdentifier,
      'XID Group Identifier 0x${_hex2(bytes[1])} is not 0x80',
      offset: 1,
    );
  }

  final groupLength = (bytes[2] << 8) | bytes[3];
  final available = bytes.length - xidHeaderLength;
  if (groupLength > available) {
    throw Ax25DecodeException(
      Ax25DecodeError.xidGroupLengthOverrun,
      'XID Group Length $groupLength overruns the $available parameter octets present',
      offset: 2,
    );
  }
  if (groupLength < available) {
    throw Ax25DecodeException(
      Ax25DecodeError.xidTrailingOctets,
      'XID Group Length $groupLength leaves ${available - groupLength} octets after the parameter field',
      offset: xidHeaderLength + groupLength,
    );
  }
  final end = xidHeaderLength + groupLength;

  ClassesOfProcedures? classesOfProcedures;
  HdlcOptionalFunctions? hdlcOptionalFunctions;
  int? iFieldLengthRxBits;
  int? windowSizeRx;
  int? ackTimerMillis;
  int? retries;
  final rawParameters = <int, List<int>>{};
  final invalidParameters = <XidInvalidParameter>[];
  final seenPis = <int>{};

  var pos = xidHeaderLength;
  while (pos < end) {
    final pi = bytes[pos++];
    if (pos >= end) {
      throw Ax25DecodeException(
        Ax25DecodeError.xidTruncatedParameter,
        'XID PI=$pi has no PL octet',
        offset: pos - 1,
      );
    }
    final pl = bytes[pos++];
    if (pos + pl > end) {
      throw Ax25DecodeException(
        Ax25DecodeError.xidTruncatedParameter,
        'XID PI=$pi PL=$pl runs past the parameter field',
        offset: pos - 1,
      );
    }
    final pv = bytes.sublist(pos, pos + pl);
    pos += pl;

    final knownPi = _isKnownXidPi(pi);
    if (knownPi && seenPis.contains(pi)) {
      invalidParameters.add(
        XidInvalidParameter(
          pi: pi,
          rawValue: pv,
          error: XidParameterError.duplicate,
        ),
      );
      continue;
    }
    if (pl == 0) {
      if (knownPi) {
        rawParameters[pi] = const [];
        seenPis.add(pi);
      }
      continue;
    }
    if (knownPi) seenPis.add(pi);

    switch (pi) {
      case xidPiClassesOfProcedures:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        if (pl != 2) {
          invalidParameters.add(
            XidInvalidParameter(
              pi: pi,
              rawValue: pv,
              error: XidParameterError.badLength,
            ),
          );
          break;
        }
        final field = (pv[0] << 8) | pv[1];
        final error = _validateClassesOfProcedures(field);
        if (error != null) {
          invalidParameters.add(XidInvalidParameter(pi: pi, rawValue: pv, error: error));
          break;
        }
        classesOfProcedures = ClassesOfProcedures(halfDuplex: (field & (1 << 5)) != 0);
        break;

      case xidPiHdlcOptionalFunctions:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        if (pl != 3) {
          invalidParameters.add(
            XidInvalidParameter(
              pi: pi,
              rawValue: pv,
              error: XidParameterError.badLength,
            ),
          );
          break;
        }
        final field = (pv[0] << 16) | (pv[1] << 8) | pv[2];
        final error = _validateHdlcOptionalFunctions(field);
        if (error != null) {
          invalidParameters.add(XidInvalidParameter(pi: pi, rawValue: pv, error: error));
          break;
        }
        hdlcOptionalFunctions = HdlcOptionalFunctions(
          reject: _rejectModeOf(field),
          modulo128: (field & (1 << 11)) != 0,
          srejMultiframe: (field & (1 << 21)) != 0,
          segmenterReassembler: (field & (1 << 22)) != 0,
        );
        break;

      case xidPiIFieldLengthRx:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        iFieldLengthRxBits = _decodeUnsignedXid(pv);
        break;

      case xidPiWindowSizeRx:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        final window = _decodeUnsignedXid(pv);
        if (window > 127) {
          invalidParameters.add(
            XidInvalidParameter(
              pi: pi,
              rawValue: pv,
              error: XidParameterError.outOfRange,
            ),
          );
          break;
        }
        windowSizeRx = window;
        break;

      case xidPiAckTimer:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        ackTimerMillis = _decodeUnsignedXid(pv);
        break;

      case xidPiRetries:
        rawParameters[pi] = List<int>.unmodifiable(pv);
        retries = _decodeUnsignedXid(pv);
        break;

      default:
        break;
    }
  }

  return XidParameters(
    classesOfProcedures: classesOfProcedures,
    hdlcOptionalFunctions: hdlcOptionalFunctions,
    iFieldLengthRxBits: iFieldLengthRxBits,
    windowSizeRx: windowSizeRx,
    ackTimerMillis: ackTimerMillis,
    retries: retries,
    invalidParameters: List<XidInvalidParameter>.unmodifiable(invalidParameters),
    rawParameters: Map<int, List<int>>.unmodifiable(rawParameters),
  );
}

const int _copRequiredBit = 1 << 0;
const int _copAllowed = (1 << 0) | (1 << 5) | (1 << 6);
const int _copReserved = 0xffff ^ _copAllowed;

XidParameterError? _validateClassesOfProcedures(int field) {
  if ((field & _copRequiredBit) == 0) return XidParameterError.requiredBitNotSet;
  if ((field & _copReserved) != 0) return XidParameterError.reservedBitSet;
  final half = (field & (1 << 5)) != 0;
  final full = (field & (1 << 6)) != 0;
  if (half == full) return XidParameterError.illegalDuplex;
  return null;
}

const int _hofRequiredOnes = (1 << 7) | (1 << 13) | (1 << 15) | (1 << 17);
const int _hofAllowed = _hofRequiredOnes | (1 << 1) | (1 << 2) | (1 << 10) | (1 << 11) | (1 << 21) | (1 << 22);
const int _hofReserved = 0xffffff ^ _hofAllowed;

XidParameterError? _validateHdlcOptionalFunctions(int field) {
  if ((field & _hofRequiredOnes) != _hofRequiredOnes) return XidParameterError.requiredBitNotSet;
  if ((field & _hofReserved) != 0) return XidParameterError.reservedBitSet;
  final rej = (field & (1 << 1)) != 0;
  final srej = (field & (1 << 2)) != 0;
  if (!rej && !srej) return XidParameterError.illegalRejectMode;
  final modulo8 = (field & (1 << 10)) != 0;
  final modulo128 = (field & (1 << 11)) != 0;
  if (modulo8 == modulo128) return XidParameterError.illegalModulo;
  return null;
}

RejectMode _rejectModeOf(int field) {
  final rej = (field & (1 << 1)) != 0;
  final srej = (field & (1 << 2)) != 0;
  if (rej && srej) return RejectMode.selectiveRejectReject;
  if (rej) return RejectMode.implicit;
  return RejectMode.selective;
}

bool _isKnownXidPi(int pi) =>
    pi == xidPiClassesOfProcedures ||
    pi == xidPiHdlcOptionalFunctions ||
    pi == xidPiIFieldLengthRx ||
    pi == xidPiWindowSizeRx ||
    pi == xidPiAckTimer ||
    pi == xidPiRetries;

void _writeParameter(List<int> sink, int pi, List<int> pv) {
  if (pv.length > 0xff) {
    throw ArgumentError.value(pv.length, 'pv', 'PL is one octet (0 to 255)');
  }
  sink.add(pi);
  sink.add(pv.length);
  sink.addAll(pv);
}

Uint8List _encodeUnsignedXid(int value, String name) {
  if (value < 0) {
    throw ArgumentError.value(value, name, 'must be non-negative');
  }
  if (value == 0) return Uint8List.fromList([0]);
  final octets = <int>[];
  var remaining = value;
  while (remaining > 0) {
    octets.insert(0, remaining & 0xff);
    remaining = remaining ~/ 256;
  }
  if (octets.length > 0xff) {
    throw ArgumentError.value(value, name, 'does not fit in one XID parameter');
  }
  return Uint8List.fromList(octets);
}

const int _maxSafeInteger = 0x1fffffffffffff;

int _decodeUnsignedXid(Uint8List pv) {
  var value = 0;
  for (final octet in pv) {
    if (value > (_maxSafeInteger - octet) ~/ 256) {
      return _maxSafeInteger;
    }
    value = value * 256 + octet;
  }
  return value;
}

bool _listsEqual<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _hex2(int value) => value.toRadixString(16).padLeft(2, '0').toUpperCase();
