import 'dart:typed_data';

import 'package:ax25sdl/ax25sdl.dart';

import '../callsign.dart';
import '../frame.dart';
import 'action_dispatcher.dart';
import 'context.dart';
import 'event.dart';
import 'guard_evaluator.dart';
import 'loop_executor.dart';
import 'signals.dart';
import 'subroutine_registry.dart';
import 'timer_scheduler.dart';
import 'transition_context.dart';

enum SdlMachineKind { dataLink, managementDataLink, linkMux }

const Map<String, StatePage> dataLinkPages = <String, StatePage>{
  'Disconnected': dataLinkDisconnected,
  'AwaitingConnection': dataLinkAwaitingConnection,
  'AwaitingV22Connection': dataLinkAwaitingV22Connection,
  'AwaitingRelease': dataLinkAwaitingRelease,
  'Connected': dataLinkConnected,
  'TimerRecovery': dataLinkTimerRecovery,
};

const Map<String, StatePage> managementDataLinkPages = <String, StatePage>{
  'Ready': managementDataLinkReady,
  'Negotiating': managementDataLinkNegotiating,
};

const Map<String, StatePage> linkMuxPages = <String, StatePage>{
  'Idle': linkMuxIdle,
  'SiezePending': linkMuxSiezePending,
  'Seized': linkMuxSeized,
};

const Set<Ax25Event> _frameEventNames = <Ax25Event>{
  Ax25Event.iReceived,
  Ax25Event.rrReceived,
  Ax25Event.rnrReceived,
  Ax25Event.rejReceived,
  Ax25Event.srejReceived,
  Ax25Event.uiReceived,
  Ax25Event.sabmReceived,
  Ax25Event.sabmeReceived,
  Ax25Event.discReceived,
  Ax25Event.uaReceived,
  Ax25Event.dmReceived,
  Ax25Event.frmrReceived,
  Ax25Event.xidReceived,
  Ax25Event.testReceived,
  Ax25Event.iOrSCommandReceived,
  Ax25Event.allOtherCommands,
  Ax25Event.allOtherPrimitivesFromLowerLayer,
  Ax25Event.controlFieldError,
  Ax25Event.infoNotPermittedInFrame,
  Ax25Event.uOrSFrameLengthError,
};

const Set<Ax25Event> _sequenceEventNames = <Ax25Event>{
  Ax25Event.iReceived,
  Ax25Event.rrReceived,
  Ax25Event.rnrReceived,
  Ax25Event.rejReceived,
  Ax25Event.srejReceived,
  Ax25Event.iOrSCommandReceived,
};

/// Drives one connection through the generated SDL transition tables.
final class SdlDriver {
  SdlDriver({
    required this.kind,
    required this.context,
    required this.statePages,
    required String initialState,
    required this.scheduler,
    required this.hooks,
    SubroutineInvoker? subroutines,
    this.autoDrainIFrameQueue = true,
    this.t3 = const Duration(seconds: 30),
    this.tm201 = const Duration(seconds: 3),
    this.defaultSrtMs = 3000,
    this.initialT2Ms = 3000,
  }) : _state = initialState {
    _subroutines = subroutines ?? DefaultSubroutineRegistry(pages: _defaultPagesFor(kind));
    _guards = GuardEvaluator(
      (atom) => evaluateGuardAtom(atom, context, scheduler, _currentTrigger),
    );
    _dispatcher = ActionDispatcher(
      t3Ms: t3,
      tm201Ms: tm201,
      onTimerExpiry: _onTimerExpiry,
      defaultSrtMs: defaultSrtMs,
      initialT2Ms: initialT2Ms,
    );
    if (_subroutines is DefaultSubroutineRegistry) {
      _subroutines.wire(_dispatcher, _guards);
    }
  }

  final SdlMachineKind kind;
  final Ax25SessionContext context;
  final Map<String, StatePage> statePages;
  final LinkTimerScheduler scheduler;
  final SdlHooks hooks;
  final bool autoDrainIFrameQueue;
  final Duration t3;
  final Duration tm201;
  final double defaultSrtMs;
  final int initialT2Ms;

  late final SubroutineInvoker _subroutines;
  late final GuardEvaluator _guards;
  late final ActionDispatcher _dispatcher;

  String _state;
  SdlEvent? _currentTrigger;
  bool _processing = false;
  final List<_QueuedInput> _queue = <_QueuedInput>[];
  final List<SdlEvent> _pendingEvents = <SdlEvent>[];

  // Data-link quirk bookkeeping.
  bool _vaAdvancedSinceT1Expiry = false;
  Uint8List? _connectingUa;
  SdlEvent? _droppedUa;
  Uint8List? _lastFrameZero;
  bool _peerCallAnswered = false;

  String get state => _state;

  void setState(String state) {
    if (!statePages.containsKey(state)) {
      throw StateError('unknown SDL state $state');
    }
    _state = state;
  }

  static List<SubroutinesPage> _defaultPagesFor(SdlMachineKind kind) => switch (kind) {
        SdlMachineKind.dataLink => dataLinkSubroutinePages(),
        SdlMachineKind.managementDataLink => managementDataLinkSubroutinePages(),
        SdlMachineKind.linkMux => linkMuxSubroutinePages(),
      };

  SdlPostResult postEvent(SdlEvent event) {
    final result = SdlPostResult();
    _queue.add(_QueuedInput(event, result));
    _pump();
    return result;
  }

  /// Runs the queued I-frame drain after the lower layer reports progress.
  void kick() {
    if (_processing) return;
    _processing = true;
    try {
      if (autoDrainIFrameQueue && kind == SdlMachineKind.dataLink) {
        _drainIFrameQueue();
      }
      _drainPendingEvents();
      hooks.onIdle?.call();
    } finally {
      _processing = false;
    }
  }

  void _pump() {
    if (_processing) return;
    _processing = true;
    try {
      while (_queue.isNotEmpty) {
        final item = _queue.removeAt(0);
        final record = SdlDispatchRecord(event: item.event);
        item.result.root = record;
        _dispatchFigure(item.event, record);
        _releaseHeld(item.result);
        _drainPendingEvents();
        if (autoDrainIFrameQueue && kind == SdlMachineKind.dataLink) {
          _drainIFrameQueue();
        }
      }
      hooks.onIdle?.call();
    } finally {
      _processing = false;
    }
  }

  void _drainPendingEvents() {
    while (_pendingEvents.isNotEmpty) {
      final event = _pendingEvents.removeAt(0);
      final record = SdlDispatchRecord(event: event);
      _dispatchFigure(event, record);
      final temp = SdlPostResult()..root = record;
      _releaseHeld(temp);
      if (autoDrainIFrameQueue && kind == SdlMachineKind.dataLink) {
        _drainIFrameQueue();
      }
    }
  }

  void _releaseHeld(SdlPostResult result) {
    while (context.heldEvents.isNotEmpty) {
      final page = statePages[_state];
      if (page == null) return;
      var index = -1;
      for (var i = 0; i < context.heldEvents.length; i++) {
        if (!page.saves.contains(context.heldEvents[i].name)) {
          index = i;
          break;
        }
      }
      if (index < 0) return;
      final event = context.heldEvents.removeAt(index);
      final record = SdlDispatchRecord(event: event);
      result.replayed.add(record);
      _dispatchFigure(event, record);
      _drainPendingEvents();
    }
  }

  void _dispatchFigure(SdlEvent event, SdlDispatchRecord record) {
    final page = statePages[_state];
    if (page == null) {
      throw StateError('no SDL page for current state $_state');
    }
    if (page.saves.contains(event.name)) {
      context.heldEvents.add(event);
      record.transitionId = 'save';
      record.stateAfter = _state;
      return;
    }

    if (kind == SdlMachineKind.dataLink &&
        event.name == Ax25Event.iFramePopsOffQueue &&
        context.iFrameQueue.isNotEmpty) {
      context.iFrameQueue.removeAt(0);
    }

    if (kind == SdlMachineKind.dataLink) {
      if (event.name == Ax25Event.t1Expiry && context.quirks.ax25Spec9AckProgressResetsRc) {
        if (_vaAdvancedSinceT1Expiry && context.rc > 1) {
          context.rc = 1;
        }
        _vaAdvancedSinceT1Expiry = false;
      }

      if (_isRepeatedConnectSabm(event)) {
        _reacknowledgeConnectSabm(event, record);
        record.transitionId = 'pinned:repeated_connect_sabm';
        record.stateAfter = _state;
        return;
      }

      if (_isUaOnUpLink(event)) {
        _droppedUa = event;
        record.transitionId = 'pinned:unexpected_ua_ignored';
        record.stateAfter = _state;
        _currentTrigger = event;
        try {
          // No effects; the UA is dropped before dispatch.
        } finally {
          _currentTrigger = null;
        }
        return;
      }

      if (_isRepeatedConnectUa(event)) {
        record.transitionId = 'pinned:repeated_connect_ua_ignored';
        record.stateAfter = _state;
        return;
      }

      final droppedUa = _droppedUa;
      if (droppedUa != null && _peerSequenceRestarted(event)) {
        _droppedUa = null;
        final tempRecord = SdlDispatchRecord(event: droppedUa);
        _dispatchFigure(droppedUa, tempRecord);
      } else if (droppedUa != null && _isInSequenceIFrame(event)) {
        _droppedUa = null;
      }
    }

    _currentTrigger = event;
    try {
      final rawMatch = _findMatchingTransition(page, event);
      if (rawMatch == null) {
        record.transitionId = 'unhandled';
        record.stateAfter = _state;
        hooks.onUnhandledEvent?.call(event, _state);
        return;
      }
      final match = kind == SdlMachineKind.dataLink ? _resolveDmDegradeMatch(rawMatch, page, event) : rawMatch;
      record.transitionId = match.id;
      final stateBefore = _state;
      final vaBefore = context.va;

      final pending = PendingFrame();
      final tx = TransitionContext(
        context: context,
        scheduler: scheduler,
        event: event,
        pending: pending,
        subroutines: _subroutines,
        hooks: hooks,
        record: record,
        postEvent: _pendingEvents.add,
      );
      if (kind == SdlMachineKind.dataLink) {
        _applyPreExecutionQuirks(match, event);
        if (event.name == Ax25Event.dlFlowOffRequest || event.name == Ax25Event.dlFlowOnRequest) {
          // figc4.4 t05/t06 omit the N(r) := V(r) staging before RNR/RR;
          // the SDL assumes V(r) implicitly (packet.net ActionDispatcher
          // BuildSFrame remarks). Supply it explicitly for these two verbs.
          tx.pending.nr = context.vr;
        }
      }
      executeWithLoops(match.actions, match.loops, _dispatcher, _guards, tx, _state);
      _state = kind == SdlMachineKind.dataLink ? _resolveNextState(match) : match.next;
      record.stateAfter = _state;

      if (kind == SdlMachineKind.dataLink &&
          (event.name == Ax25Event.sabmReceived || event.name == Ax25Event.sabmeReceived) &&
          _state == 'Connected') {
        // Accepting an inbound SABM/SABME fixes the reply path to the
        // reversed inbound digipeater chain; later queued I frames and
        // timer-started enquiries must use the same path.
        context.digipeaters = List<Callsign>.unmodifiable(event.frame?.reversePath ?? const <Callsign>[]);
      }

      if (kind == SdlMachineKind.dataLink) {
        _noteConnectingUa(event, stateBefore);
        _notePeerCall(event);
        _noteFrameZero(event, stateBefore);
        if (context.va != vaBefore) _vaAdvancedSinceT1Expiry = true;
      }
      hooks.onDispatchFinished?.call();
    } finally {
      _currentTrigger = null;
    }
  }

  TransitionSpec? _findMatchingTransition(StatePage page, SdlEvent event) {
    final candidates = page.transitions.where((transition) => transition.on == event.name).toList();
    if (candidates.isEmpty) {
      return null;
    }
    final matching = <TransitionSpec>[];
    for (final transition in candidates) {
      if (_guards.evaluate(transition.guard)) matching.add(transition);
    }
    if (matching.isEmpty) {
      throw SdlTableException(
        SdlTableErrorKind.noGuardMatch,
        'state $_state, event ${event.name.canonical}: no guard matched (${candidates.map((t) => t.id).join(', ')})',
      );
    }
    if (matching.length > 1) {
      throw SdlTableException(
        SdlTableErrorKind.ambiguousTransition,
        'state $_state, event ${event.name.canonical}: ${matching.length} transitions match '
        '(${matching.map((t) => t.id).join(', ')})',
      );
    }
    return matching.single;
  }

  TransitionSpec _resolveDmDegradeMatch(TransitionSpec match, StatePage page, SdlEvent event) {
    if (!context.quirks.ax25Spec48DmRejectionDegradesToV20 ||
        !context.version22 ||
        event.name != Ax25Event.dmReceived ||
        (event.frame?.pollFinal ?? false) != true ||
        match.from != 'AwaitingV22Connection') {
      return match;
    }
    for (final transition in page.transitions) {
      if (transition.on == Ax25Event.frmrReceived) return transition;
    }
    return match;
  }

  void _applyPreExecutionQuirks(TransitionSpec match, SdlEvent event) {
    if (context.version22 && match.from == 'AwaitingV22Connection') {
      if (event.name == Ax25Event.frmrReceived && context.quirks.ax25Spec45FrmrFallbackReestablishesV20) {
        context.isExtended = false;
        context.version22 = false;
      }
      if (event.name == Ax25Event.dmReceived &&
          (event.frame?.pollFinal ?? false) &&
          context.quirks.ax25Spec48DmRejectionDegradesToV20) {
        context.isExtended = false;
        context.version22 = false;
      }
    }
  }

  String _resolveNextState(TransitionSpec match) {
    if (context.quirks.ax25Spec44Mod128ConnectRoutesToV22 &&
        context.isExtended &&
        match.from == 'Disconnected' &&
        match.on == Ax25Event.dlConnectRequest &&
        match.next == 'AwaitingConnection') {
      return 'AwaitingV22Connection';
    }
    return match.next;
  }

  void _onTimerExpiry(String name) {
    if (name == 'T1') context.t1HadExpired = true;
    final event = switch (name) {
      'T1' => Ax25Event.t1Expiry,
      'T3' => Ax25Event.t3Expiry,
      'TM201' => Ax25Event.tm201Expiry,
      _ => null,
    };
    if (event == null) return;
    postEvent(SdlEvent(event));
  }

  void _reacknowledgeConnectSabm(SdlEvent event, SdlDispatchRecord record) {
    final frame = Ax25Frame.ua(
      destination: context.remote,
      source: context.local,
      digipeaters: event.frame?.reversePath ?? const [],
      pollFinal: event.frame?.pollFinal ?? false,
    );
    record.effects.add(SdlFrameEffect(frame));
    hooks.sendFrame(frame);
    hooks.onDispatchFinished?.call();
  }

  bool _isRepeatedConnectSabm(SdlEvent event) {
    if (!context.quirks.ax25Spec50RepeatedConnectSabmReacknowledged || !_peerCallAnswered) return false;
    if (_state != 'Connected' && _state != 'TimerRecovery') return false;
    if (event.name == Ax25Event.sabmReceived) return !context.isExtended;
    if (event.name == Ax25Event.sabmeReceived) return context.isExtended;
    return false;
  }

  bool _isUaOnUpLink(SdlEvent event) =>
      context.quirks.ax25Spec114UnexpectedUaIgnored &&
      event.name == Ax25Event.uaReceived &&
      (_state == 'Connected' || _state == 'TimerRecovery');

  bool _peerSequenceRestarted(SdlEvent event) {
    if (event.name != Ax25Event.iReceived ||
        event.frame == null ||
        (_state != 'Connected' && _state != 'TimerRecovery') ||
        event.frame!.ns != 0 ||
        context.vr == 0) {
      return false;
    }
    final seen = _lastFrameZero;
    return seen == null || !_sameBytes(seen, _infoWithPid(event.frame!));
  }

  bool _isInSequenceIFrame(SdlEvent event) {
    if (event.name != Ax25Event.iReceived || event.frame == null) return false;
    final ns = event.frame!.ns;
    return ns != null && ns != 0 && ns == context.vr;
  }

  bool _isRepeatedConnectUa(SdlEvent event) {
    final connecting = _connectingUa;
    if (connecting == null || !_frameEventNames.contains(event.name)) return false;
    if (event.name == Ax25Event.uaReceived &&
        event.frame != null &&
        context.quirks.ax25Spec114RepeatedConnectUaIgnored &&
        _state == 'Connected' &&
        _sameBytes(encodeFrame(event.frame!), connecting)) {
      return true;
    }
    _connectingUa = null;
    return false;
  }

  void _noteConnectingUa(SdlEvent event, String stateBefore) {
    if (_state != 'Connected' && _state != 'TimerRecovery') {
      _droppedUa = null;
    }
    if (_state != 'Connected') {
      _connectingUa = null;
    } else if (context.quirks.ax25Spec114RepeatedConnectUaIgnored &&
        event.name == Ax25Event.uaReceived &&
        event.frame != null &&
        (stateBefore == 'AwaitingConnection' || stateBefore == 'AwaitingV22Connection')) {
      _connectingUa = encodeFrame(event.frame!);
    }
  }

  void _notePeerCall(SdlEvent event) {
    final connected = _state == 'Connected' || _state == 'TimerRecovery';
    final connecting = _state == 'AwaitingConnection' || _state == 'AwaitingV22Connection';
    if (!context.quirks.ax25Spec50RepeatedConnectSabmReacknowledged || !(connected || connecting)) {
      _peerCallAnswered = false;
      return;
    }
    final answered = (event.name == Ax25Event.sabmReceived && (connected || _state == 'AwaitingConnection')) ||
        (event.name == Ax25Event.sabmeReceived && (connected || _state == 'AwaitingV22Connection'));
    if (answered) {
      _peerCallAnswered = context.vs == 0 && context.va == 0 && context.vr == 0;
    } else if (_sequenceEventNames.contains(event.name)) {
      _peerCallAnswered = false;
    }
  }

  void _noteFrameZero(SdlEvent event, String stateBefore) {
    if (_state != 'Connected' && _state != 'TimerRecovery') {
      _lastFrameZero = null;
    } else if (event.name == Ax25Event.iReceived &&
        event.frame != null &&
        event.frame!.ns == 0 &&
        (stateBefore == 'Connected' || stateBefore == 'TimerRecovery')) {
      _lastFrameZero = _infoWithPid(event.frame!);
    }
  }

  bool _canTransmitIFrame() {
    if (_state != 'Connected' && _state != 'TimerRecovery') return false;
    if (context.peerReceiverBusy) return false;
    final m = modulusOf(context);
    final outstanding = (context.vs - context.va + m) % m;
    return outstanding < effectiveWindow(context);
  }

  void _drainIFrameQueue() {
    while (context.iFrameQueue.isNotEmpty) {
      final head = context.iFrameQueue.first;
      if (head.originalNs != null) {
        if (context.peerReceiverBusy) break;
        if (_state != 'Connected' && _state != 'TimerRecovery') break;
        context.iFrameQueue.removeAt(0);
        _emitOldIFrame(head);
        hooks.onDispatchFinished?.call();
        continue;
      }
      if (!_canTransmitIFrame()) break;
      final event = SdlEvent.data(
        Ax25Event.iFramePopsOffQueue,
        head.data,
        pid: head.pid,
        digipeaters: head.digipeaters,
      );
      final record = SdlDispatchRecord(event: event);
      _dispatchFigure(event, record);
      final temp = SdlPostResult()..root = record;
      _releaseHeld(temp);
      _drainPendingEvents();
    }
  }

  void _emitOldIFrame(IFrameEntry entry) {
    final frame = Ax25Frame.i(
      destination: context.remote,
      source: context.local,
      digipeaters: entry.digipeaters,
      nr: context.vr,
      ns: entry.originalNs!,
      info: entry.data,
      pid: entry.pid,
      pollFinal: false,
      extended: context.isExtended,
    );
    hooks.sendFrame(frame);
    context.acknowledgePending = false;
    if (!scheduler.isRunning('T1')) {
      scheduler.cancel('T3');
      scheduler.arm('T1', Duration(milliseconds: context.t1vMs.round()), () => _onTimerExpiry('T1'));
    }
  }

  static Uint8List _infoWithPid(Ax25Frame frame) {
    final info = frame.info;
    final bytes = Uint8List(info.length + 1);
    bytes[0] = frame.pid ?? 0;
    bytes.setAll(1, info);
    return bytes;
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

final class _QueuedInput {
  _QueuedInput(this.event, this.result);

  final SdlEvent event;
  final SdlPostResult result;
}

// Keep the unused import warning away while retaining the type in docs.
typedef LinkDataSignal = DataLinkSignal;
