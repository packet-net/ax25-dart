import 'package:ax25sdl/ax25sdl.dart';

import '../frame.dart';
import '../xid.dart';
import 'context.dart';
import 'event.dart';
import 'quirks.dart';
import 'sdl_driver.dart';
import 'signals.dart';
import 'subroutine_registry.dart';
import 'timer_scheduler.dart';
import 'transition_context.dart';

/// Driver for the two-state management data-link machine (figc5.1/figc5.2).
final class ManagementDataLink {
  ManagementDataLink({
    required Ax25SessionContext linkContext,
    required LinkTimerScheduler scheduler,
    required void Function(Ax25Frame frame) sendFrame,
    required void Function(MdlSignal signal) onSignal,
    void Function()? onDispatchFinished,
    void Function(SdlEvent event, String state)? onUnhandledEvent,
    Ax25SessionQuirks? quirks,
    Duration tm201 = const Duration(seconds: 3),
  }) : linkContext = linkContext {
    mdlContext = Ax25SessionContext(
      local: linkContext.local,
      remote: linkContext.remote,
      quirks: quirks ?? linkContext.quirks,
    );
    prepareMdlContext(linkContext, mdlContext);
    final hooks = SdlHooks(
      sendFrame: sendFrame,
      emitUpward: (_) {},
      emitMdlSignal: onSignal,
      onDispatchFinished: onDispatchFinished,
      onUnhandledEvent: onUnhandledEvent,
    );
    driver = SdlDriver(
      kind: SdlMachineKind.managementDataLink,
      context: mdlContext,
      statePages: managementDataLinkPages,
      initialState: 'Ready',
      scheduler: scheduler,
      hooks: hooks,
      subroutines: DefaultSubroutineRegistry(pages: managementDataLinkSubroutinePages()),
      autoDrainIFrameQueue: false,
      tm201: tm201,
    );
  }

  final Ax25SessionContext linkContext;
  late final Ax25SessionContext mdlContext;
  late final SdlDriver driver;

  String get state => driver.state;
  bool get isNegotiating => driver.state == 'Negotiating';

  void negotiate() {
    prepareMdlContext(linkContext, mdlContext);
    driver.postEvent(const SdlEvent(Ax25Event.mdlNegotiateRequest));
    copyNegotiatedParameters(mdlContext, linkContext);
  }

  void onXidCommandReceived(Ax25Frame frame, XidParameters xid) {
    if (!isNegotiating) {
      prepareMdlContext(linkContext, mdlContext);
    }
    mdlContext.mdl.received = xid;
    driver.postEvent(SdlEvent.xid(Ax25Event.xidCommandReceived, frame, xid));
    copyNegotiatedParameters(mdlContext, linkContext);
  }

  void onXidResponseReceived(Ax25Frame frame, XidParameters xid) {
    if (!isNegotiating) {
      // Ready's unexpected response arm only raises error B; leave the
      // operating context alone but give the guard its decoded frame.
      prepareMdlContext(linkContext, mdlContext);
    }
    mdlContext.mdl.received = xid;
    driver.postEvent(SdlEvent.xid(Ax25Event.xidResponseReceived, frame, xid));
    copyNegotiatedParameters(mdlContext, linkContext);
  }

  void onFrmrReceived(Ax25Frame frame) {
    if (!isNegotiating) return;
    mdlContext.mdl.received = null;
    driver.postEvent(SdlEvent.frame(Ax25Event.frmrResponseReceived, frame));
    copyNegotiatedParameters(mdlContext, linkContext);
  }
}
