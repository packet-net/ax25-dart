import 'dart:typed_data';

import 'package:ax25sdl/ax25sdl.dart';

import 'signals.dart';

import '../callsign.dart';
import '../frame.dart';
import '../xid.dart';

/// One input posted to an SDL state machine.
///
/// The closed [Ax25Event] set names the state-machine input. Frame-receipt
/// inputs carry the frame; upper-layer primitives carry data and PID; the
/// management data link carries the decoded XID parameters when it has them.
final class SdlEvent {
  const SdlEvent(this.name, {this.frame, this.data, this.pid, this.xid, this.requestor, this.digipeaters});

  final Ax25Event name;
  final Ax25Frame? frame;
  final Uint8List? data;
  final int? pid;
  final XidParameters? xid;
  final int? requestor;

  /// An explicit digipeater path for a primitive that carries one. Null means
  /// the link context's configured path; a frame trigger's reversed path takes
  /// precedence over both.
  final List<Callsign>? digipeaters;

  factory SdlEvent.frame(Ax25Event name, Ax25Frame frame, {int? requestor}) =>
      SdlEvent(name, frame: frame, requestor: requestor);

  factory SdlEvent.data(Ax25Event name, List<int> data, {int? pid, List<Callsign>? digipeaters}) =>
      SdlEvent(name, data: Uint8List.fromList(data), pid: pid, digipeaters: digipeaters);

  factory SdlEvent.xid(Ax25Event name, Ax25Frame frame, XidParameters? xid) => SdlEvent(name, frame: frame, xid: xid);

  @override
  String toString() => 'SdlEvent(${name.canonical})';
}

/// A frame or primitive emitted by a transition, recorded for tests and
/// traces. Production code uses the callbacks rather than reading these.
sealed class SdlEffect {
  const SdlEffect();
}

final class SdlFrameEffect extends SdlEffect {
  const SdlFrameEffect(this.frame);

  final Ax25Frame frame;
}

final class SdlSignalEffect extends SdlEffect {
  const SdlSignalEffect(this.verb, this.signal);

  final Ax25ActionVerb verb;
  final DataLinkSignal signal;
}

final class SdlLmEffect extends SdlEffect {
  const SdlLmEffect(this.verb);

  final Ax25ActionVerb verb;
}

final class SdlInternalEffect extends SdlEffect {
  const SdlInternalEffect(this.verb, {this.detail});

  final Ax25ActionVerb verb;

  /// Bytes for a fresh queued frame, or `I(ns=N)` for a requeued old frame.
  final Object? detail;
}

final class SdlMdlEffect extends SdlEffect {
  const SdlMdlEffect(this.verb);

  final Ax25ActionVerb verb;
}

/// One transition's record.
final class SdlDispatchRecord {
  SdlDispatchRecord({required this.event});

  final SdlEvent event;
  String transitionId = 'unhandled';
  String stateAfter = '';
  final List<SdlEffect> effects = <SdlEffect>[];
}

/// The result of posting one external event: its own transition and any
/// saved inputs replayed after it.
final class SdlPostResult {
  SdlDispatchRecord? root;
  final List<SdlDispatchRecord> replayed = <SdlDispatchRecord>[];
}

/// Why an SDL table lookup failed.
enum SdlTableErrorKind {
  noTransition,
  noGuardMatch,
  ambiguousTransition,
  unknownSubroutine,
  noSubroutinePath,
  ambiguousSubroutinePath,
}

/// Typed error for a table-determinism or missing-dispatch error.
final class SdlTableException implements Exception {
  const SdlTableException(this.kind, this.message);

  final SdlTableErrorKind kind;
  final String message;

  @override
  String toString() => 'SdlTableException(${kind.name}): $message';
}
