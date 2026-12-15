import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';

import '../callsign.dart';
import '../frame.dart';
import 'context.dart';
import 'event.dart';
import 'sdl_driver.dart';
import 'subroutine_registry.dart';
import 'timer_scheduler.dart';
import 'transition_context.dart';

/// The AX.25 link multiplexer (figc3.1 to figc3.4), driven by the generated
/// link-mux tables. It serialises frames from one or more clients over a
/// physical layer callback.
///
/// In this stack the modem owns channel access, so a PH-SEIZE Request is
/// granted immediately (the same model as the TS runtime's stub and the
/// golden-trace interpreter's immediate physical layer).
final class LinkMultiplexer {
  LinkMultiplexer({
    required Clock clock,
    required void Function(int client, Ax25Frame frame, {required bool expedited}) onPhData,
    required void Function(int client) onLmSeizeConfirm,
    required void Function(Ax25Frame frame) onLmDataIndication,
    void Function()? onPhRelease,
  })  : _onPhData = onPhData,
        _onLmSeizeConfirm = onLmSeizeConfirm,
        _onLmDataIndication = onLmDataIndication,
        _onPhRelease = onPhRelease {
    scheduler = ClockTimerScheduler(clock);
    context = Ax25SessionContext(local: local, remote: remote);
    final hooks = SdlHooks(
      sendFrame: (_) {
        throw StateError('link multiplexer does not emit frames through sendFrame');
      },
      emitUpward: (_) {},
      emitMdlSignal: (_) {},
      onPhSeizeRequest: () => _phSeizePending = true,
      onPhReleaseRequest: () => _onPhRelease?.call(),
      onPhDataRequest: (frame, {required bool expedited}) {
        final client = context.lm.currentDl ?? 0;
        _onPhData(client, frame, expedited: expedited);
      },
      onLmSeizeConfirm: () {
        final client = context.lm.currentDl;
        if (client != null) _onLmSeizeConfirm(client);
      },
      onLmDataIndication: _onLmDataIndication,
      onDispatchFinished: () {},
    );
    driver = SdlDriver(
      kind: SdlMachineKind.linkMux,
      context: context,
      statePages: linkMuxPages,
      initialState: 'Idle',
      scheduler: scheduler,
      hooks: hooks,
      subroutines: DefaultSubroutineRegistry(pages: linkMuxSubroutinePages()),
      autoDrainIFrameQueue: false,
    );
  }

  final Callsign local = Callsign('LM');
  final Callsign remote = Callsign('LM');
  final void Function(int client, Ax25Frame frame, {required bool expedited}) _onPhData;
  final void Function(int client) _onLmSeizeConfirm;
  final void Function(Ax25Frame frame) _onLmDataIndication;
  final void Function()? _onPhRelease;

  late final LinkTimerScheduler scheduler;
  late final Ax25SessionContext context;
  late final SdlDriver driver;

  bool _phSeizePending = false;
  bool _finishAfterDrain = false;
  bool _pumping = false;
  bool _disposed = false;

  String get state => driver.state;

  void requestSeize(int client) {
    _guard();
    _finishAfterDrain = false;
    driver.postEvent(SdlEvent(Ax25Event.lmSeizeRequest, requestor: client));
    _pump();
  }

  void sendData(int client, Ax25Frame frame, {bool expedited = false}) {
    _guard();
    final event = expedited ? Ax25Event.lmExpeditedDataRequest : Ax25Event.lmDataRequest;
    driver.postEvent(SdlEvent.frame(event, frame, requestor: client));
    _finishAfterDrain = true;
    _pump();
  }

  void release(int client) {
    _guard();
    driver.postEvent(SdlEvent(Ax25Event.lmReleaseRequest, requestor: client));
    _finishAfterDrain = false;
    _pump();
  }

  void receiveFrame(Ax25Frame frame) {
    _guard();
    context.lm.addressedToMe = true;
    context.lm.amIToDigipeatFrame = false;
    driver.postEvent(SdlEvent.frame(Ax25Event.phDataIndication, frame));
    _pump();
  }

  void setChannelBusy(bool busy) {
    _guard();
    driver.postEvent(SdlEvent(busy ? Ax25Event.phBusyIndication : Ax25Event.phQuietIndication));
    _pump();
  }

  void _guard() {
    if (_disposed) throw StateError('LinkMultiplexer is disposed');
  }

  void _pump() {
    if (_pumping) return;
    _pumping = true;
    try {
      var guard = 0;
      while (guard++ < 128) {
        var progressed = false;
        if (_phSeizePending) {
          _phSeizePending = false;
          driver.postEvent(const SdlEvent(Ax25Event.phSeizeConfirm));
          progressed = true;
          continue;
        }
        if (state == 'Seized' && context.lm.currentQueue.isNotEmpty) {
          final entry = context.lm.currentQueue.removeAt(0);
          driver.postEvent(entry.event);
          progressed = true;
          continue;
        }
        if (state == 'Seized' && _finishAfterDrain && context.lm.currentQueue.isEmpty) {
          _finishAfterDrain = false;
          driver.postEvent(const SdlEvent(Ax25Event.currentQueueEmpty));
          progressed = true;
          continue;
        }
        if (!progressed) break;
      }
    } finally {
      _pumping = false;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    scheduler.cancel('T1');
    scheduler.cancel('T3');
    scheduler.cancel('TM201');
  }
}
