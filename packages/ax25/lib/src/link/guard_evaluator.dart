import 'package:ax25sdl/ax25sdl.dart';

import '../frame.dart';
import 'context.dart';
import 'event.dart';
import 'timer_scheduler.dart';

/// Evaluates a guard conjunction over typed [GuardTerm]s.
final class GuardEvaluator {
  GuardEvaluator(this._lookup);

  final bool Function(Ax25Guard atom) _lookup;

  bool evaluate(List<GuardTerm> guard) {
    for (final term in guard) {
      if (!evaluateTerm(term)) return false;
    }
    return true;
  }

  bool evaluateTerm(GuardTerm term) => switch (term) {
        GuardAtom(:final atom) => _lookup(atom),
        NegatedGuard(:final atom) => !_lookup(atom),
      };
}

/// Evaluates one closed-set guard atom against the context and trigger.
///
/// The switch has no default so a new or renamed atom in ax25sdl is a compile
/// error until it has a binding here.
bool evaluateGuardAtom(
  Ax25Guard atom,
  Ax25SessionContext ctx,
  LinkTimerScheduler scheduler,
  SdlEvent? trigger,
) {
  final frame = trigger?.frame;
  final incomingPollFinal = frame?.pollFinal ?? false;
  final incomingCommand = frame?.isCommand ?? false;
  final incomingResponse = frame?.isResponse ?? false;
  final mdl = ctx.mdl;

  switch (atom) {
    // Link-multiplexer atoms.
    case Ax25Guard.fcsOk:
      return true;
    case Ax25Guard.addressedToMe:
      return ctx.lm.addressedToMe;
    case Ax25Guard.amIToDigipeatFrame:
      return ctx.lm.amIToDigipeatFrame;
    case Ax25Guard.digipeatEnabled:
      return ctx.lm.digipeatEnabled;
    case Ax25Guard.requestorEqCurrentDl:
      return trigger?.requestor != null && trigger!.requestor == ctx.lm.currentDl;
    case Ax25Guard.requestorOnServedList:
      return trigger?.requestor != null && ctx.lm.servedList.contains(trigger!.requestor);

    // Management data-link atoms.
    case Ax25Guard.acGtNm201:
      return mdl.rc + 1 > mdl.nm201;
    case Ax25Guard.copNegotiationRequested:
      return mdl.copRequested;
    case Ax25Guard.copParameterFieldPresent:
      return mdl.copFieldPresent;
    case Ax25Guard.ofNegotiationRequested:
      return mdl.ofRequested;
    case Ax25Guard.ofParameterFieldPresent:
      return mdl.ofFieldPresent;
    case Ax25Guard.n1NotificationRequested:
      return mdl.n1Requested;
    case Ax25Guard.n1ParameterFieldPresent:
      return mdl.n1FieldPresent;
    case Ax25Guard.kNotificationRequested:
      return mdl.kRequested;
    case Ax25Guard.kParameterFieldPresent:
      return mdl.kFieldPresent;
    case Ax25Guard.n2NotificationRequested:
      return mdl.n2Requested;
    case Ax25Guard.n2ParameterFieldPresent:
      return mdl.n2FieldPresent;
    case Ax25Guard.t1NegotiationRequested:
      return mdl.t1Requested;
    case Ax25Guard.t1ParameterFieldPresent:
      return mdl.t1FieldPresent;
    case Ax25Guard.fullDuplexAcceptable:
      return mdl.fullDuplexAcceptable;
    case Ax25Guard.modulo128Acceptable:
      return mdl.modulo128Acceptable;
    case Ax25Guard.srejAcceptable:
      return mdl.srejAcceptable;
    case Ax25Guard.srejOrRejAcceptable:
      return mdl.srejOrRejAcceptable;
    case Ax25Guard.transmitN1Acceptable:
      return mdl.acceptTransmitN1;
    case Ax25Guard.transmitKAcceptable:
      return mdl.acceptTransmitK;
    case Ax25Guard.transmitT1Acceptable:
      return mdl.acceptTransmitT1;
    case Ax25Guard.transmitN2Acceptable:
      return mdl.acceptTransmitN2;
    case Ax25Guard.xidRejected:
      return frame != null && frame.type == Ax25FrameType.frmr;

    case Ax25Guard.nEq0:
      return true;
    case Ax25Guard.rLtP:
      return false;
    case Ax25Guard.digipeating:
      return false;
    case Ax25Guard.firstSegment:
      return false;
    case Ax25Guard.interrupted:
      return false;
    case Ax25Guard.nextSegment:
      return false;
    case Ax25Guard.priorityQueueEmpty:
      return true;
    case Ax25Guard.remainingSegmentsEqN:
      return false;
    case Ax25Guard.repeaterUp:
      return false;
    case Ax25Guard.segmentPidPresent:
      return false;
    case Ax25Guard.segmentHeaderPresent:
      return false;

    // Data-link flags and policy.
    case Ax25Guard.ownReceiverBusy:
      if (ctx.quirks.ax25Spec43DlFlowOffEntersBusy && trigger?.name == Ax25Event.dlFlowOffRequest) {
        return !ctx.ownReceiverBusy;
      }
      return ctx.ownReceiverBusy;
    case Ax25Guard.peerReceiverBusy:
      return ctx.peerReceiverBusy;
    case Ax25Guard.ackPending:
      return ctx.acknowledgePending;
    case Ax25Guard.rejectException:
      return ctx.rejectException;
    case Ax25Guard.layer3Initiated:
      return ctx.layer3Initiated;
    case Ax25Guard.srejEnabled:
      return ctx.srejEnabled;
    case Ax25Guard.version22:
      return ctx.isExtended;
    case Ax25Guard.srejectExceptionGt0:
      return ctx.srejExceptionCount > 0;
    case Ax25Guard.ableToEstablish:
      return ctx.acceptIncoming;

    // Sequence comparisons.
    case Ax25Guard.vsEqVa:
      return ctx.vs == ctx.va;
    case Ax25Guard.vsEqVaPlusK:
      final m = modulusOf(ctx);
      return ((ctx.vs - ctx.va + m) % m) >= effectiveWindow(ctx);
    case Ax25Guard.vsEqX:
      return ctx.x != null && ctx.vs == ctx.x;
    case Ax25Guard.nrEqVa:
      return frame != null && frame.nr == ctx.va;
    case Ax25Guard.nrEqVs:
      return frame != null && frame.nr == ctx.vs;
    case Ax25Guard.vsEqNr:
      return frame != null && ctx.vs == frame.nr;
    case Ax25Guard.nsEqVr:
      return frame != null && frame.ns == ctx.vr;
    case Ax25Guard.nsGtVrPlus1:
      if (frame == null || frame.ns == null) return false;
      final m = modulusOf(ctx);
      final diff = (frame.ns! - ctx.vr + m) % m;
      return diff > 1;
    case Ax25Guard.vrLtNsLtVrPlusK:
      if (frame == null || frame.ns == null) return false;
      final m = modulusOf(ctx);
      final offset = (frame.ns! - ctx.vr + m) % m;
      return offset > 0 && offset < effectiveWindow(ctx);
    case Ax25Guard.vaLeNrLeVs:
      if (frame == null || frame.nr == null) return false;
      final m = modulusOf(ctx);
      final span = (ctx.vs - ctx.va + m) % m;
      final nrDelta = (frame.nr! - ctx.va + m) % m;
      return nrDelta <= span;

    // Timer, retry and queue state.
    case Ax25Guard.t1Running:
      return scheduler.isRunning('T1');
    case Ax25Guard.rcEqN2:
      return ctx.rc == ctx.n2;
    case Ax25Guard.rcEq0:
      return ctx.rc == 0;
    case Ax25Guard.t1Expired:
      return ctx.t1HadExpired;
    case Ax25Guard.vrIFrameStored:
      return ctx.storedReceivedIFrames.containsKey(ctx.vr);
    case Ax25Guard.outOfSequenceFramesInReceiveBuffer:
      return ctx.storedReceivedIFrames.isNotEmpty;
    case Ax25Guard.mod128:
      return ctx.isExtended;
    case Ax25Guard.mod8:
      return !ctx.isExtended;

    // Frame-aware predicates.
    case Ax25Guard.pEq1:
      return incomingPollFinal;
    case Ax25Guard.fEq1:
      return incomingPollFinal;
    case Ax25Guard.pOrFEq1:
      return incomingPollFinal;
    case Ax25Guard.command:
      return incomingCommand;
    case Ax25Guard.response:
      return incomingResponse;
    case Ax25Guard.commandAndPEq1:
      return incomingCommand && incomingPollFinal;
    case Ax25Guard.responseAndFEq1:
      return incomingResponse && incomingPollFinal;
    case Ax25Guard.fEq1AndFrameEqRrOrFrameEqRnrOrFrameEqI:
      if (frame == null || !incomingPollFinal) return false;
      return frame.type == Ax25FrameType.i || frame.type == Ax25FrameType.rr || frame.type == Ax25FrameType.rnr;
    case Ax25Guard.infoFieldLengthLeN1AndContentIsOctetAligned:
      if (frame == null) return false;
      return frame.info.length <= ctx.n1;
  }
}

/// Compiles the closed set check: every enum member is covered above.
// ignore: unused_element
void _assertExhaustiveGuard(Ax25Guard atom) {
  switch (atom) {
    case Ax25Guard.acGtNm201:
    case Ax25Guard.copNegotiationRequested:
    case Ax25Guard.copParameterFieldPresent:
    case Ax25Guard.fcsOk:
    case Ax25Guard.fEq1:
    case Ax25Guard.fEq1AndFrameEqRrOrFrameEqRnrOrFrameEqI:
    case Ax25Guard.n1NotificationRequested:
    case Ax25Guard.n1ParameterFieldPresent:
    case Ax25Guard.n2NotificationRequested:
    case Ax25Guard.n2ParameterFieldPresent:
    case Ax25Guard.nEq0:
    case Ax25Guard.ofNegotiationRequested:
    case Ax25Guard.ofParameterFieldPresent:
    case Ax25Guard.pEq1:
    case Ax25Guard.pOrFEq1:
    case Ax25Guard.rcEq0:
    case Ax25Guard.rcEqN2:
    case Ax25Guard.rLtP:
    case Ax25Guard.srejAcceptable:
    case Ax25Guard.srejEnabled:
    case Ax25Guard.srejOrRejAcceptable:
    case Ax25Guard.t1Expired:
    case Ax25Guard.t1NegotiationRequested:
    case Ax25Guard.t1ParameterFieldPresent:
    case Ax25Guard.t1Running:
    case Ax25Guard.xidRejected:
    case Ax25Guard.ableToEstablish:
    case Ax25Guard.ackPending:
    case Ax25Guard.addressedToMe:
    case Ax25Guard.amIToDigipeatFrame:
    case Ax25Guard.command:
    case Ax25Guard.commandAndPEq1:
    case Ax25Guard.digipeatEnabled:
    case Ax25Guard.digipeating:
    case Ax25Guard.firstSegment:
    case Ax25Guard.fullDuplexAcceptable:
    case Ax25Guard.infoFieldLengthLeN1AndContentIsOctetAligned:
    case Ax25Guard.interrupted:
    case Ax25Guard.kNotificationRequested:
    case Ax25Guard.kParameterFieldPresent:
    case Ax25Guard.layer3Initiated:
    case Ax25Guard.mod128:
    case Ax25Guard.modulo128Acceptable:
    case Ax25Guard.nextSegment:
    case Ax25Guard.nrEqVa:
    case Ax25Guard.nrEqVs:
    case Ax25Guard.nsEqVr:
    case Ax25Guard.nsGtVrPlus1:
    case Ax25Guard.outOfSequenceFramesInReceiveBuffer:
    case Ax25Guard.ownReceiverBusy:
    case Ax25Guard.peerReceiverBusy:
    case Ax25Guard.priorityQueueEmpty:
    case Ax25Guard.rejectException:
    case Ax25Guard.remainingSegmentsEqN:
    case Ax25Guard.repeaterUp:
    case Ax25Guard.requestorEqCurrentDl:
    case Ax25Guard.requestorOnServedList:
    case Ax25Guard.response:
    case Ax25Guard.responseAndFEq1:
    case Ax25Guard.segmentPidPresent:
    case Ax25Guard.segmentHeaderPresent:
    case Ax25Guard.srejectExceptionGt0:
    case Ax25Guard.transmitN1Acceptable:
    case Ax25Guard.transmitN2Acceptable:
    case Ax25Guard.transmitT1Acceptable:
    case Ax25Guard.transmitKAcceptable:
    case Ax25Guard.vaLeNrLeVs:
    case Ax25Guard.version22:
    case Ax25Guard.vrIFrameStored:
    case Ax25Guard.vrLtNsLtVrPlusK:
    case Ax25Guard.vsEqX:
    case Ax25Guard.vsEqNr:
    case Ax25Guard.vsEqVa:
    case Ax25Guard.vsEqVaPlusK:
    case Ax25Guard.mod8:
      return;
  }
}
