import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:ax25/src/link/context.dart' show decrementSeq;
import 'package:ax25/src/link/frame_classifier.dart';
import 'package:ax25/src/link/guard_evaluator.dart';
import 'package:ax25/src/link/sdl_driver.dart';
import 'package:ax25/src/link/subroutine_registry.dart';
import 'package:ax25/src/link/transition_context.dart';
import 'package:ax25sdl/ax25sdl.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

final class _TestScheduler implements LinkTimerScheduler {
  final Set<String> running = <String>{};
  final Map<String, int> holds = <String, int>{};

  @override
  void arm(String name, Duration duration, void Function() onExpiry) => running.add(name);

  @override
  void cancel(String name) => running.remove(name);

  @override
  bool isRunning(String name) => running.contains(name);

  @override
  Duration timeRemaining(String name) => isRunning(name) ? const Duration(seconds: 1) : Duration.zero;

  @override
  void suspendAll() {}

  @override
  void resumeAll() {}

  @override
  void holdTimer(String name) => holds[name] = (holds[name] ?? 0) + 1;

  @override
  void releaseTimer(String name) {
    final count = holds[name] ?? 0;
    if (count <= 1) {
      holds.remove(name);
    } else {
      holds[name] = count - 1;
    }
  }
}

final class _RecordingSubroutines implements SubroutineInvoker {
  final List<String> invoked = <String>[];

  @override
  void invoke(String name, TransitionContext tx) {
    invoked.add(name);
  }
}

Ax25SessionContext _context({Ax25SessionQuirks quirks = Ax25SessionQuirks.defaults}) =>
    Ax25SessionContext(local: Callsign('LOCAL'), remote: Callsign('REMOTE'), quirks: quirks);

StatePage _page(String state, List<TransitionSpec> transitions, {List<Ax25Event> saves = const <Ax25Event>[]}) =>
    StatePage(
      machine: 'test',
      state: state,
      source: const SdlSource(spec: 'test', figure: 'test'),
      transitions: transitions,
      saves: saves,
    );

TransitionSpec _transition(
  String id,
  String from,
  Ax25Event on,
  String next, {
  List<GuardTerm> guard = const <GuardTerm>[],
  List<ActionStep> actions = const <ActionStep>[],
}) =>
    TransitionSpec(
      id: id,
      from: from,
      on: on,
      guard: guard,
      actions: actions,
      next: next,
      notes: '',
      references: const <ImplementationReference>[],
      loops: const <LoopRange>[],
    );

SdlDriver _driver({
  required Ax25SessionContext context,
  required Map<String, StatePage> statePages,
  required String initialState,
  _TestScheduler? scheduler,
  List<Ax25Frame>? frames,
  List<DataLinkSignal>? signals,
  SubroutineInvoker? subroutines,
  SdlMachineKind kind = SdlMachineKind.linkMux,
  bool autoDrain = false,
  void Function(SdlEvent event, String state)? onUnhandledEvent,
}) =>
    SdlDriver(
      kind: kind,
      context: context,
      statePages: statePages,
      initialState: initialState,
      scheduler: scheduler ?? _TestScheduler(),
      hooks: SdlHooks(
        sendFrame: (frame) => frames?.add(frame),
        emitUpward: (signal) => signals?.add(signal),
        emitMdlSignal: (_) {},
        onLmSeizeRequest: () => false,
        onUnhandledEvent: onUnhandledEvent,
      ),
      subroutines: subroutines,
      autoDrainIFrameQueue: autoDrain,
    );

void main() {
  test('sequence increment continues past 8 at modulo 128 and wraps at 127', () {
    final extended = _context()..isExtended = true;
    var value = 7;
    value = incrementSeq(extended, value);
    expect(value, 8);
    value = incrementSeq(extended, value);
    expect(value, 9);
    expect(incrementSeq(extended, 127), 0);
    expect(decrementSeq(extended, 0), 127);
    final normal = _context();
    expect(incrementSeq(normal, 7), 0);
    expect(decrementSeq(normal, 0), 7);
  });

  test('V(s) increments past 7 at modulo 128 and emits N(s)=8', () {
    final ctx = _context()
      ..isExtended = true
      ..version22 = true
      ..k = 16
      ..vs = 7
      ..va = 0
      ..vr = 0;
    final frames = <Ax25Frame>[];
    final driver = _driver(
      context: ctx,
      statePages: dataLinkPages,
      initialState: 'Connected',
      kind: SdlMachineKind.dataLink,
      scheduler: _TestScheduler()..running.add('T1'),
      frames: frames,
      autoDrain: false,
    );
    driver.postEvent(SdlEvent.data(Ax25Event.iFramePopsOffQueue, 'a'.codeUnits, pid: Ax25Pid.noLayer3));
    driver.postEvent(SdlEvent.data(Ax25Event.iFramePopsOffQueue, 'b'.codeUnits, pid: Ax25Pid.noLayer3));
    expect(frames.map((frame) => frame.ns).toList(), [7, 8]);
    expect(ctx.vs, 9);
  });

  test('automatic queue drain stops at the configured window instead of sending k+1', () {
    final ctx = _context()
      ..k = 2
      ..vs = 0
      ..va = 0
      ..vr = 0;
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('a'.codeUnits), 0xf0));
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('b'.codeUnits), 0xf0));
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('c'.codeUnits), 0xf0));
    final frames = <Ax25Frame>[];
    final driver = _driver(
      context: ctx,
      statePages: dataLinkPages,
      initialState: 'Connected',
      kind: SdlMachineKind.dataLink,
      scheduler: _TestScheduler(),
      frames: frames,
      autoDrain: true,
    );
    driver.kick();
    expect(frames, hasLength(2));
    expect(ctx.vs, 2);
    expect(ctx.iFrameQueue, hasLength(1));
  });

  test('window-full guard uses >= and the receive window is the open interval', () {
    final scheduler = _TestScheduler();
    final ctx = _context()
      ..k = 3
      ..va = 0
      ..vs = 3;
    expect(evaluateGuardAtom(Ax25Guard.vsEqVaPlusK, ctx, scheduler, null), isTrue);
    ctx.vs = 2;
    expect(evaluateGuardAtom(Ax25Guard.vsEqVaPlusK, ctx, scheduler, null), isFalse);
    ctx.vs = 3;
    ctx.k = 4;
    expect(evaluateGuardAtom(Ax25Guard.vsEqVaPlusK, ctx, scheduler, null), isFalse);

    ctx.vr = 2;
    ctx.isExtended = false;
    bool inWindow(int ns) => evaluateGuardAtom(
          Ax25Guard.vrLtNsLtVrPlusK,
          ctx,
          scheduler,
          SdlEvent.frame(
            Ax25Event.iReceived,
            Ax25Frame.i(destination: ctx.local, source: ctx.remote, nr: 0, ns: ns),
          ),
        );
    expect(inWindow(2), isFalse, reason: 'N(s) == V(r) is not an out-of-sequence frame');
    expect(inWindow(3), isTrue);
    expect(inWindow(5), isTrue);
    expect(inWindow(6), isFalse, reason: 'N(s) == V(r)+k is outside the window');
    expect(inWindow(1), isFalse);
  });

  test('SREJ window clamps to half the modulus only with quirk 13 on', () {
    final ctx = _context()
      ..isExtended = false
      ..k = 6
      ..srejEnabled = true;
    expect(effectiveWindow(ctx), 4);
    ctx.quirks = Ax25SessionQuirks.defaults.copyWith(ax25Spec13ClampSrejWindowToHalfModulus: false);
    expect(effectiveWindow(ctx), 6);
    ctx.quirks = Ax25SessionQuirks.defaults;
    ctx.srejEnabled = false;
    expect(effectiveWindow(ctx), 6, reason: 'go-back-N is not clamped by quirk 13');
  });

  test('version_2_2 guard is independent of the modulo-128 flag', () {
    final scheduler = _TestScheduler();
    final ctx = _context()
      ..isExtended = false
      ..version22 = true;
    expect(evaluateGuardAtom(Ax25Guard.version22, ctx, scheduler, null), isTrue);
    expect(evaluateGuardAtom(Ax25Guard.mod128, ctx, scheduler, null), isFalse);
    expect(evaluateGuardAtom(Ax25Guard.mod8, ctx, scheduler, null), isTrue);
    expect(modulusOf(ctx), 8);

    final versioned = _context();
    versioned.isExtended = true;
    versioned.version22 = false;
    expect(evaluateGuardAtom(Ax25Guard.version22, versioned, scheduler, null), isFalse);
    expect(evaluateGuardAtom(Ax25Guard.mod128, versioned, scheduler, null), isTrue);
  });

  test('saved inputs replay from the head in arrival order', () {
    final ctx = _context()..acceptIncoming = true;
    final pages = <String, StatePage>{
      'A': _page(
        'A',
        [
          _transition('go', 'A', Ax25Event.t1Expiry, 'B'),
        ],
        saves: const <Ax25Event>[Ax25Event.dlDisconnectRequest, Ax25Event.dlConnectRequest],
      ),
      'B': _page('B', [_transition('disconnect', 'B', Ax25Event.dlDisconnectRequest, 'C')]),
      'C': _page('C', [_transition('connect', 'C', Ax25Event.dlConnectRequest, 'D')]),
      'D': _page('D', []),
    };
    final driver = _driver(context: ctx, statePages: pages, initialState: 'A');
    driver.postEvent(const SdlEvent(Ax25Event.dlDisconnectRequest));
    driver.postEvent(const SdlEvent(Ax25Event.dlConnectRequest));
    expect(ctx.heldEvents.map((event) => event.name), [
      Ax25Event.dlDisconnectRequest,
      Ax25Event.dlConnectRequest,
    ]);
    final result = driver.postEvent(const SdlEvent(Ax25Event.t1Expiry));
    expect(result.replayed.map((record) => record.event.name).toList(), [
      Ax25Event.dlDisconnectRequest,
      Ax25Event.dlConnectRequest,
    ]);
    expect(driver.state, 'D');
  });

  test('old retransmissions re-enter ahead of fresh data in their own order', () {
    final ctx = _context()
      ..vs = 2
      ..va = 0
      ..vr = 0
      ..k = 4;
    ctx.sentIFrames[0] = IFrameData(Uint8List.fromList([0x30]), 0xf0);
    ctx.sentIFrames[1] = IFrameData(Uint8List.fromList([0x31]), 0xf0);
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('fresh'.codeUnits), 0xf0));
    final frames = <Ax25Frame>[];
    final driver = _driver(
      context: ctx,
      statePages: dataLinkPages,
      initialState: 'Connected',
      kind: SdlMachineKind.dataLink,
      scheduler: _TestScheduler(),
      frames: frames,
    );
    driver.postEvent(
      SdlEvent.frame(
        Ax25Event.rejReceived,
        Ax25Frame.rej(destination: ctx.local, source: ctx.remote, nr: 0, isCommand: false, pollFinal: false),
      ),
    );
    expect(ctx.iFrameQueue.map((entry) => entry.originalNs).toList(), [0, 1, null]);
    expect(ctx.iFrameQueue.map((entry) => entry.originalNs).toList().sublist(0, 2), [0, 1]);
  });

  test('a fresh frame pushed back after popping stays ahead of remaining fresh frames', () {
    final ctx = _context()
      ..vs = 0
      ..va = 0
      ..vr = 0
      ..k = 1
      ..peerReceiverBusy = true;
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('a'.codeUnits), 0xf0));
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('b'.codeUnits), 0xf0));
    final scheduler = _TestScheduler();
    final driver = _driver(
      context: ctx,
      statePages: dataLinkPages,
      initialState: 'Connected',
      kind: SdlMachineKind.dataLink,
      scheduler: scheduler,
    );
    driver.postEvent(
      SdlEvent.data(Ax25Event.iFramePopsOffQueue, 'a'.codeUnits, pid: Ax25Pid.noLayer3),
    );
    // The first pop emits nothing because the window is 1 and V(s)=V(a):
    // the guard pushes it back, and it must stay at the head.
    expect(ctx.iFrameQueue.map((entry) => String.fromCharCodes(entry.data)).toList(), ['a', 'b']);
  });

  test('T2 armed while suspended or held still fires', () {
    final clock = FakeClock();
    final scheduler = ClockTimerScheduler(clock);
    scheduler.suspendAll();
    var fired = 0;
    scheduler.arm('T2', const Duration(seconds: 1), () => fired++);
    clock.advance(const Duration(seconds: 1));
    expect(fired, 1);

    final clock2 = FakeClock();
    final scheduler2 = ClockTimerScheduler(clock2);
    scheduler2.holdTimer('T2');
    var fired2 = 0;
    scheduler2.arm('T2', const Duration(seconds: 1), () => fired2++);
    clock2.advance(const Duration(seconds: 1));
    expect(fired2, 1);
  });

  test('quirk 9 resets RC at T1 expiry only after V(a) advanced', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(quirks: Ax25SessionQuirks.defaults.copyWith(ax25Spec9AckProgressResetsRc: enabled))
        ..k = 4
        ..n2 = 10
        ..vs = 2
        ..va = 0
        ..vr = 0
        ..rc = 3;
      final scheduler = _TestScheduler()..running.add('T1');
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'TimerRecovery',
        kind: SdlMachineKind.dataLink,
        scheduler: scheduler,
        frames: frames,
      );
      driver.postEvent(
        SdlEvent.frame(
          Ax25Event.rrReceived,
          Ax25Frame.rr(destination: ctx.local, source: ctx.remote, nr: 1, isCommand: false, pollFinal: true),
        ),
      );
      expect(ctx.va, 1);
      expect(driver.state, 'TimerRecovery');
      driver.postEvent(const SdlEvent(Ax25Event.t1Expiry));
      expect(ctx.rc, enabled ? 2 : 4);
    }
  });

  test('quirk 42 retargets SREJ to V(r) instead of the out-of-sequence N(s)', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(quirks: Ax25SessionQuirks.defaults.copyWith(ax25Spec42SrejTargetsGap: enabled))
        ..k = 4
        ..vr = 0
        ..va = 0
        ..vs = 0
        ..srejEnabled = true
        ..isExtended = false
        ..version22 = true
        ..srejExceptionCount = 1
        ..selectiveRejectException = true;
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'Connected',
        kind: SdlMachineKind.dataLink,
        scheduler: _TestScheduler(),
        frames: frames,
      );
      driver.postEvent(
        SdlEvent.frame(
          Ax25Event.iReceived,
          Ax25Frame.i(destination: ctx.local, source: ctx.remote, nr: 0, ns: 2, info: 'x'.codeUnits),
        ),
      );
      final srej = frames.singleWhere((frame) => frame.type == Ax25FrameType.srej);
      expect(srej.nr, enabled ? 0 : 2);
    }
  });

  test('quirk 50 re-acknowledges a repeated connect SABM only when enabled', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(
        quirks: Ax25SessionQuirks.defaults.copyWith(ax25Spec50RepeatedConnectSabmReacknowledged: enabled),
      )..acceptIncoming = true;
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'Disconnected',
        kind: SdlMachineKind.dataLink,
        scheduler: _TestScheduler(),
        frames: frames,
      );
      final sabm = Ax25Frame.sabm(destination: ctx.local, source: ctx.remote, pollFinal: true);
      driver.postEvent(SdlEvent.frame(Ax25Event.sabmReceived, sabm));
      expect(driver.state, 'Connected');
      final before = frames.length;
      final result = driver.postEvent(SdlEvent.frame(Ax25Event.sabmReceived, sabm));
      if (enabled) {
        expect(result.root?.transitionId, 'pinned:repeated_connect_sabm');
        expect(frames.length, before + 1);
        expect(frames.last.type, Ax25FrameType.ua);
        expect(result.root?.effects.whereType<SdlSignalEffect>(), isEmpty);
        expect(ctx.vs, 0);
        expect(ctx.va, 0);
        expect(ctx.vr, 0);
      } else {
        expect(result.root?.transitionId, isNot(pinnedRepeatedSabm));
        expect(driver.state, 'Connected');
        expect(
          result.root?.effects
              .whereType<SdlSignalEffect>()
              .any((effect) => effect.signal.type == DataLinkSignalType.errorIndication),
          isTrue,
        );
        expect(frames.last.type, Ax25FrameType.ua);
      }
    }
  });

  test('quirk 114 repeated connect UA is ignored only when enabled', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(
        quirks: Ax25SessionQuirks.defaults.copyWith(
          ax25Spec114RepeatedConnectUaIgnored: enabled,
          ax25Spec114UnexpectedUaIgnored: false,
        ),
      )
        ..layer3Initiated = true
        ..acceptIncoming = false;
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'AwaitingConnection',
        kind: SdlMachineKind.dataLink,
        scheduler: _TestScheduler(),
        frames: frames,
      );
      final ua = Ax25Frame.ua(destination: ctx.local, source: ctx.remote, pollFinal: true);
      driver.postEvent(SdlEvent.frame(Ax25Event.uaReceived, ua));
      expect(driver.state, 'Connected');
      final result = driver.postEvent(SdlEvent.frame(Ax25Event.uaReceived, ua));
      if (enabled) {
        expect(result.root?.transitionId, 'pinned:repeated_connect_ua_ignored');
        expect(driver.state, 'Connected');
        expect(result.root?.effects, isEmpty);
      } else {
        expect(result.root?.transitionId, isNot('pinned:repeated_connect_ua_ignored'));
        expect(driver.state, 'AwaitingConnection');
      }
    }
  });

  test('quirk 114 unexpected UA on an up link is dropped only when enabled', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(
        quirks: Ax25SessionQuirks.defaults.copyWith(
          ax25Spec114UnexpectedUaIgnored: enabled,
          ax25Spec114RepeatedConnectUaIgnored: false,
        ),
      );
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'Connected',
        kind: SdlMachineKind.dataLink,
        scheduler: _TestScheduler(),
        frames: frames,
      );
      final ua = Ax25Frame.ua(destination: ctx.local, source: ctx.remote, pollFinal: true);
      final result = driver.postEvent(SdlEvent.frame(Ax25Event.uaReceived, ua));
      if (enabled) {
        expect(result.root?.transitionId, 'pinned:unexpected_ua_ignored');
        expect(driver.state, 'Connected');
        expect(result.root?.effects, isEmpty);
        expect(frames, isEmpty);
      } else {
        expect(result.root?.transitionId, isNot('pinned:unexpected_ua_ignored'));
        expect(driver.state, 'AwaitingConnection');
        expect(frames, isNotEmpty);
      }
    }
  });

  test('SREJ command retransmission tail is suppressed only with its quirk', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(
        quirks: Ax25SessionQuirks.defaults.copyWith(srejCommandIgnored: enabled),
      )
        ..vs = 2
        ..va = 0
        ..vr = 0
        ..srejEnabled = true
        ..isExtended = false
        ..version22 = true;
      ctx.sentIFrames[1] = IFrameData(Uint8List.fromList('one'.codeUnits), 0xf0);
      final scheduler = _TestScheduler()..running.add('T1');
      final frames = <Ax25Frame>[];
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'TimerRecovery',
        kind: SdlMachineKind.dataLink,
        scheduler: scheduler,
        frames: frames,
      );
      driver.postEvent(
        SdlEvent.frame(
          Ax25Event.srejReceived,
          Ax25Frame.srej(destination: ctx.local, source: ctx.remote, nr: 1, isCommand: true, pollFinal: false),
        ),
      );
      if (enabled) {
        expect(ctx.iFrameQueue, isEmpty);
        expect(frames, isEmpty);
      } else {
        expect(ctx.iFrameQueue, hasLength(1));
        expect(ctx.iFrameQueue.single.originalNs, 1);
      }
    }
  });

  test('Karn sampling quirk skips an unclean SRT update only when enabled', () {
    for (final enabled in <bool>[true, false]) {
      final ctx = _context(quirks: Ax25SessionQuirks.defaults.copyWith(ax25Spec41KarnSrtSampling: enabled))
        ..layer3Initiated = true
        ..vs = 0
        ..va = 0
        ..vr = 0
        ..rc = 0
        ..srtMs = 3000
        ..t1vMs = 6000
        ..t1RemainingWhenLastStoppedMs = 0;
      final scheduler = _TestScheduler();
      final driver = _driver(
        context: ctx,
        statePages: dataLinkPages,
        initialState: 'AwaitingConnection',
        kind: SdlMachineKind.dataLink,
        scheduler: scheduler,
        frames: <Ax25Frame>[],
      );
      driver.postEvent(
        SdlEvent.frame(
          Ax25Event.uaReceived,
          Ax25Frame.ua(destination: ctx.local, source: ctx.remote, pollFinal: true),
        ),
      );
      expect(driver.state, 'Connected');
      if (enabled) {
        expect(ctx.srtMs, 3000);
        expect(ctx.t1vMs, 6000);
      } else {
        expect(ctx.srtMs, 3375);
        expect(ctx.t1vMs, 6750);
      }
    }
  });

  test('stray wire frames of every type in every state are discarded and reported as unhandled', () {
    final local = Callsign('LOCAL');
    final remote = Callsign('REMOTE');
    final frames = <Ax25Frame>[
      Ax25Frame.i(destination: local, source: remote, nr: 0, ns: 0, info: const <int>[1]),
      Ax25Frame.rr(destination: local, source: remote, nr: 0, isCommand: true, pollFinal: true),
      Ax25Frame.rr(destination: local, source: remote, nr: 0, isCommand: false, pollFinal: true),
      Ax25Frame.rnr(destination: local, source: remote, nr: 0, isCommand: true),
      Ax25Frame.rnr(destination: local, source: remote, nr: 0, isCommand: false),
      Ax25Frame.rej(destination: local, source: remote, nr: 0, isCommand: true),
      Ax25Frame.rej(destination: local, source: remote, nr: 0, isCommand: false),
      Ax25Frame.srej(destination: local, source: remote, nr: 0, isCommand: true),
      Ax25Frame.srej(destination: local, source: remote, nr: 0, isCommand: false),
      Ax25Frame.sabm(destination: local, source: remote, pollFinal: true),
      Ax25Frame.sabme(destination: local, source: remote, pollFinal: true),
      Ax25Frame.disc(destination: local, source: remote, pollFinal: true),
      Ax25Frame.dm(destination: local, source: remote, pollFinal: true),
      Ax25Frame.ua(destination: local, source: remote, pollFinal: true),
      Ax25Frame.frmr(destination: local, source: remote, info: const <int>[0, 0, 0]),
      Ax25Frame.ui(destination: local, source: remote, info: const <int>[1]),
      Ax25Frame.ui(destination: local, source: remote, info: const <int>[1], isCommand: false),
      Ax25Frame.xid(
          destination: local, source: remote, info: encodeXid(const XidParameters()), isCommand: true, pollFinal: true),
      Ax25Frame.xid(
          destination: local,
          source: remote,
          info: encodeXid(const XidParameters()),
          isCommand: false,
          pollFinal: true),
      Ax25Frame.test(destination: local, source: remote, isCommand: true, pollFinal: true),
      Ax25Frame.test(destination: local, source: remote, isCommand: false),
    ];
    for (final state in dataLinkPages.keys) {
      var stateUnhandled = 0;
      for (final frame in frames) {
        SdlDriver freshDriver() {
          final ctx = _context()
            ..acceptIncoming = true
            ..layer3Initiated = true
            ..vs = 0
            ..va = 0
            ..vr = 0
            ..k = 4;
          final driver = _driver(
            context: ctx,
            statePages: dataLinkPages,
            initialState: state,
            kind: SdlMachineKind.dataLink,
            scheduler: _TestScheduler(),
          );
          return driver;
        }

        final event = classifyAx25Frame(frame);
        final unhandled = <(Ax25Event, String)>[];
        final driver = _driver(
          context: _context()
            ..acceptIncoming = true
            ..layer3Initiated = true
            ..vs = 0
            ..va = 0
            ..vr = 0
            ..k = 4,
          statePages: dataLinkPages,
          initialState: state,
          kind: SdlMachineKind.dataLink,
          scheduler: _TestScheduler(),
          onUnhandledEvent: (event, seenState) => unhandled.add((event.name, seenState)),
        );
        final SdlPostResult result;
        try {
          result = driver.postEvent(event);
        } catch (error) {
          fail('state $state frame ${frame.type.mnemonic}: ${error.toString()}');
        }
        if (result.root?.transitionId == 'unhandled') {
          stateUnhandled++;
          expect(unhandled.lastOrNull, (event.name, state), reason: 'state $state ${frame.type.mnemonic}');
        }
        // Exercise the link's Disconnected/AwaitingRelease reclassification too.
        if (state == 'Disconnected') {
          final reclassified = reclassifyForDisconnected(event, frame);
          expect(() => freshDriver().postEvent(reclassified), returnsNormally);
        } else if (state == 'AwaitingRelease') {
          final reclassified = reclassifyForAwaitingRelease(event, frame);
          expect(() => freshDriver().postEvent(reclassified), returnsNormally);
        }
      }
      expect(stateUnhandled, greaterThan(0), reason: 'state $state must report at least one stray frame');
    }
  });

  test('XID-negotiated modulus drives the version_2_2 guard like packet.net and ax25-ts', () {
    final ctx = Ax25SessionContext(local: Callsign('LOCAL'), remote: Callsign('REMOTE'))
      ..isExtended = true
      ..version22 = true
      ..srejEnabled = true
      ..implicitReject = false
      ..rejectMode = RejectMode.selective
      ..n1 = 256
      ..k = 32
      ..n2 = 10;
    final scheduler = _TestScheduler();
    final sent = <Ax25Frame>[];
    final mdl = ManagementDataLink(
      linkContext: ctx,
      scheduler: scheduler,
      sendFrame: sent.add,
      onSignal: (_) {},
      quirks: Ax25SessionQuirks.defaults,
      tm201: const Duration(seconds: 3),
    );
    mdl.negotiate();
    expect(mdl.isNegotiating, isTrue);
    const response = XidParameters(
      classesOfProcedures: ClassesOfProcedures(halfDuplex: true),
      hdlcOptionalFunctions: HdlcOptionalFunctions(reject: RejectMode.implicit, modulo128: false),
      iFieldLengthRxBits: 2048,
      windowSizeRx: 4,
      ackTimerMillis: 6000,
      retries: 10,
    );
    mdl.onXidResponseReceived(
      Ax25Frame.xid(
        destination: ctx.local,
        source: ctx.remote,
        info: encodeXid(response),
        isCommand: false,
        pollFinal: true,
      ),
      response,
    );
    expect(mdl.isNegotiating, isFalse);
    expect(ctx.isExtended, isFalse);
    expect(ctx.version22, isFalse);
    expect(evaluateGuardAtom(Ax25Guard.version22, ctx, scheduler, null), isFalse);
    expect(evaluateGuardAtom(Ax25Guard.mod8, ctx, scheduler, null), isTrue);
  });

  test('table dispatch requires exactly one matching transition and one matching subroutine path', () {
    final ctx = _context();
    final ambiguousPages = <String, StatePage>{
      'A': _page('A', [
        _transition('one', 'A', Ax25Event.t1Expiry, 'A'),
        _transition('two', 'A', Ax25Event.t1Expiry, 'A'),
      ]),
      'B': _page('B', []),
      'C': _page('C', []),
    };
    final ambiguous = _driver(context: ctx, statePages: ambiguousPages, initialState: 'A');
    expect(
      () => ambiguous.postEvent(const SdlEvent(Ax25Event.t1Expiry)),
      throwsA(
        isA<SdlTableException>().having((error) => error.kind, 'kind', SdlTableErrorKind.ambiguousTransition),
      ),
    );

    final noGuardPages = <String, StatePage>{
      'B': _page('B', [
        _transition('one', 'B', Ax25Event.t1Expiry, 'B',
            guard: const <GuardTerm>[GuardAtom(Ax25Guard.ownReceiverBusy)]),
      ]),
      'C': _page('C', []),
    };
    final noGuard = _driver(context: ctx, statePages: noGuardPages, initialState: 'B');
    expect(
      () => noGuard.postEvent(const SdlEvent(Ax25Event.t1Expiry)),
      throwsA(isA<SdlTableException>().having((error) => error.kind, 'kind', SdlTableErrorKind.noGuardMatch)),
    );

    final unhandledCalls = <(Ax25Event, String)>[];
    final missing = _driver(
      context: _context(),
      statePages: {'C': _page('C', [])},
      initialState: 'C',
      onUnhandledEvent: (event, state) => unhandledCalls.add((event.name, state)),
    );
    final missingResult = missing.postEvent(const SdlEvent(Ax25Event.t1Expiry));
    expect(missingResult.root?.transitionId, 'unhandled');
    expect(missing.state, 'C');
    expect(unhandledCalls, [(Ax25Event.t1Expiry, 'C')]);

    final callSubroutinePages = <String, StatePage>{
      'C': _page('C', [
        _transition(
          'call',
          'C',
          Ax25Event.t1Expiry,
          'C',
          actions: const <ActionStep>[
            ActionStep(verb: Ax25ActionVerb.establishDataLink, kind: ActionKind.subroutine),
          ],
        ),
      ]),
    };
    final unknownSub = _driver(
      context: _context(),
      statePages: callSubroutinePages,
      initialState: 'C',
      subroutines: DefaultSubroutineRegistry(pages: const <SubroutinesPage>[]),
    );
    expect(
      () => unknownSub.postEvent(const SdlEvent(Ax25Event.t1Expiry)),
      throwsA(
        isA<SdlTableException>().having((error) => error.kind, 'kind', SdlTableErrorKind.unknownSubroutine),
      ),
    );

    final noPathRegistry = DefaultSubroutineRegistry(
      pages: const <SubroutinesPage>[
        SubroutinesPage(
          machine: 'test',
          source: SdlSource(spec: 'test', figure: 'test'),
          subroutines: <SubroutineSpec>[
            SubroutineSpec(
              name: 'Establish_Data_Link',
              paths: <SubroutinePath>[
                SubroutinePath(
                  id: 'never',
                  guard: <GuardTerm>[GuardAtom(Ax25Guard.ownReceiverBusy)],
                  actions: <ActionStep>[],
                  notes: '',
                  references: <ImplementationReference>[],
                  loops: <LoopRange>[],
                ),
              ],
              notes: '',
              references: <ImplementationReference>[],
            ),
          ],
        ),
      ],
    );
    final noPath = _driver(
      context: _context(),
      statePages: callSubroutinePages,
      initialState: 'C',
      subroutines: noPathRegistry,
    );
    expect(
      () => noPath.postEvent(const SdlEvent(Ax25Event.t1Expiry)),
      throwsA(
        isA<SdlTableException>().having((error) => error.kind, 'kind', SdlTableErrorKind.noSubroutinePath),
      ),
    );
  });

  test('emitting an S or I frame without staged N(r)/N(s) is an error', () {
    final sPages = <String, StatePage>{
      'A': _page('A', [
        _transition(
          'rr',
          'A',
          Ax25Event.t1Expiry,
          'A',
          actions: const <ActionStep>[
            ActionStep(verb: Ax25ActionVerb.rrCommand, kind: ActionKind.signalLower),
          ],
        ),
      ]),
    };
    final sDriver = _driver(context: _context(), statePages: sPages, initialState: 'A');
    expect(() => sDriver.postEvent(const SdlEvent(Ax25Event.t1Expiry)), throwsA(isA<StateError>()));

    final iPages = <String, StatePage>{
      'A': _page('A', [
        _transition(
          'i',
          'A',
          Ax25Event.dlDataRequest,
          'A',
          actions: const <ActionStep>[
            ActionStep(verb: Ax25ActionVerb.nSAssignVS, kind: ActionKind.processing),
            ActionStep(verb: Ax25ActionVerb.iCommand, kind: ActionKind.signalLower),
          ],
        ),
      ]),
    };
    final iDriver = _driver(context: _context(), statePages: iPages, initialState: 'A');
    expect(
      () => iDriver.postEvent(SdlEvent.data(Ax25Event.dlDataRequest, 'x'.codeUnits, pid: Ax25Pid.noLayer3)),
      throwsA(isA<StateError>()),
    );
  });

  test('Clear Exception Conditions is walked from the subroutine table and N1 := 2048 sets 2048', () {
    final ctx = _context()
      ..n1 = 256
      ..ownReceiverBusy = true
      ..peerReceiverBusy = true
      ..rejectException = true
      ..selectiveRejectException = true
      ..srejExceptionCount = 2
      ..acknowledgePending = true;
    ctx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('queued'.codeUnits), 0xf0));
    final pages = <String, StatePage>{
      'A': _page('A', [
        _transition(
          'actions',
          'A',
          Ax25Event.t1Expiry,
          'A',
          actions: const <ActionStep>[
            ActionStep(verb: Ax25ActionVerb.n1Assign2048, kind: ActionKind.processing),
            ActionStep(verb: Ax25ActionVerb.clearExceptionConditions, kind: ActionKind.processing),
          ],
        ),
      ]),
    };
    final recorder = _RecordingSubroutines();
    final custom = _driver(context: ctx, statePages: pages, initialState: 'A', subroutines: recorder);
    custom.postEvent(const SdlEvent(Ax25Event.t1Expiry));
    expect(ctx.n1, 2048);
    expect(recorder.invoked, ['Clear_Exception_Conditions']);
    expect(ctx.ownReceiverBusy, isTrue, reason: 'the custom invoker did not run the table body');

    final realCtx = _context()
      ..ownReceiverBusy = true
      ..peerReceiverBusy = true
      ..rejectException = true
      ..selectiveRejectException = true
      ..srejExceptionCount = 2
      ..acknowledgePending = true;
    realCtx.iFrameQueue.add(IFrameEntry(Uint8List.fromList('queued'.codeUnits), 0xf0));
    final real = _driver(
      context: realCtx,
      statePages: pages,
      initialState: 'A',
      subroutines: DefaultSubroutineRegistry(pages: dataLinkSubroutinePages()),
    );
    real.postEvent(const SdlEvent(Ax25Event.t1Expiry));
    expect(realCtx.n1, 2048);
    expect(realCtx.ownReceiverBusy, isFalse);
    expect(realCtx.peerReceiverBusy, isFalse);
    expect(realCtx.rejectException, isFalse);
    expect(realCtx.selectiveRejectException, isFalse);
    expect(realCtx.srejExceptionCount, 0);
    expect(realCtx.acknowledgePending, isFalse);
    expect(realCtx.iFrameQueue, isEmpty);
  });
}

const String pinnedRepeatedSabm = 'pinned:repeated_connect_sabm';
