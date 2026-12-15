import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';

import '../callsign.dart';
import '../xid.dart';
import 'event.dart';
import 'quirks.dart';

/// One I-frame payload and its PID.
final class IFrameData {
  const IFrameData(this.data, this.pid);

  final Uint8List data;
  final int pid;
}

/// One entry on the data-link I-frame queue.
final class IFrameEntry {
  const IFrameEntry(this.data, this.pid, {this.originalNs, this.digipeaters = const []});

  final Uint8List data;
  final int pid;
  final int? originalNs;
  final List<Callsign> digipeaters;
}

/// Mutable management-data-link negotiation state.
///
/// A separate context is used for the MDL machine so its RC and TM201 never
/// collide with the data link. Negotiated parameters are copied back to the
/// data-link context after the exchange.
final class MdlState {
  int nm201 = 10;
  int rc = 0;

  bool copRequested = true;
  bool ofRequested = true;
  bool n1Requested = true;
  bool kRequested = true;
  bool n2Requested = true;
  bool t1Requested = true;

  bool acceptTransmitN1 = true;
  bool acceptTransmitK = true;
  bool acceptTransmitT1 = true;
  bool acceptTransmitN2 = true;

  bool canFullDuplex = false;
  bool canModulo128 = false;
  bool canSrej = false;
  bool canSrejReject = false;

  bool offerHalfDuplex = true;
  bool offerModulo128 = false;
  RejectMode offerReject = RejectMode.implicit;

  int defaultN1 = 256;
  int defaultK = 4;
  int defaultT1Ms = 3000;
  int defaultN2 = 10;

  int rxN1 = 256;
  int rxK = 4;
  int rxT1Ms = 3000;
  int rxN2 = 10;

  ClassesOfProcedures? commandCop;
  HdlcOptionalFunctions? commandOf;
  int? commandN1Bits;
  int? commandK;
  int? commandT1Ms;
  int? commandN2;

  ClassesOfProcedures? responseCop;
  HdlcOptionalFunctions? responseOf;
  int? responseN1Bits;
  int? responseK;
  int? responseT1Ms;
  int? responseN2;

  XidParameters? received;
  Uint8List? lastCommandInfo;

  void resetFields() {
    commandCop = null;
    commandOf = null;
    commandN1Bits = null;
    commandK = null;
    commandT1Ms = null;
    commandN2 = null;
    responseCop = null;
    responseOf = null;
    responseN1Bits = null;
    responseK = null;
    responseT1Ms = null;
    responseN2 = null;
  }

  XidParameters commandParameters() => XidParameters(
        classesOfProcedures: commandCop,
        hdlcOptionalFunctions: commandOf,
        iFieldLengthRxBits: commandN1Bits,
        windowSizeRx: commandK,
        ackTimerMillis: commandT1Ms,
        retries: commandN2,
      );

  XidParameters responseParameters() => XidParameters(
        classesOfProcedures: responseCop,
        hdlcOptionalFunctions: responseOf,
        iFieldLengthRxBits: responseN1Bits,
        windowSizeRx: responseK,
        ackTimerMillis: responseT1Ms,
        retries: responseN2,
      );

  bool get copFieldPresent => received?.classesOfProcedures != null;
  bool get ofFieldPresent => received?.hdlcOptionalFunctions != null;
  bool get n1FieldPresent => received?.iFieldLengthRxBits != null;
  bool get kFieldPresent => received?.windowSizeRx != null;
  bool get t1FieldPresent => received?.ackTimerMillis != null;
  bool get n2FieldPresent => received?.retries != null;

  bool get fullDuplexAcceptable => canFullDuplex && received?.classesOfProcedures?.halfDuplex == false;
  bool get modulo128Acceptable => canModulo128 && (received?.hdlcOptionalFunctions?.modulo128 ?? false);
  bool get srejAcceptable {
    final mode = received?.hdlcOptionalFunctions?.reject;
    return canSrej && (mode == RejectMode.selective || mode == RejectMode.selectiveRejectReject);
  }

  bool get srejOrRejAcceptable =>
      canSrejReject && received?.hdlcOptionalFunctions?.reject == RejectMode.selectiveRejectReject;
}

/// One event queued for the link multiplexer.
final class LmQueueEntry {
  const LmQueueEntry(this.event, {this.client});

  final SdlEvent event;
  final int? client;
}

/// Link-multiplexer working state.
final class LinkMuxState {
  int? currentDl;
  final Set<int> servedList = <int>{};
  final List<LmQueueEntry> currentQueue = <LmQueueEntry>[];
  final List<LmQueueEntry> servedQueue = <LmQueueEntry>[];
  final List<LmQueueEntry> awaitingQueue = <LmQueueEntry>[];
  bool suspended = false;
  bool digipeatEnabled = false;
  bool addressedToMe = true;
  bool amIToDigipeatFrame = false;

  void clear() {
    currentDl = null;
    servedList.clear();
    currentQueue.clear();
    servedQueue.clear();
    awaitingQueue.clear();
  }
}

/// Mutable per-link state for the data-link and management state machines.
final class Ax25SessionContext {
  Ax25SessionContext({
    required this.local,
    required this.remote,
    this.quirks = Ax25SessionQuirks.defaults,
  });

  final Callsign local;
  final Callsign remote;

  Ax25SessionQuirks quirks;

  /// The session's configured digipeater path, in source-to-destination
  /// transmission order. Empty for a direct link.
  List<Callsign> digipeaters = const <Callsign>[];

  // Sequence variables and retry counter.
  int vs = 0;
  int va = 0;
  int vr = 0;
  int rc = 0;

  // Flags.
  bool ownReceiverBusy = false;
  bool peerReceiverBusy = false;
  bool acknowledgePending = false;
  bool rejectException = false;
  bool selectiveRejectException = false;
  int srejExceptionCount = 0;
  bool layer3Initiated = false;
  bool acceptIncoming = true;

  int? x;
  bool t1HadExpired = false;
  double t1RemainingWhenLastStoppedMs = 0;

  // Negotiated link parameters.
  int n1 = 256;
  int n2 = 10;
  int k = 4;

  /// The modulo-128 capability (SABME/extended arithmetic and frame coding).
  bool isExtended = false;

  /// The version 2.2 flag the SDL guard `version_2_2` reads. Packet.net and
  /// ax25-ts both bind `version_2_2` to their IsExtended/isExtended flag, and
  /// their XID negotiator assigns that from the agreed modulo; production
  /// actions here therefore keep [version22] equal to [isExtended]. The
  /// golden-trace harness seeds it separately from `modulo` for the ax25sdl
  /// reference interpreter's mod-8 SREJ traces.
  bool version22 = false;
  bool srejEnabled = false;
  bool segmenterReassemblerEnabled = false;
  bool halfDuplex = true;
  bool implicitReject = true;
  RejectMode rejectMode = RejectMode.implicit;
  int t2Ms = 3000;
  double srtMs = 3000;
  double t1vMs = 6000;

  // Queues and receive buffers.
  final List<IFrameEntry> iFrameQueue = <IFrameEntry>[];
  final Map<int, IFrameData> sentIFrames = <int, IFrameData>{};
  final Map<int, IFrameData> storedReceivedIFrames = <int, IFrameData>{};
  final Set<int> selectivelyRetransmittedSinceAck = <int>{};

  // Inputs held by an SDL save, in arrival order.
  final List<SdlEvent> heldEvents = <SdlEvent>[];

  // Last link state for this address, if the modem has given one.
  LinkStateEvent? linkState;

  // Seeded retry timeout from link state / transport.
  Duration? seededT1;

  // Hooks for the link multiplexer and MDL when this context belongs to them.
  MdlState mdl = MdlState();
  LinkMuxState lm = LinkMuxState();

  void resetSession() {
    vs = 0;
    va = 0;
    vr = 0;
    rc = 0;
    ownReceiverBusy = false;
    peerReceiverBusy = false;
    acknowledgePending = false;
    rejectException = false;
    selectiveRejectException = false;
    srejExceptionCount = 0;
    layer3Initiated = false;
    x = null;
    t1HadExpired = false;
    t1RemainingWhenLastStoppedMs = 0;
    iFrameQueue.clear();
    sentIFrames.clear();
    storedReceivedIFrames.clear();
    selectivelyRetransmittedSinceAck.clear();
  }
}

int modulusOf(Ax25SessionContext ctx) => ctx.isExtended ? 128 : 8;

int incrementSeq(Ax25SessionContext ctx, int value) => (value + 1) % modulusOf(ctx);

int decrementSeq(Ax25SessionContext ctx, int value) => (value + modulusOf(ctx) - 1) % modulusOf(ctx);

int effectiveWindow(Ax25SessionContext ctx) {
  final m = modulusOf(ctx);
  final window = ctx.quirks.ax25Spec13ClampSrejWindowToHalfModulus && ctx.srejEnabled
      ? (ctx.k < (m ~/ 2) ? ctx.k : (m ~/ 2))
      : ctx.k;
  final bound = m - 1;
  return window < bound ? window : bound;
}

bool isOutstanding(Ax25SessionContext ctx, int ns) {
  final m = modulusOf(ctx);
  final span = (ctx.vs - ctx.va + m) % m;
  final offset = (ns - ctx.va + m) % m;
  return offset < span;
}

void pruneAcknowledgedSentIFrames(Ax25SessionContext ctx) {
  if (ctx.sentIFrames.isEmpty) return;
  final stale = <int>[];
  for (final ns in ctx.sentIFrames.keys) {
    if (!isOutstanding(ctx, ns)) stale.add(ns);
  }
  for (final ns in stale) {
    ctx.sentIFrames.remove(ns);
  }
}

/// Reset the negotiated operating parameters from another context.
void copyNegotiatedParameters(Ax25SessionContext from, Ax25SessionContext to) {
  to.n1 = from.n1;
  to.n2 = from.n2;
  to.k = from.k;
  to.isExtended = from.isExtended;
  to.version22 = from.isExtended;
  to.srejEnabled = from.srejEnabled;
  to.implicitReject = from.implicitReject;
  to.halfDuplex = from.halfDuplex;
  to.rejectMode = from.rejectMode;
  to.t1vMs = from.t1vMs;
  to.srtMs = from.srtMs;
  to.segmenterReassemblerEnabled = from.segmenterReassemblerEnabled;
}

/// Copy current link parameters into the MDL context's receive/offer views.
void prepareMdlContext(Ax25SessionContext link, Ax25SessionContext mdlCtx) {
  final mdl = mdlCtx.mdl;
  mdlCtx.n1 = link.n1;
  mdlCtx.n2 = link.n2;
  mdlCtx.k = link.k;
  mdlCtx.isExtended = link.isExtended;
  mdlCtx.version22 = link.isExtended;
  mdlCtx.srejEnabled = link.srejEnabled;
  mdlCtx.implicitReject = link.implicitReject;
  mdlCtx.halfDuplex = link.halfDuplex;
  mdlCtx.rejectMode = link.rejectMode;
  mdlCtx.t1vMs = link.t1vMs;
  mdlCtx.srtMs = link.srtMs;
  mdlCtx.segmenterReassemblerEnabled = link.segmenterReassemblerEnabled;
  mdl.rc = 0;
  mdl.received = null;
  mdl.resetFields();
  mdl.nm201 = link.n2;
  mdl.rxN1 = link.n1;
  mdl.rxK = link.k;
  mdl.rxT1Ms = link.t1vMs.round();
  mdl.rxN2 = link.n2;
  mdl.canFullDuplex = !link.halfDuplex;
  mdl.canModulo128 = link.isExtended;
  mdl.canSrej = link.srejEnabled || link.isExtended;
  mdl.canSrejReject = false;
  mdl.offerHalfDuplex = !mdl.canFullDuplex;
  mdl.offerModulo128 = mdl.canModulo128;
  mdl.offerReject = link.isExtended || link.srejEnabled ? RejectMode.selective : RejectMode.implicit;
}
