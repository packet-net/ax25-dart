import 'package:ax25sdl/ax25sdl.dart';

import '../frame.dart';
import 'context.dart';
import 'event.dart';
import 'signals.dart';
import 'timer_scheduler.dart';

/// Mutable accumulator for fields staged for the next outgoing frame.
final class PendingFrame {
  int? nr;
  int? ns;
  bool? pfBit;
}

/// The registry interface used by the action dispatcher.
abstract interface class SubroutineInvoker {
  void invoke(String name, TransitionContext tx);
}

/// Callbacks from a transition's action chain to the surrounding link.
final class SdlHooks {
  const SdlHooks({
    required this.sendFrame,
    required this.emitUpward,
    required this.emitMdlSignal,
    this.onMdlNegotiateRequest,
    this.onLmSeizeRequest,
    this.onLmDataIndication,
    this.onPhSeizeRequest,
    this.onPhReleaseRequest,
    this.onPhDataRequest,
    this.onPhExpeditedDataRequest,
    this.onLmSeizeConfirm,
    this.onSetVersion20Defaults,
    this.onDispatchFinished,
    this.onIdle,
    this.onUnhandledEvent,
  });

  final void Function(Ax25Frame frame) sendFrame;
  final void Function(DataLinkSignal signal) emitUpward;
  final void Function(MdlSignal signal) emitMdlSignal;
  final void Function()? onMdlNegotiateRequest;

  /// Returns true when the host wants the data link's seize granted at once
  /// by posting LM_SEIZE_confirm back to the driver.
  final bool Function()? onLmSeizeRequest;
  final void Function(Ax25Frame frame)? onLmDataIndication;
  final void Function()? onPhSeizeRequest;
  final void Function()? onPhReleaseRequest;
  final void Function(Ax25Frame frame, {required bool expedited})? onPhDataRequest;
  final void Function()? onPhExpeditedDataRequest;
  final void Function()? onLmSeizeConfirm;
  final void Function(Ax25SessionContext ctx)? onSetVersion20Defaults;
  final void Function()? onDispatchFinished;

  /// Called when a driver has finished all work for a posted input.
  final void Function()? onIdle;

  /// Called when the current state has no transition for an input; the input
  /// is discarded and the dispatch record carries transitionId `unhandled`.
  final void Function(SdlEvent event, String state)? onUnhandledEvent;
}

/// Carries the running state of one transition's action chain.
final class TransitionContext {
  TransitionContext({
    required this.context,
    required this.scheduler,
    required this.event,
    required this.pending,
    required this.subroutines,
    required this.hooks,
    required this.record,
    required this.postEvent,
  });

  final Ax25SessionContext context;
  final LinkTimerScheduler scheduler;
  final SdlEvent event;
  final PendingFrame pending;
  final SubroutineInvoker subroutines;
  final SdlHooks hooks;
  final SdlDispatchRecord record;
  final void Function(SdlEvent event) postEvent;

  /// A stored out-of-sequence I-frame staged by Retrieve Stored V(r) I Frame
  /// for the following DL_DATA_indication in the drain loop.
  IFrameData? retrievedStoredFrame;

  void sendFrame(Ax25Frame frame) {
    record.effects.add(SdlFrameEffect(frame));
    hooks.sendFrame(frame);
  }

  void emitSignal(Ax25ActionVerb verb, DataLinkSignal signal) {
    record.effects.add(SdlSignalEffect(verb, signal));
    hooks.emitUpward(signal);
  }

  void emitMdl(Ax25ActionVerb verb, MdlSignal signal) {
    record.effects.add(SdlMdlEffect(verb));
    hooks.emitMdlSignal(signal);
  }

  void recordLm(Ax25ActionVerb verb) {
    record.effects.add(SdlLmEffect(verb));
  }

  void recordInternal(Ax25ActionVerb verb, {Object? detail}) {
    record.effects.add(SdlInternalEffect(verb, detail: detail));
  }
}
