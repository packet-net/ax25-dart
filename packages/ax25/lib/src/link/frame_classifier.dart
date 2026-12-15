import 'package:ax25sdl/ax25sdl.dart';

import '../frame.dart';
import '../pid.dart';
import 'event.dart';

/// Classifies a decoded frame into the SDL input event.
SdlEvent classifyAx25Frame(Ax25Frame frame) {
  switch (frame.type) {
    case Ax25FrameType.i:
      return SdlEvent.frame(Ax25Event.iReceived, frame);
    case Ax25FrameType.rr:
    case Ax25FrameType.rnr:
    case Ax25FrameType.rej:
    case Ax25FrameType.srej:
      if (frame.info.isNotEmpty) return const SdlEvent(Ax25Event.infoNotPermittedInFrame);
      final name = switch (frame.type) {
        Ax25FrameType.rr => Ax25Event.rrReceived,
        Ax25FrameType.rnr => Ax25Event.rnrReceived,
        Ax25FrameType.rej => Ax25Event.rejReceived,
        _ => Ax25Event.srejReceived,
      };
      return SdlEvent.frame(name, frame);
    case Ax25FrameType.sabm:
      return frame.info.isNotEmpty
          ? const SdlEvent(Ax25Event.infoNotPermittedInFrame)
          : SdlEvent.frame(Ax25Event.sabmReceived, frame);
    case Ax25FrameType.sabme:
      return frame.info.isNotEmpty
          ? const SdlEvent(Ax25Event.infoNotPermittedInFrame)
          : SdlEvent.frame(Ax25Event.sabmeReceived, frame);
    case Ax25FrameType.disc:
      return frame.info.isNotEmpty
          ? const SdlEvent(Ax25Event.infoNotPermittedInFrame)
          : SdlEvent.frame(Ax25Event.discReceived, frame);
    case Ax25FrameType.ua:
      return frame.info.isNotEmpty
          ? const SdlEvent(Ax25Event.infoNotPermittedInFrame)
          : SdlEvent.frame(Ax25Event.uaReceived, frame);
    case Ax25FrameType.dm:
      return frame.info.isNotEmpty
          ? const SdlEvent(Ax25Event.infoNotPermittedInFrame)
          : SdlEvent.frame(Ax25Event.dmReceived, frame);
    case Ax25FrameType.frmr:
      return SdlEvent.frame(Ax25Event.frmrReceived, frame);
    case Ax25FrameType.xid:
      return SdlEvent.frame(Ax25Event.xidReceived, frame);
    case Ax25FrameType.test:
      return SdlEvent.frame(Ax25Event.testReceived, frame);
    case Ax25FrameType.ui:
      return SdlEvent.frame(Ax25Event.uiReceived, frame);
  }
}

/// Converts an unhandled frame event in Disconnected into the page's catch-all.
SdlEvent reclassifyForDisconnected(SdlEvent event, Ax25Frame frame) {
  switch (event.name) {
    case Ax25Event.sabmReceived:
    case Ax25Event.sabmeReceived:
    case Ax25Event.discReceived:
    case Ax25Event.uiReceived:
    case Ax25Event.uaReceived:
      return event;
    default:
      return frame.isCommand
          ? SdlEvent.frame(Ax25Event.allOtherCommands, frame)
          : SdlEvent.frame(Ax25Event.allOtherPrimitivesFromLowerLayer, frame);
  }
}

/// Converts an I/S command in AwaitingRelease into the page's catch-all.
SdlEvent reclassifyForAwaitingRelease(SdlEvent event, Ax25Frame frame) {
  switch (event.name) {
    case Ax25Event.iReceived:
    case Ax25Event.rrReceived:
    case Ax25Event.rnrReceived:
    case Ax25Event.rejReceived:
    case Ax25Event.srejReceived:
      if (frame.isCommand) return SdlEvent.frame(Ax25Event.iOrSCommandReceived, frame);
      return SdlEvent.frame(Ax25Event.allOtherPrimitivesFromLowerLayer, frame);
    default:
      return event;
  }
}

// Keeps the PID default visible to callers that build data events.
const int defaultDataPid = Ax25Pid.noLayer3;
