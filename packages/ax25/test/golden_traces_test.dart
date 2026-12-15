import 'dart:io';
import 'dart:typed_data';

import 'package:ax25/ax25.dart';
import 'package:ax25/src/link/sdl_driver.dart';
import 'package:ax25/src/link/subroutine_registry.dart';
import 'package:ax25sdl/ax25sdl.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

final class TraceTimerScheduler implements LinkTimerScheduler {
  final Set<String> running = <String>{};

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
  void holdTimer(String name) {}

  @override
  void releaseTimer(String name) {}
}

Map<String, Ax25Event> _eventsByCanonical() => <String, Ax25Event>{
      for (final event in Ax25Event.values) event.canonical: event,
    };

String _bytesAsText(Uint8List bytes) => String.fromCharCodes(bytes);

Object? _effectToMap(SdlEffect effect) {
  switch (effect) {
    case SdlFrameEffect(:final frame):
      return <String, Object?>{
        'frame': frame.type.mnemonic,
        'command': frame.isCommand,
        'pf': frame.pollFinal,
        if (frame.nr != null) 'nr': frame.nr,
        if (frame.ns != null) 'ns': frame.ns,
      };
    case SdlSignalEffect(:final verb):
      return <String, Object?>{'dl': verb.canonical};
    case SdlLmEffect(:final verb):
      return <String, Object?>{'lm': verb.canonical};
    case SdlInternalEffect(:final verb, :final detail):
      final rendered = switch (detail) {
        Uint8List() => _bytesAsText(detail),
        String() => detail,
        null => null,
        _ => detail.toString(),
      };
      return <String, Object?>{
        'internal': verb.canonical,
        if (rendered != null) 'detail': rendered,
      };
    case SdlMdlEffect(:final verb):
      return <String, Object?>{'internal': verb.canonical};
  }
}

void _checkEffect(Object? actualEffect, Object? expectedEffect, String context) {
  final actual = actualEffect as Map<String, Object?>;
  final expected = expectedEffect as Map<Object?, Object?>;
  for (final key in expected.keys) {
    final keyText = key.toString();
    expect(actual.containsKey(keyText), isTrue, reason: '$context: effect missing $keyText in $actual');
    expect(actual[keyText], expected[key],
        reason: '$context: effect $keyText mismatch, actual $actual expected $expected');
  }
}

void _checkEffects(List<SdlEffect> actual, Object? expected, String context) {
  if (expected == null) return;
  final expectedList = expected as YamlList;
  final actualMaps = actual.map(_effectToMap).toList();
  expect(actualMaps.length, expectedList.length, reason: '$context: effects $actualMaps expected $expectedList');
  for (var i = 0; i < expectedList.length; i++) {
    _checkEffect(actualMaps[i], expectedList[i], '$context effect $i');
  }
}

String? _queueLabel(IFrameEntry entry) =>
    entry.originalNs != null ? 'I(ns=${entry.originalNs})' : _bytesAsText(entry.data);

void main() {
  final events = _eventsByCanonical();
  final traceDir = Directory('test/traces');
  final traceFiles = traceDir.listSync().whereType<File>().where((f) => f.path.endsWith('.trace.yaml')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('all golden traces are present', () {
    expect(traceFiles, isNotEmpty);
  });

  test('trace steps require pf and the applicable nr/ns fields', () {
    final events = _eventsByCanonical();
    expect(
      () => _buildInjectedEvent(events['RR_received']!, <Object?, Object?>{
        'event': 'RR_received',
        'command': false,
        'pf': false,
      }),
      throwsA(isA<StateError>()),
    );
    expect(
      () => _buildInjectedEvent(events['RR_received']!, <Object?, Object?>{
        'event': 'RR_received',
        'command': false,
        'nr': 1,
      }),
      throwsA(isA<StateError>()),
    );
    expect(
      () => _buildInjectedEvent(events['I_received']!, <Object?, Object?>{
        'event': 'I_received',
        'pf': false,
        'nr': 0,
      }),
      throwsA(isA<StateError>()),
    );
    expect(
      () => _buildInjectedEvent(events['I_received']!, <Object?, Object?>{
        'event': 'I_received',
        'pf': false,
        'ns': 0,
      }),
      throwsA(isA<StateError>()),
    );
    expect(
      () => _buildInjectedEvent(events['UA_received']!, <Object?, Object?>{
        'event': 'UA_received',
      }),
      throwsA(isA<StateError>()),
    );
  });

  for (final file in traceFiles) {
    final name = file.uri.pathSegments.last.replaceAll('.trace.yaml', '');
    test('golden trace $name', () {
      final raw = loadYaml(file.readAsStringSync()) as Map<Object?, Object?>;
      if (name == 'seeded-replay-undeclared') {
        // This is a deliberately broken trace pinning the trace-format rule
        // that a step without replayed: asserts no replay. Replay it and
        // expect the harness to reject it.
        expect(() => _replayTrace(raw, events), throwsA(isA<TestFailure>()));
        return;
      }
      _replayTrace(raw, events);
    });
  }

  // The upstream strict-xfail traces document confirmed figure defects. The
  // default quirk profile corrects them, so the replay above passes. Under the
  // strictly faithful profile the tables behave as drawn and these stay known
  // failures, exactly as the upstream traces say.
  const knownTableFaults = <String, String>{
    'dl-connect-v22-awaits-v22':
        'figc4.1/4.2 Disconnected DL_CONNECT_request routes to AwaitingConnection not AwaitingV22Connection; ax25spec#44',
    'dl-flow-off-sets-busy':
        'figc4.4 Connected DL_FLOW_OFF_request busy actions on the own_receiver_busy Yes branch; ax25spec#43',
    'frmr-fallback-downgrades-to-sabm':
        'figc4.6 AwaitingV22Connection FRMR_received calls Establish Data Link before set_version_2_0; ax25spec#45',
    'dm-to-sabme-degrades-to-v20':
        'figc4.6 AwaitingV22Connection DM_received F=1 disconnects without v2.0 fallback; ax25spec#48',
  };
  for (final entry in knownTableFaults.entries) {
    test('known table fault ${entry.key}: ${entry.value}', () {
      final file = File('test/traces/${entry.key}.trace.yaml');
      final raw = loadYaml(file.readAsStringSync()) as Map<Object?, Object?>;
      expect(
        () => _replayTrace(raw, events, quirks: Ax25SessionQuirks.strictlyFaithful),
        throwsA(isA<TestFailure>()),
        reason: entry.value,
      );
    });
  }
}

void _replayTrace(Map<Object?, Object?> trace, Map<String, Ax25Event> events,
    {Ax25SessionQuirks quirks = Ax25SessionQuirks.defaults}) {
  final initial = trace['initial'] as Map<Object?, Object?>;
  final state = initial['state'] as String;
  final vars = (initial['variables'] as Map<Object?, Object?>?) ?? const <Object?, Object?>{};
  final timers = (initial['timers'] as Map<Object?, Object?>?) ?? const <Object?, Object?>{};

  final ctx = Ax25SessionContext(
    local: Callsign('LOCAL'),
    remote: Callsign('REMOTE'),
    quirks: quirks,
  );
  void setVar(String key, Object? value) {
    switch (key) {
      case 'vs':
        ctx.vs = value as int;
      case 'va':
        ctx.va = value as int;
      case 'vr':
        ctx.vr = value as int;
      case 'rc':
        ctx.rc = value as int;
      case 'k':
        ctx.k = value as int;
      case 'n1':
        ctx.n1 = value as int;
      case 'n2':
        ctx.n2 = value as int;
      case 'modulo':
        ctx.isExtended = value == 128;
      case 'version_2_2':
        ctx.version22 = value as bool;
      case 'srej_enabled':
        ctx.srejEnabled = value as bool;
        if (value) {
          ctx.implicitReject = false;
          ctx.rejectMode = RejectMode.selective;
        }
      case 'half_duplex':
        ctx.halfDuplex = value as bool;
      case 'layer_3_initiated':
        ctx.layer3Initiated = value as bool;
      case 'own_receiver_busy':
        ctx.ownReceiverBusy = value as bool;
      case 'peer_receiver_busy':
        ctx.peerReceiverBusy = value as bool;
      case 'reject_exception':
        ctx.rejectException = value as bool;
      case 'sreject_exception':
        ctx.srejExceptionCount = value as int;
      case 'ack_pending':
        ctx.acknowledgePending = value as bool;
      default:
        break;
    }
  }

  for (final entry in vars.entries) {
    setVar(entry.key as String, entry.value);
  }
  // Seed retained frames for a mid-link snapshot where V(s) is ahead of V(a).
  var ns = ctx.va;
  final m = modulusOf(ctx);
  while (ns != ctx.vs) {
    ctx.sentIFrames[ns] = IFrameData(Uint8List.fromList([0x41]), 0xf0);
    ns = (ns + 1) % m;
  }

  final scheduler = TraceTimerScheduler();
  for (final entry in timers.entries) {
    if (entry.value == 'running') scheduler.running.add((entry.key as String).toUpperCase());
  }

  final sendFrames = <Ax25Frame>[];
  final hooks = SdlHooks(
    sendFrame: sendFrames.add,
    emitUpward: (DataLinkSignal _) {},
    emitMdlSignal: (MdlSignal _) {},
    onLmSeizeRequest: () => false,
  );
  final driver = SdlDriver(
    kind: SdlMachineKind.dataLink,
    context: ctx,
    statePages: dataLinkPages,
    initialState: state,
    scheduler: scheduler,
    hooks: hooks,
    subroutines: DefaultSubroutineRegistry(pages: dataLinkSubroutinePages()),
    autoDrainIFrameQueue: false,
  );

  final steps = trace['steps'] as YamlList;
  for (var stepIndex = 0; stepIndex < steps.length; stepIndex++) {
    final step = steps[stepIndex] as Map<Object?, Object?>;
    final inject = step['inject'] as Map<Object?, Object?>;
    final eventName = events[inject['event'] as String]!;
    final atoms = inject['atoms'] as Map<Object?, Object?>?;
    if (atoms != null && atoms.containsKey('able_to_establish')) {
      ctx.acceptIncoming = atoms['able_to_establish'] as bool;
    }
    final event = _buildInjectedEvent(eventName, inject);
    final result = driver.postEvent(event);
    final expectMap = (step['expect'] as Map<Object?, Object?>?) ?? const <Object?, Object?>{};
    final isSave = expectMap['transition'] == 'save';
    if (isSave) {
      expect(result.root?.transitionId, 'save', reason: 'step $stepIndex');
    } else if (expectMap.containsKey('transition')) {
      expect(result.root?.transitionId, expectMap['transition'], reason: 'step $stepIndex');
    }
    if (expectMap.containsKey('state')) {
      expect(driver.state, expectMap['state'], reason: 'step $stepIndex state');
    }
    if (expectMap.containsKey('effects')) {
      _checkEffects(result.root?.effects ?? const <SdlEffect>[], expectMap['effects'], 'step $stepIndex root');
    }
    if (expectMap.containsKey('replayed')) {
      final expectedReplays = expectMap['replayed'] as YamlList;
      expect(result.replayed.length, expectedReplays.length, reason: 'step $stepIndex replayed count');
      for (var i = 0; i < expectedReplays.length; i++) {
        final expectedReplay = expectedReplays[i] as Map<Object?, Object?>;
        final actual = result.replayed[i];
        expect(actual.event.name.canonical, expectedReplay['event'], reason: 'step $stepIndex replay $i event');
        if (expectedReplay.containsKey('transition')) {
          expect(actual.transitionId, expectedReplay['transition'], reason: 'step $stepIndex replay $i transition');
        }
        if (expectedReplay.containsKey('state')) {
          expect(actual.stateAfter, expectedReplay['state'], reason: 'step $stepIndex replay $i state');
        }
        if (expectedReplay.containsKey('effects')) {
          _checkEffects(actual.effects, expectedReplay['effects'], 'step $stepIndex replay $i');
        }
      }
    } else {
      expect(result.replayed, isEmpty, reason: 'step $stepIndex declares no replayed:');
    }
    if (expectMap.containsKey('held')) {
      final expectedHeld = (expectMap['held'] as YamlList).cast<String>().toList();
      final actualHeld = ctx.heldEvents.map((e) => e.name.canonical).toList();
      expect(actualHeld, expectedHeld, reason: 'step $stepIndex held');
    }
    if (expectMap.containsKey('variables')) {
      final expectedVars = expectMap['variables'] as Map<Object?, Object?>;
      for (final entry in expectedVars.entries) {
        final key = entry.key as String;
        final expected = entry.value;
        final actual = switch (key) {
          'vs' => ctx.vs,
          'va' => ctx.va,
          'vr' => ctx.vr,
          'rc' => ctx.rc,
          'modulo' => ctx.isExtended ? 128 : 8,
          'version_2_2' => ctx.version22,
          'k' => ctx.k,
          'n1' => ctx.n1,
          'n2' => ctx.n2,
          'srej_enabled' => ctx.srejEnabled,
          'half_duplex' => ctx.halfDuplex,
          'layer_3_initiated' => ctx.layer3Initiated,
          'own_receiver_busy' => ctx.ownReceiverBusy,
          'peer_receiver_busy' => ctx.peerReceiverBusy,
          'reject_exception' => ctx.rejectException,
          'sreject_exception' => ctx.srejExceptionCount,
          'ack_pending' => ctx.acknowledgePending,
          _ => throw StateError('unknown trace variable $key'),
        };
        expect(actual, expected, reason: 'step $stepIndex variable $key');
      }
    }
    if (expectMap.containsKey('timers')) {
      final expectedTimers = expectMap['timers'] as Map<Object?, Object?>;
      for (final entry in expectedTimers.entries) {
        final timerName = (entry.key as String).toUpperCase();
        final expected = entry.value as String;
        final actual = scheduler.isRunning(timerName) ? 'running' : 'stopped';
        expect(actual, expected, reason: 'step $stepIndex timer $timerName');
      }
    }
    if (expectMap.containsKey('queue')) {
      final expectedQueue = (expectMap['queue'] as YamlList).cast<String>().toList();
      final actualQueue = ctx.iFrameQueue.map(_queueLabel).toList();
      expect(actualQueue, expectedQueue, reason: 'step $stepIndex queue');
    }
  }
}

bool _requireBool(Map<Object?, Object?> inject, String key, String eventName) {
  final value = inject[key];
  if (value is! bool) {
    throw StateError('trace step $eventName is missing boolean `$key`');
  }
  return value;
}

int _requireInt(Map<Object?, Object?> inject, String key, String eventName) {
  final value = inject[key];
  if (value is! int) {
    throw StateError('trace step $eventName is missing integer `$key`');
  }
  return value;
}

SdlEvent _buildInjectedEvent(Ax25Event eventName, Map<Object?, Object?> inject) {
  final dataString = inject['data'] as String?;
  final data = dataString == null ? null : Uint8List.fromList(dataString.codeUnits);
  final command = inject['command'] as bool?;
  final eventText = eventName.canonical;
  bool? pf;
  int? nr;
  int? ns;
  switch (eventName) {
    case Ax25Event.iReceived:
      pf = _requireBool(inject, 'pf', eventText);
      nr = _requireInt(inject, 'nr', eventText);
      ns = _requireInt(inject, 'ns', eventText);
    case Ax25Event.rrReceived:
    case Ax25Event.rnrReceived:
    case Ax25Event.rejReceived:
    case Ax25Event.srejReceived:
      pf = _requireBool(inject, 'pf', eventText);
      nr = _requireInt(inject, 'nr', eventText);
    case Ax25Event.uiReceived:
    case Ax25Event.sabmReceived:
    case Ax25Event.sabmeReceived:
    case Ax25Event.discReceived:
    case Ax25Event.uaReceived:
    case Ax25Event.dmReceived:
    case Ax25Event.frmrReceived:
      pf = _requireBool(inject, 'pf', eventText);
    default:
      break;
  }

  switch (eventName) {
    case Ax25Event.dlDataRequest:
      return SdlEvent.data(eventName, data ?? const <int>[], pid: Ax25Pid.noLayer3);
    case Ax25Event.dlUnitDataRequest:
      return SdlEvent.data(eventName, data ?? const <int>[], pid: Ax25Pid.noLayer3);
    case Ax25Event.iFramePopsOffQueue:
      return SdlEvent.data(eventName, data ?? const <int>[], pid: Ax25Pid.noLayer3);
    case Ax25Event.iReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.i(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          nr: nr!,
          ns: ns!,
          info: data ?? const <int>[],
          pid: Ax25Pid.noLayer3,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.rrReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.rr(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          nr: nr!,
          isCommand: command ?? true,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.rnrReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.rnr(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          nr: nr!,
          isCommand: command ?? true,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.rejReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.rej(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          nr: nr!,
          isCommand: command ?? true,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.srejReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.srej(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          nr: nr!,
          isCommand: command ?? true,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.uiReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.ui(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          info: data ?? const <int>[],
          pid: Ax25Pid.noLayer3,
          isCommand: command ?? true,
          pollFinal: pf!,
        ),
      );
    case Ax25Event.sabmReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.sabm(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          pollFinal: pf!,
        ),
      );
    case Ax25Event.sabmeReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.sabme(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          pollFinal: pf!,
        ),
      );
    case Ax25Event.discReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.disc(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          pollFinal: pf!,
        ),
      );
    case Ax25Event.uaReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.ua(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          pollFinal: pf!,
        ),
      );
    case Ax25Event.dmReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.dm(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          pollFinal: pf!,
        ),
      );
    case Ax25Event.frmrReceived:
      return SdlEvent.frame(
        eventName,
        Ax25Frame.frmr(
          destination: Callsign('LOCAL'),
          source: Callsign('REMOTE'),
          info: const <int>[0x00, 0x00, 0x00],
          pollFinal: pf!,
        ),
      );
    default:
      return SdlEvent(eventName);
  }
}
