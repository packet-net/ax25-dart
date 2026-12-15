import 'dart:typed_data';

import 'package:ax25sdl/ax25sdl.dart';

import '../callsign.dart';
import '../frame.dart';
import '../pid.dart';
import '../xid.dart';
import 'context.dart';
import 'event.dart';
import 'loop_executor.dart';
import 'quirks.dart';
import 'signals.dart';
import 'transition_context.dart';

/// Executes the closed set of SDL action verbs.
final class ActionDispatcher implements SdlActionExecutor {
  ActionDispatcher({
    required this.t3Ms,
    required this.tm201Ms,
    required this.onTimerExpiry,
    this.defaultSrtMs = 3000,
    this.initialT2Ms = 3000,
  });

  final Duration t3Ms;
  final Duration tm201Ms;
  final void Function(String name) onTimerExpiry;
  final double defaultSrtMs;
  final int initialT2Ms;

  @override
  void execute(List<ActionStep> steps, TransitionContext tx, String stateLabel) {
    for (final step in steps) {
      _executeVerb(step.verb, tx, stateLabel);
    }
  }

  void _executeVerb(Ax25ActionVerb originalVerb, TransitionContext tx, String stateLabel) {
    final ctx = tx.context;
    final sched = tx.scheduler;
    var verb = originalVerb;

    if (ctx.quirks.srejCommandIgnored && tx.event.name == Ax25Event.srejReceived && tx.event.frame?.isCommand == true) {
      switch (verb) {
        case Ax25ActionVerb.pushOldIFrameNROnQueue:
        case Ax25ActionVerb.pushFrameOnQueue:
        case Ax25ActionVerb.pushOnIFrameQueue:
        case Ax25ActionVerb.pushOnIFrameQueueNoteWordOrder:
        case Ax25ActionVerb.pushIFrameOnIQueue:
        case Ax25ActionVerb.lmDataRequest:
        case Ax25ActionVerb.stopT3:
        case Ax25ActionVerb.startT1:
        case Ax25ActionVerb.clearAcknowledgePending:
        case Ax25ActionVerb.invokeRetransmission:
          return;
        default:
          break;
      }
    }

    if (ctx.quirks.ax25Spec42SrejTargetsGap &&
        tx.event.name == Ax25Event.iReceived &&
        verb == Ax25ActionVerb.nRAssignNS) {
      verb = Ax25ActionVerb.nRAssignVR;
    }

    switch (verb) {
      // --- Flags -----------------------------------------------------
      case Ax25ActionVerb.setOwnReceiverBusy:
        ctx.ownReceiverBusy = true;
        return;
      case Ax25ActionVerb.clearOwnReceiverBusy:
        ctx.ownReceiverBusy = false;
        return;
      case Ax25ActionVerb.setPeerReceiverBusy:
        ctx.peerReceiverBusy = true;
        return;
      case Ax25ActionVerb.clearPeerReceiverBusy:
        ctx.peerReceiverBusy = false;
        return;
      case Ax25ActionVerb.setAcknowledgePending:
        ctx.acknowledgePending = true;
        return;
      case Ax25ActionVerb.clearAcknowledgePending:
        ctx.acknowledgePending = false;
        sched.cancel('T2');
        return;
      case Ax25ActionVerb.setLayer3Initiated:
        ctx.layer3Initiated = true;
        return;
      case Ax25ActionVerb.clearLayer3Initiated:
        ctx.layer3Initiated = false;
        return;
      case Ax25ActionVerb.setRejectException:
        ctx.rejectException = true;
        return;
      case Ax25ActionVerb.clearRejectCondition:
      case Ax25ActionVerb.clearRejectException:
        ctx.rejectException = false;
        return;
      case Ax25ActionVerb.clearSrejectCondition:
        ctx.selectiveRejectException = false;
        ctx.srejExceptionCount = 0;
        return;
      case Ax25ActionVerb.incrementSrejectException:
      case Ax25ActionVerb.srejectAssignSrejectPlus1:
        ctx.srejExceptionCount++;
        ctx.selectiveRejectException = true;
        return;
      case Ax25ActionVerb.decrementSrejectExceptionIf0:
        if (ctx.srejExceptionCount > 0) {
          ctx.srejExceptionCount--;
          if (ctx.srejExceptionCount == 0) ctx.selectiveRejectException = false;
        }
        return;
      case Ax25ActionVerb.clearExceptionConditions:
        tx.subroutines.invoke('Clear_Exception_Conditions', tx);
        return;

      // --- Timers ----------------------------------------------------
      case Ax25ActionVerb.startT1:
        sched.arm('T1', _ms(ctx.t1vMs), () => onTimerExpiry('T1'));
        return;
      case Ax25ActionVerb.startT3:
        sched.arm('T3', t3Ms, () => onTimerExpiry('T3'));
        return;
      case Ax25ActionVerb.stopT1:
        ctx.t1RemainingWhenLastStoppedMs = sched.timeRemaining('T1').inMilliseconds.toDouble();
        sched.cancel('T1');
        return;
      case Ax25ActionVerb.stopT3:
        sched.cancel('T3');
        return;
      case Ax25ActionVerb.startTm201:
        sched.arm('TM201', tm201Ms, () => onTimerExpiry('TM201'));
        return;
      case Ax25ActionVerb.stopTm201:
        sched.cancel('TM201');
        return;
      case Ax25ActionVerb.suspendAllLinkLayerTiming:
      case Ax25ActionVerb.suspendLinkLayerTiming:
        sched.suspendAll();
        return;
      case Ax25ActionVerb.resumeAllLinkLayerTiming:
      case Ax25ActionVerb.resumeLinkLayerTiming:
        sched.resumeAll();
        return;

      // --- Queue clears / discard no-ops ----------------------------
      case Ax25ActionVerb.discardIFrameQueue:
      case Ax25ActionVerb.discardFrameQueue:
      case Ax25ActionVerb.discardIQueueEntries:
      case Ax25ActionVerb.discardQueue:
        ctx.iFrameQueue.clear();
        return;
      case Ax25ActionVerb.discardIFrame:
      case Ax25ActionVerb.discardContentsOfIFrame:
      case Ax25ActionVerb.discardPrimitive:
      case Ax25ActionVerb.backtrack:
        return;

      // --- Version and link parameters ------------------------------
      case Ax25ActionVerb.setVersion22:
        ctx.version22 = true;
        ctx.isExtended = true;
        ctx.srejEnabled = true;
        ctx.implicitReject = false;
        ctx.rejectMode = RejectMode.selective;
        return;
      case Ax25ActionVerb.setVersion20:
        ctx.version22 = false;
        ctx.isExtended = false;
        ctx.srejEnabled = false;
        ctx.implicitReject = true;
        ctx.rejectMode = RejectMode.implicit;
        return;
      case Ax25ActionVerb.setVersion20Defaults:
        if (tx.hooks.onSetVersion20Defaults != null) {
          tx.hooks.onSetVersion20Defaults!(ctx);
        } else {
          ctx.halfDuplex = true;
          ctx.implicitReject = true;
          ctx.srejEnabled = false;
          ctx.version22 = false;
          ctx.isExtended = false;
          ctx.n1 = 256;
          ctx.k = 7;
          ctx.t1vMs = 3000;
          ctx.srtMs = 1500;
          ctx.n2 = 10;
          ctx.segmenterReassemblerEnabled = false;
          ctx.rejectMode = RejectMode.implicit;
        }
        return;
      case Ax25ActionVerb.setExtended:
        ctx.isExtended = true;
        ctx.version22 = true;
        return;
      case Ax25ActionVerb.setNormal:
        ctx.isExtended = false;
        ctx.version22 = false;
        return;
      case Ax25ActionVerb.setHalfDuplex:
        ctx.halfDuplex = true;
        return;
      case Ax25ActionVerb.setFullDuplex:
        ctx.halfDuplex = false;
        return;
      case Ax25ActionVerb.setFullOrHalfDuplex:
        ctx.mdl.offerHalfDuplex = !ctx.mdl.canFullDuplex;
        return;
      case Ax25ActionVerb.setImplicitReject:
        ctx.implicitReject = true;
        ctx.srejEnabled = false;
        ctx.rejectMode = RejectMode.implicit;
        return;
      case Ax25ActionVerb.setSelectiveReject:
        ctx.implicitReject = false;
        ctx.srejEnabled = true;
        ctx.rejectMode = RejectMode.selective;
        return;
      case Ax25ActionVerb.setSelectiveRejectReject:
        ctx.implicitReject = false;
        ctx.srejEnabled = true;
        ctx.rejectMode = RejectMode.selectiveRejectReject;
        return;
      case Ax25ActionVerb.moduloAssign8:
        ctx.isExtended = false;
        ctx.version22 = false;
        return;
      case Ax25ActionVerb.moduloAssign128:
        ctx.isExtended = true;
        ctx.version22 = true;
        return;
      case Ax25ActionVerb.n1Assign2048:
        ctx.n1 = 2048;
        return;
      case Ax25ActionVerb.kAssign8:
        ctx.k = 8;
        return;
      case Ax25ActionVerb.kAssign32:
        ctx.k = 32;
        return;
      case Ax25ActionVerb.t2Assign3000:
        ctx.t2Ms = initialT2Ms;
        return;
      case Ax25ActionVerb.n2Assign10:
        ctx.n2 = 10;
        return;
      case Ax25ActionVerb.srtAssignInitialDefault:
        ctx.srtMs = defaultSrtMs;
        return;
      case Ax25ActionVerb.t1vAssign2TimesSrt:
        ctx.t1vMs = ctx.srtMs * 2;
        return;
      case Ax25ActionVerb.nextT1Assign2TimesSrt:
        ctx.t1vMs = ctx.srtMs * 2;
        return;
      case Ax25ActionVerb.nextT1AssignRcTimes025PlusSrtTimes2:
        ctx.t1vMs = ctx.rc * 250 + ctx.srtMs * 2;
        ctx.t1HadExpired = false;
        return;
      case Ax25ActionVerb.srtAssign7Srt8PlusT18RemainingTimeOnT1WhenLastStopped8:
        var sample = ctx.t1vMs - ctx.t1RemainingWhenLastStoppedMs;
        if (sample < 0) sample = 0;
        final clean = ctx.t1RemainingWhenLastStoppedMs > 0;
        if (!ctx.quirks.ax25Spec41KarnSrtSampling || clean) {
          ctx.srtMs = 0.875 * ctx.srtMs + 0.125 * sample;
        }
        ctx.t1HadExpired = false;
        ctx.t1RemainingWhenLastStoppedMs = 0;
        return;

      // --- Sequence variables and retry counter ---------------------
      case Ax25ActionVerb.vSAssign0:
        ctx.vs = 0;
        return;
      case Ax25ActionVerb.vSAssignVSPlus1:
        ctx.vs = incrementSeq(ctx, ctx.vs);
        return;
      case Ax25ActionVerb.vRAssign0:
        ctx.vr = 0;
        return;
      case Ax25ActionVerb.vRAssignVRPlus1:
        ctx.vr = incrementSeq(ctx, ctx.vr);
        return;
      case Ax25ActionVerb.vAAssign0:
        ctx.va = 0;
        return;
      case Ax25ActionVerb.vAAssignNR:
        _advanceVa(ctx, _extractNr(tx));
        return;
      case Ax25ActionVerb.vSAssignNR:
        ctx.vs = _extractNr(tx);
        return;
      case Ax25ActionVerb.xAssignVS:
        ctx.x = ctx.vs;
        return;
      case Ax25ActionVerb.rcAssign0:
      case Ax25ActionVerb.avAssign0:
        ctx.rc = 0;
        return;
      case Ax25ActionVerb.rcAssign1:
        ctx.rc = 1;
        return;
      case Ax25ActionVerb.rcAssignRcPlus1:
        ctx.rc++;
        return;

      // --- Pending frame staging ------------------------------------
      case Ax25ActionVerb.nRAssignVR:
        tx.pending.nr = ctx.vr;
        return;
      case Ax25ActionVerb.nSAssignVS:
        tx.pending.ns = ctx.vs;
        return;
      case Ax25ActionVerb.nRAssignNS:
        tx.pending.nr = _extractNs(tx);
        return;
      case Ax25ActionVerb.fAssign0:
      case Ax25ActionVerb.pAssign0:
        tx.pending.pfBit = false;
        return;
      case Ax25ActionVerb.fAssign1:
      case Ax25ActionVerb.pAssign1:
        tx.pending.pfBit = true;
        return;
      case Ax25ActionVerb.fAssignP:
        tx.pending.pfBit = tx.event.frame?.pollFinal ?? false;
        return;

      // --- Supervisory frames ---------------------------------------
      case Ax25ActionVerb.rrCommand:
      case Ax25ActionVerb.rrCommandPEq0:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.rr, isCommand: true));
        return;
      case Ax25ActionVerb.rr:
      case Ax25ActionVerb.rrResponse:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.rr, isCommand: false));
        return;
      case Ax25ActionVerb.rnrCommand:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.rnr, isCommand: true));
        return;
      case Ax25ActionVerb.rnr:
      case Ax25ActionVerb.rnrResponse:
      case Ax25ActionVerb.rnrResponseFEq0:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.rnr, isCommand: false));
        return;
      case Ax25ActionVerb.rej:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.rej, isCommand: false));
        return;
      case Ax25ActionVerb.srej:
        tx.sendFrame(_buildSFrame(tx, Ax25FrameType.srej, isCommand: false));
        return;

      // --- Unnumbered frames ----------------------------------------
      case Ax25ActionVerb.ua:
      case Ax25ActionVerb.expeditedUa:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.ua, false, null));
        return;
      case Ax25ActionVerb.dm:
      case Ax25ActionVerb.expeditedDm:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.dm, false, null));
        return;
      case Ax25ActionVerb.dmFEq1:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.dm, false, true));
        return;
      case Ax25ActionVerb.dmResponseFEq0:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.dm, false, false));
        return;
      case Ax25ActionVerb.sabm:
      case Ax25ActionVerb.sabmPEqEq1:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.sabm, true, true));
        return;
      case Ax25ActionVerb.sabme:
      case Ax25ActionVerb.sabmePEq1:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.sabme, true, true));
        return;
      case Ax25ActionVerb.discPEq1:
        tx.sendFrame(_buildUFrame(tx, Ax25FrameType.disc, true, true));
        return;
      case Ax25ActionVerb.uiCommand:
        tx.sendFrame(_buildUiFrame(tx));
        return;
      case Ax25ActionVerb.iCommand:
        _emitIFrame(tx);
        return;

      // --- Upper-layer signals --------------------------------------
      case Ax25ActionVerb.dlConnectConfirm:
        tx.emitSignal(verb, const DataLinkSignal.connectConfirm());
        return;
      case Ax25ActionVerb.dlConnectIndication:
        tx.emitSignal(verb, const DataLinkSignal.connectIndication());
        return;
      case Ax25ActionVerb.dlDisconnectConfirm:
        tx.emitSignal(verb, const DataLinkSignal.disconnectConfirm());
        return;
      case Ax25ActionVerb.dlDisconnectIndication:
        tx.emitSignal(verb, const DataLinkSignal.disconnectIndication());
        return;
      case Ax25ActionVerb.dlDataIndication:
        tx.emitSignal(verb, _buildDataIndication(tx));
        return;
      case Ax25ActionVerb.dlUnitDataIndication:
        tx.emitSignal(verb, _buildUnitDataIndication(tx));
        return;
      case Ax25ActionVerb.dlErrorIndicationCD:
        tx.emitSignal(verb, const DataLinkSignal.error('C_D'));
        return;
      case Ax25ActionVerb.dlErrorIndicationD:
        tx.emitSignal(verb, const DataLinkSignal.error('D'));
        return;
      case Ax25ActionVerb.dlErrorIndicationA:
        tx.emitSignal(verb, const DataLinkSignal.error('A'));
        return;
      case Ax25ActionVerb.dlErrorIndicationE:
        tx.emitSignal(verb, const DataLinkSignal.error('E'));
        return;
      case Ax25ActionVerb.dlErrorIndicationF:
        tx.emitSignal(verb, const DataLinkSignal.error('F'));
        return;
      case Ax25ActionVerb.dlErrorIndicationG:
        tx.emitSignal(verb, const DataLinkSignal.error('G'));
        return;
      case Ax25ActionVerb.dlErrorIndicationI:
        tx.emitSignal(verb, const DataLinkSignal.error('I'));
        return;
      case Ax25ActionVerb.dlErrorIndicationJ:
        tx.emitSignal(verb, const DataLinkSignal.error('J'));
        return;
      case Ax25ActionVerb.dlErrorIndicationK:
        tx.emitSignal(verb, const DataLinkSignal.error('K'));
        return;
      case Ax25ActionVerb.dlErrorIndicationL:
        tx.emitSignal(verb, const DataLinkSignal.error('L'));
        return;
      case Ax25ActionVerb.dlErrorIndicationM:
        tx.emitSignal(verb, const DataLinkSignal.error('M'));
        return;
      case Ax25ActionVerb.dlErrorIndicationN:
        tx.emitSignal(verb, const DataLinkSignal.error('N'));
        return;
      case Ax25ActionVerb.dlErrorIndicationO:
        tx.emitSignal(verb, const DataLinkSignal.error('O'));
        return;
      case Ax25ActionVerb.dlErrorIndicationQ:
        tx.emitSignal(verb, const DataLinkSignal.error('Q'));
        return;
      case Ax25ActionVerb.dlErrorIndicationT:
        tx.emitSignal(verb, const DataLinkSignal.error('T'));
        return;
      case Ax25ActionVerb.dlErrorIndicationU:
        tx.emitSignal(verb, const DataLinkSignal.error('U'));
        return;
      case Ax25ActionVerb.dlErrorIndicationZ:
        tx.emitSignal(verb, const DataLinkSignal.error('Z'));
        return;
      case Ax25ActionVerb.dlErrorIndicationAdd:
        tx.emitSignal(verb, const DataLinkSignal.error('add'));
        return;

      // --- Data-link subroutine calls -------------------------------
      case Ax25ActionVerb.establishDataLink:
        tx.subroutines.invoke('Establish_Data_Link', tx);
        return;
      case Ax25ActionVerb.uiCheck:
        tx.subroutines.invoke('UI_Check', tx);
        return;
      case Ax25ActionVerb.checkIFrameAcknowledged:
        tx.subroutines.invoke('Check_I_Frame_Acknowledged', tx);
        return;
      case Ax25ActionVerb.checkNeedForResponse:
        tx.subroutines.invoke('Check_Need_for_Response', tx);
        return;
      case Ax25ActionVerb.invokeRetransmission:
        tx.subroutines.invoke('Invoke_Retransmission', tx);
        return;
      case Ax25ActionVerb.transmitEnquiry:
      case Ax25ActionVerb.transmitEnquery:
        tx.subroutines.invoke('Transmit_Enquiry', tx);
        return;
      case Ax25ActionVerb.nRErrorRecovery:
      case Ax25ActionVerb.nRRecovery:
        tx.subroutines.invoke('N_r_Error_Recovery', tx);
        return;
      case Ax25ActionVerb.selectT1Value:
        tx.subroutines.invoke('Select_T1_Value', tx);
        return;
      case Ax25ActionVerb.enquiryResponseF1:
        tx.subroutines.invoke('Enquiry_Response_F_1', tx);
        return;
      case Ax25ActionVerb.enquiryResponseFEq0:
        tx.subroutines.invoke('Enquiry Response (F = 0)', tx);
        return;

      // --- Queue and retransmission internals -----------------------
      case Ax25ActionVerb.pushOnIFrameQueueNoteWordOrder:
      case Ax25ActionVerb.pushOnIFrameQueue:
      case Ax25ActionVerb.pushIFrameOnIQueue:
      case Ax25ActionVerb.pushFrameOnQueue:
        _pushFreshIFrame(tx, verb);
        return;
      case Ax25ActionVerb.pushOldIFrameNROnQueue:
        _pushOldIFrameNr(tx);
        return;
      case Ax25ActionVerb.pushOldIFrameOntoQueue:
        _pushOldIFrameAt(tx, tx.context.vs);
        return;
      case Ax25ActionVerb.saveContentsOfIFrame:
        _saveContentsOfIFrame(tx);
        return;
      case Ax25ActionVerb.retrieveStoredVRIFrame:
        _retrieveStoredVrIFrame(tx);
        return;

      // --- Link-multiplexer callbacks and queues --------------------
      case Ax25ActionVerb.lmDataRequest:
        tx.recordLm(verb);
        return;
      case Ax25ActionVerb.lmReleaseRequest:
        tx.recordLm(verb);
        return;
      case Ax25ActionVerb.lmSeizeRequest:
        tx.recordLm(verb);
        final grantNow = tx.hooks.onLmSeizeRequest?.call() ?? false;
        if (grantNow) {
          tx.postEvent(const SdlEvent(Ax25Event.lmSeizeConfirm));
        }
        return;
      case Ax25ActionVerb.phSiezeRequest:
        tx.hooks.onPhSeizeRequest?.call();
        return;
      case Ax25ActionVerb.phReleaseRequest:
        tx.hooks.onPhReleaseRequest?.call();
        return;
      case Ax25ActionVerb.phDataRequest:
        final frame = tx.event.frame;
        if (frame != null) tx.hooks.onPhDataRequest?.call(frame, expedited: false);
        return;
      case Ax25ActionVerb.phExpeditedDataRequest:
        final frame = tx.event.frame;
        if (frame != null) tx.hooks.onPhDataRequest?.call(frame, expedited: true);
        return;
      case Ax25ActionVerb.lmSiezeConfirm:
        tx.hooks.onLmSeizeConfirm?.call();
        return;
      case Ax25ActionVerb.lmDataIndicationNote1:
        final frame = tx.event.frame;
        if (frame != null) tx.hooks.onLmDataIndication?.call(frame);
        return;
      case Ax25ActionVerb.frameReceived:
        tx.subroutines.invoke('Frame_Received', tx);
        return;
      case Ax25ActionVerb.finishCurrentTransmission:
        tx.subroutines.invoke('Finish_Current_Transmission', tx);
        return;
      case Ax25ActionVerb.queueEvent:
        tx.subroutines.invoke('Queue_Event', tx);
        return;
      case Ax25ActionVerb.currentDlAssignRequestingDl:
        ctx.lm.currentDl = tx.event.requestor;
        return;
      case Ax25ActionVerb.currentDlAssignNull:
        ctx.lm.currentDl = null;
        return;
      case Ax25ActionVerb.clearServedDlList:
        ctx.lm.servedList.clear();
        return;
      case Ax25ActionVerb.placeCurrentDlOnServedList:
        if (ctx.lm.currentDl != null) ctx.lm.servedList.add(ctx.lm.currentDl!);
        return;
      case Ax25ActionVerb.moveAllEventsInServedQueueToAwaitingQueue:
        ctx.lm.awaitingQueue.addAll(ctx.lm.servedQueue);
        ctx.lm.servedQueue.clear();
        return;
      case Ax25ActionVerb.moveAllEventsSubmittedByCurrentDlToCurrentQueue:
        final current = ctx.lm.currentDl;
        final movedFromAwaiting = ctx.lm.awaitingQueue.where((e) => e.client == current).toList();
        ctx.lm.awaitingQueue.removeWhere((e) => e.client == current);
        final movedFromServed = ctx.lm.servedQueue.where((e) => e.client == current).toList();
        ctx.lm.servedQueue.removeWhere((e) => e.client == current);
        final includeEvent = tx.event.name != Ax25Event.lmSeizeRequest && tx.event.name != Ax25Event.lmReleaseRequest;
        if (includeEvent) {
          ctx.lm.currentQueue.add(LmQueueEntry(tx.event, client: tx.event.requestor));
        }
        ctx.lm.currentQueue
          ..addAll(movedFromAwaiting)
          ..addAll(movedFromServed);
        return;
      case Ax25ActionVerb.popAllFramesOffCurrentQueueAndOntoServedQueue:
        ctx.lm.servedQueue.addAll(ctx.lm.currentQueue);
        ctx.lm.currentQueue.clear();
        return;
      case Ax25ActionVerb.pushOnCurrentQueue:
        ctx.lm.currentQueue.add(LmQueueEntry(tx.event, client: tx.event.requestor));
        return;
      case Ax25ActionVerb.pushOnAwaitingQueue:
        ctx.lm.awaitingQueue.add(LmQueueEntry(tx.event, client: tx.event.requestor));
        return;
      case Ax25ActionVerb.pushOnServedQueue:
        ctx.lm.servedQueue.add(LmQueueEntry(tx.event, client: tx.event.requestor));
        return;
      case Ax25ActionVerb.replaceOnCurrentQueue:
        ctx.lm.currentQueue.insert(0, LmQueueEntry(tx.event, client: tx.event.requestor));
        return;

      // --- Management data link -------------------------------------
      case Ax25ActionVerb.mdlNegotiateRequest:
        tx.hooks.onMdlNegotiateRequest?.call();
        return;
      case Ax25ActionVerb.mdlNegotiateConfirm:
        tx.emitMdl(verb, const MdlSignal.negotiateConfirm());
        return;
      case Ax25ActionVerb.mdlErrorIndicateA:
        tx.emitMdl(verb, const MdlSignal.error('A'));
        return;
      case Ax25ActionVerb.mdlErrorIndicateB:
        tx.emitMdl(verb, const MdlSignal.error('B'));
        return;
      case Ax25ActionVerb.mdlErrorIndicateC:
        tx.emitMdl(verb, const MdlSignal.error('C'));
        return;
      case Ax25ActionVerb.mdlErrorIndicateD:
        tx.emitMdl(verb, const MdlSignal.error('D'));
        return;
      case Ax25ActionVerb.mdlErrorIndicateE:
        tx.emitMdl(verb, const MdlSignal.error('E'));
        return;
      case Ax25ActionVerb.xidCommand:
        _sendXidCommand(tx);
        return;
      case Ax25ActionVerb.retransmitXidCommand:
        final info = ctx.mdl.lastCommandInfo;
        if (info != null) {
          tx.sendFrame(
            Ax25Frame.xid(
              destination: ctx.remote,
              source: ctx.local,
              digipeaters: _framePath(tx),
              info: info,
              isCommand: true,
              pollFinal: true,
            ),
          );
        }
        return;
      case Ax25ActionVerb.xidResponse:
        _sendXidResponse(tx);
        return;
      case Ax25ActionVerb.initiateClassesOfProceduresNegotiation:
        tx.subroutines.invoke('Initiate Classes of Procedures Negotiation', tx);
        return;
      case Ax25ActionVerb.classesOfProceduresNegotiationResponse:
        tx.subroutines.invoke('Classes of Procedures Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeClassesOfProceduresNegotiation:
        tx.subroutines.invoke('Complete Classes of Procedures Negotiation', tx);
        return;
      case Ax25ActionVerb.initiateOptionalFunctionsNegotiation:
        tx.subroutines.invoke('Initiate Optional Functions Negotiation', tx);
        return;
      case Ax25ActionVerb.optionalFunctionsNegotiationResponse:
        tx.subroutines.invoke('Optional Functions Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeOptionalFunctionsNegotiation:
        tx.subroutines.invoke('Complete Optional Functions Negotiation', tx);
        return;
      case Ax25ActionVerb.initiateN1Negotiation:
        tx.subroutines.invoke('Initiate N1 Negotiation', tx);
        return;
      case Ax25ActionVerb.n1NegotiationResponse:
        tx.subroutines.invoke('N1 Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeN1Negotiation:
        tx.subroutines.invoke('Complete N1 Negotiation', tx);
        return;
      case Ax25ActionVerb.initiateWindowNegotiation:
        tx.subroutines.invoke('Initiate Window Negotiation', tx);
        return;
      case Ax25ActionVerb.windowNegotiationResponse:
        tx.subroutines.invoke('Window Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeWindowNegotiation:
        tx.subroutines.invoke('Complete Window Negotiation', tx);
        return;
      case Ax25ActionVerb.initiateRetryNegotiation:
        tx.subroutines.invoke('Initiate Retry Negotiation', tx);
        return;
      case Ax25ActionVerb.retryNegotiationResponse:
        tx.subroutines.invoke('Retry Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeRetryNegotiation:
        tx.subroutines.invoke('Complete Retry Negotiation', tx);
        return;
      case Ax25ActionVerb.initiateT1Negotiation:
        tx.subroutines.invoke('Initiate T1 Negotiation', tx);
        return;
      case Ax25ActionVerb.t1NegotiationResponse:
        tx.subroutines.invoke('T1 Negotiation Response', tx);
        return;
      case Ax25ActionVerb.completeT1Negotiation:
        tx.subroutines.invoke('Complete T1 Negotiation', tx);
        return;
      case Ax25ActionVerb.selectRequiredFunctions:
        ctx.mdl.offerModulo128 = ctx.mdl.canModulo128;
        ctx.mdl.offerReject = ctx.mdl.canSrejReject
            ? RejectMode.selectiveRejectReject
            : (ctx.mdl.canSrej ? RejectMode.selective : RejectMode.implicit);
        return;
      case Ax25ActionVerb.addReceiveCopParameterFieldToXidCommand:
        ctx.mdl.commandCop = ClassesOfProcedures(halfDuplex: ctx.mdl.offerHalfDuplex);
        return;
      case Ax25ActionVerb.addReceiveCopParameterFieldToXidResponse:
        ctx.mdl.responseCop = ClassesOfProcedures(halfDuplex: ctx.halfDuplex);
        return;
      case Ax25ActionVerb.addReceiveOfParameterFieldToXidCommand:
        ctx.mdl.commandOf = HdlcOptionalFunctions(
          reject: ctx.mdl.offerReject,
          modulo128: ctx.mdl.offerModulo128,
          srejMultiframe: ctx.mdl.offerReject != RejectMode.implicit,
          segmenterReassembler: ctx.segmenterReassemblerEnabled,
        );
        return;
      case Ax25ActionVerb.addReceiveOfParameterFieldToXidResponse:
        ctx.mdl.responseOf = HdlcOptionalFunctions(
          reject: ctx.rejectMode,
          modulo128: ctx.isExtended,
          srejMultiframe: ctx.srejEnabled || ctx.rejectMode == RejectMode.selectiveRejectReject,
          segmenterReassembler: ctx.segmenterReassemblerEnabled,
        );
        return;
      case Ax25ActionVerb.addReceiveN1ParameterFieldToXidCommand:
        ctx.mdl.commandN1Bits = ctx.mdl.rxN1 * 8;
        return;
      case Ax25ActionVerb.addReceiveN1ParameterFieldToXidResponse:
        ctx.mdl.responseN1Bits = ctx.mdl.rxN1 * 8;
        return;
      case Ax25ActionVerb.addReceiveKParameterFieldToXidCommand:
        ctx.mdl.commandK = ctx.mdl.rxK;
        return;
      case Ax25ActionVerb.addReceiveKParameterFieldToXidResponse:
        ctx.mdl.responseK = ctx.mdl.rxK;
        return;
      case Ax25ActionVerb.addReceiveT1ParameterFieldToXidCommand:
        ctx.mdl.commandT1Ms = ctx.mdl.rxT1Ms;
        return;
      case Ax25ActionVerb.addReceiveT1ParameterFieldToXidResponse:
        ctx.mdl.responseT1Ms = ctx.mdl.rxT1Ms;
        return;
      case Ax25ActionVerb.addReceiveN2ParameterFieldToXidCommand:
        ctx.mdl.commandN2 = ctx.mdl.rxN2;
        return;
      case Ax25ActionVerb.addReceiveN2ParameterFieldToXidResponse:
        ctx.mdl.responseN2 = ctx.mdl.rxN2;
        return;
      case Ax25ActionVerb.acceptTransmitN1FromXidCommand:
      case Ax25ActionVerb.acceptReceiveN1FromXidResponse:
        final peer = tx.event.xid?.iFieldLengthRxOctets;
        if (peer != null) ctx.n1 = peer < ctx.n1 ? peer : ctx.n1;
        return;
      case Ax25ActionVerb.acceptTransmitKFromXidCommand:
      case Ax25ActionVerb.acceptReceiveKFromXidResponse:
        final peer = tx.event.xid?.windowSizeRx;
        if (peer != null) ctx.k = peer < ctx.k ? peer : ctx.k;
        return;
      case Ax25ActionVerb.acceptTransmitT1FromXidCommand:
      case Ax25ActionVerb.acceptReceiveT1FromXidResponse:
        final peer = tx.event.xid?.ackTimerMillis;
        if (peer != null) {
          ctx.t1vMs = peer > ctx.t1vMs ? peer.toDouble() : ctx.t1vMs;
          ctx.srtMs = ctx.t1vMs / 2;
        }
        return;
      case Ax25ActionVerb.acceptTransmitN2FromXidCommand:
      case Ax25ActionVerb.acceptReceiveN2FromXidResponse:
        final peer = tx.event.xid?.retries;
        if (peer != null) ctx.n2 = peer > ctx.n2 ? peer : ctx.n2;
        return;
      case Ax25ActionVerb.setTransmitN1ToDefault:
      case Ax25ActionVerb.setReceiveN1ToDefault:
        ctx.n1 = ctx.mdl.defaultN1;
        return;
      case Ax25ActionVerb.setTransmitKToDefault:
      case Ax25ActionVerb.setReceiveKToDefault:
        ctx.k = ctx.mdl.defaultK;
        return;
      case Ax25ActionVerb.setTransmitT1ToDefault:
      case Ax25ActionVerb.setReceiveT1ToDefault:
        ctx.t1vMs = ctx.mdl.defaultT1Ms.toDouble();
        ctx.srtMs = ctx.t1vMs / 2;
        return;
      case Ax25ActionVerb.setTransmitN2ToDefault:
      case Ax25ActionVerb.setReceiveN2ToDefault:
        ctx.n2 = ctx.mdl.defaultN2;
        return;
      case Ax25ActionVerb.setSegmentorOff:
        ctx.segmenterReassemblerEnabled = false;
        return;
      case Ax25ActionVerb.setHasBeenDigipeatedFlagInFrame:
        return;

      // --- Verbs belonging to machines not implemented here ---------
      case Ax25ActionVerb.accumulateFirstSegment:
      case Ax25ActionVerb.acquisition:
      case Ax25ActionVerb.acuisition:
      case Ax25ActionVerb.addFrameToPriorityQueue:
      case Ax25ActionVerb.addToNormalQueue:
      case Ax25ActionVerb.addToPriorityQueue:
      case Ax25ActionVerb.allocateBuffersForAllSegments:
      case Ax25ActionVerb.assembleLastSegmentToPrevious:
      case Ax25ActionVerb.assembleThisSegmentToPrevious:
      case Ax25ActionVerb.clearDigipeating:
      case Ax25ActionVerb.clearInterrupted:
      case Ax25ActionVerb.clearRepeaterUp:
      case Ax25ActionVerb.discardAllAccumulatedSegments:
      case Ax25ActionVerb.discardErroneousPrimitive:
      case Ax25ActionVerb.discardSegment:
      case Ax25ActionVerb.freeAllAllocatedBuffers:
      case Ax25ActionVerb.hwDataRequest:
      case Ax25ActionVerb.hwToffRequest:
      case Ax25ActionVerb.hwTonRequest:
      case Ax25ActionVerb.nAssignRemainingSegmentNumber:
      case Ax25ActionVerb.phBusyIndication:
      case Ax25ActionVerb.phDataIndication:
      case Ax25ActionVerb.phQuietIndication:
      case Ax25ActionVerb.phSeizeConfirm:
      case Ax25ActionVerb.rAssignRandomNumberInRange0To255:
      case Ax25ActionVerb.restartTr210:
      case Ax25ActionVerb.resumeProcessingNormalQueue:
      case Ax25ActionVerb.resumeProcessingPriorityQueue:
      case Ax25ActionVerb.sendUnmodifiedPrimitive:
      case Ax25ActionVerb.setDigipeater:
      case Ax25ActionVerb.setDigipeating:
      case Ax25ActionVerb.setInterrupted:
      case Ax25ActionVerb.setRepeaterUp:
      case Ax25ActionVerb.setDigipeatingBracketed:
      case Ax25ActionVerb.startT100:
      case Ax25ActionVerb.startT101:
      case Ax25ActionVerb.startT102:
      case Ax25ActionVerb.startT103:
      case Ax25ActionVerb.startT104:
      case Ax25ActionVerb.startT105:
      case Ax25ActionVerb.startT106:
      case Ax25ActionVerb.startT106T108:
      case Ax25ActionVerb.startT107:
      case Ax25ActionVerb.startTr210:
      case Ax25ActionVerb.startTransmitter:
      case Ax25ActionVerb.startT100Bracketed:
      case Ax25ActionVerb.stopAllTimerExceptT100:
      case Ax25ActionVerb.stopAllTimers:
      case Ax25ActionVerb.stopT106:
      case Ax25ActionVerb.stopT107:
      case Ax25ActionVerb.stopTr210:
      case Ax25ActionVerb.stsrtT103:
      case Ax25ActionVerb.suspendAllQueueProcessing:
      case Ax25ActionVerb.suspendPriorityAndNormalQueueProcessing:
      case Ax25ActionVerb.suspendProcessingPriorityQueue:
      case Ax25ActionVerb.turnOffTransmitter:
      case Ax25ActionVerb.startT108:
        throw UnsupportedError('SDL action verb ${originalVerb.canonical} is not implemented in this link');
    }
  }
}

Duration _ms(double milliseconds) => Duration(milliseconds: milliseconds.round());

List<Callsign> _framePath(TransitionContext tx) {
  final frame = tx.event.frame;
  if (frame != null && frame.digipeaters.isNotEmpty) return frame.reversePath;
  if (tx.event.digipeaters != null) return tx.event.digipeaters!;
  return tx.context.digipeaters;
}

int _requirePendingNr(TransitionContext tx) {
  final nr = tx.pending.nr;
  if (nr == null) {
    throw StateError('${tx.event.name.canonical}: frame emission has no staged N(r)');
  }
  return nr;
}

int _requirePendingNs(TransitionContext tx) {
  final ns = tx.pending.ns;
  if (ns == null) {
    throw StateError('${tx.event.name.canonical}: frame emission has no staged N(s)');
  }
  return ns;
}

Ax25Frame _buildSFrame(TransitionContext tx, Ax25FrameType type, {required bool isCommand}) {
  final ctx = tx.context;
  final nr = _requirePendingNr(tx);
  final pf = tx.pending.pfBit ?? false;
  final digipeaters = _framePath(tx);
  switch (type) {
    case Ax25FrameType.rr:
      return Ax25Frame.rr(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pf,
        extended: ctx.isExtended,
      );
    case Ax25FrameType.rnr:
      return Ax25Frame.rnr(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pf,
        extended: ctx.isExtended,
      );
    case Ax25FrameType.rej:
      return Ax25Frame.rej(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pf,
        extended: ctx.isExtended,
      );
    case Ax25FrameType.srej:
      return Ax25Frame.srej(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        nr: nr,
        isCommand: isCommand,
        pollFinal: pf,
        extended: ctx.isExtended,
      );
    default:
      throw ArgumentError('not a supervisory frame type: $type');
  }
}

Ax25Frame _buildUFrame(TransitionContext tx, Ax25FrameType type, bool isCommand, bool? pfOverride) {
  final ctx = tx.context;
  final digipeaters = _framePath(tx);
  final pf = pfOverride ?? tx.pending.pfBit ?? false;
  switch (type) {
    case Ax25FrameType.sabm:
      return Ax25Frame.sabm(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        pollFinal: pfOverride ?? true,
      );
    case Ax25FrameType.sabme:
      return Ax25Frame.sabme(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        pollFinal: pfOverride ?? true,
      );
    case Ax25FrameType.disc:
      return Ax25Frame.disc(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        pollFinal: pfOverride ?? true,
      );
    case Ax25FrameType.ua:
      return Ax25Frame.ua(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        pollFinal: pf,
      );
    case Ax25FrameType.dm:
      return Ax25Frame.dm(
        destination: ctx.remote,
        source: ctx.local,
        digipeaters: digipeaters,
        pollFinal: pf,
      );
    default:
      throw ArgumentError('not an unnumbered control frame type: $type');
  }
}

Ax25Frame _buildUiFrame(TransitionContext tx) {
  final ctx = tx.context;
  final data = tx.event.data;
  if (data == null) {
    throw StateError('UI Command requires a payload');
  }
  return Ax25Frame.ui(
    destination: ctx.remote,
    source: ctx.local,
    digipeaters: _framePath(tx),
    info: data,
    pid: tx.event.pid ?? Ax25Pid.noLayer3,
    isCommand: true,
    pollFinal: tx.pending.pfBit ?? false,
  );
}

void _emitIFrame(TransitionContext tx) {
  final ctx = tx.context;
  final data = tx.event.data;
  if (data == null) {
    throw StateError('I Command requires a payload');
  }
  final ns = _requirePendingNs(tx);
  final nr = _requirePendingNr(tx);
  final pf = tx.pending.pfBit ?? false;
  final pid = tx.event.pid ?? Ax25Pid.noLayer3;
  tx.sendFrame(
    Ax25Frame.i(
      destination: ctx.remote,
      source: ctx.local,
      digipeaters: _framePath(tx),
      nr: nr,
      ns: ns,
      info: data,
      pid: pid,
      pollFinal: pf,
      extended: ctx.isExtended,
    ),
  );
  ctx.sentIFrames[ns] = IFrameData(Uint8List.fromList(data), pid);
  ctx.selectivelyRetransmittedSinceAck.remove(ns);
}

void _advanceVa(Ax25SessionContext ctx, int newVa) {
  final previous = ctx.va;
  ctx.va = newVa;
  if (ctx.va != previous) {
    ctx.selectivelyRetransmittedSinceAck.clear();
    pruneAcknowledgedSentIFrames(ctx);
  }
}

int _extractNr(TransitionContext tx) {
  final nr = tx.event.frame?.nr;
  if (nr == null) throw StateError('${tx.event.name.canonical} has no N(r)');
  return nr;
}

int _extractNs(TransitionContext tx) {
  final ns = tx.event.frame?.ns;
  if (ns == null) throw StateError('${tx.event.name.canonical} has no N(s)');
  return ns;
}

void _pushFreshIFrame(TransitionContext tx, Ax25ActionVerb verb) {
  final data = tx.event.data;
  if (data == null) {
    throw StateError('${verb.canonical} requires a payload');
  }
  final pid = tx.event.pid ?? Ax25Pid.noLayer3;
  final path = tx.event.digipeaters ?? tx.context.digipeaters;
  final entry = IFrameEntry(
    Uint8List.fromList(data),
    pid,
    digipeaters: List<Callsign>.unmodifiable(path),
  );
  // DL_DATA_request joins the tail. A fresh frame pushed back after popping
  // (peer busy or window full) re-enters at the head of the fresh entries,
  // after any old retransmissions already queued.
  if (tx.event.name == Ax25Event.iFramePopsOffQueue) {
    var index = 0;
    while (index < tx.context.iFrameQueue.length && tx.context.iFrameQueue[index].originalNs != null) {
      index++;
    }
    tx.context.iFrameQueue.insert(index, entry);
  } else {
    tx.context.iFrameQueue.add(entry);
  }
  tx.recordInternal(verb, detail: Uint8List.fromList(data));
}

void _pushOldIFrameNr(TransitionContext tx) {
  final ctx = tx.context;
  final ns = _extractNr(tx);
  if (!isOutstanding(ctx, ns)) return;
  if (ctx.selectivelyRetransmittedSinceAck.contains(ns)) return;
  ctx.selectivelyRetransmittedSinceAck.add(ns);
  _pushOldIFrameAt(tx, ns);
}

void _pushOldIFrameAt(TransitionContext tx, int ns) {
  final ctx = tx.context;
  final stored = ctx.sentIFrames[ns];
  if (stored == null) return;
  // Old retransmissions re-enter at the head in their own order, ahead of
  // fresh queued data, after any old entries already queued.
  var index = 0;
  while (index < ctx.iFrameQueue.length && ctx.iFrameQueue[index].originalNs != null) {
    index++;
  }
  ctx.iFrameQueue.insert(
    index,
    IFrameEntry(
      stored.data,
      stored.pid,
      originalNs: ns,
      digipeaters: List<Callsign>.unmodifiable(_framePath(tx)),
    ),
  );
  tx.recordInternal(Ax25ActionVerb.pushOldIFrameOntoQueue, detail: 'I(ns=$ns)');
}

void _saveContentsOfIFrame(TransitionContext tx) {
  final frame = tx.event.frame;
  final ns = frame?.ns;
  if (frame == null || ns == null) {
    throw StateError('Save Contents of I Frame requires an I frame');
  }
  tx.context.storedReceivedIFrames[ns] = IFrameData(
    Uint8List.fromList(frame.info),
    frame.pid ?? Ax25Pid.noLayer3,
  );
}

void _retrieveStoredVrIFrame(TransitionContext tx) {
  final ctx = tx.context;
  final stored = ctx.storedReceivedIFrames.remove(ctx.vr);
  if (stored != null) {
    tx.retrievedStoredFrame = stored;
  }
}

DataLinkSignal _buildDataIndication(TransitionContext tx) {
  final staged = tx.retrievedStoredFrame;
  if (staged != null) {
    tx.retrievedStoredFrame = null;
    return DataLinkSignal(DataLinkSignalType.dataIndication, data: staged.data, pid: staged.pid);
  }
  final frame = tx.event.frame;
  if (frame == null) {
    throw StateError('DL_DATA_indication requires a frame');
  }
  return DataLinkSignal(
    DataLinkSignalType.dataIndication,
    data: Uint8List.fromList(frame.info),
    pid: frame.pid ?? Ax25Pid.noLayer3,
  );
}

DataLinkSignal _buildUnitDataIndication(TransitionContext tx) {
  final frame = tx.event.frame;
  if (frame == null) {
    throw StateError('DL_UNIT_DATA_indication requires a frame');
  }
  return DataLinkSignal(
    DataLinkSignalType.unitDataIndication,
    data: Uint8List.fromList(frame.info),
    pid: frame.pid ?? Ax25Pid.noLayer3,
  );
}

void _sendXidCommand(TransitionContext tx) {
  final ctx = tx.context;
  final info = encodeXid(ctx.mdl.commandParameters());
  ctx.mdl.lastCommandInfo = info;
  tx.sendFrame(
    Ax25Frame.xid(
      destination: ctx.remote,
      source: ctx.local,
      digipeaters: _framePath(tx),
      info: info,
      isCommand: true,
      pollFinal: true,
    ),
  );
}

void _sendXidResponse(TransitionContext tx) {
  final ctx = tx.context;
  final info = encodeXid(ctx.mdl.responseParameters());
  tx.sendFrame(
    Ax25Frame.xid(
      destination: ctx.remote,
      source: ctx.local,
      digipeaters: _framePath(tx),
      info: info,
      isCommand: false,
      pollFinal: true,
    ),
  );
}

// Keep the quirk class referenced so its documentation and defaults are
// clearly part of this layer's public surface.
typedef LinkSessionQuirks = Ax25SessionQuirks;
