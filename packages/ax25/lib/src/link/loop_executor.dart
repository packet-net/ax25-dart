import 'package:ax25sdl/ax25sdl.dart';

import 'guard_evaluator.dart';
import 'transition_context.dart';

/// Minimal structural view of the action dispatcher the loop executor needs.
abstract interface class SdlActionExecutor {
  void execute(List<ActionStep> steps, TransitionContext tx, String stateLabel);
}

const int _maxLoopIterations = 1024;

/// Executes an action chain, expanding each [LoopRange] over its body slice.
void executeWithLoops(
  List<ActionStep> actions,
  List<LoopRange> loops,
  SdlActionExecutor dispatcher,
  GuardEvaluator guards,
  TransitionContext tx,
  String stateLabel,
) {
  if (loops.isEmpty) {
    dispatcher.execute(actions, tx, stateLabel);
    return;
  }
  final ordered = List<LoopRange>.of(loops)..sort((a, b) => a.start.compareTo(b.start));
  var index = 0;
  for (final loop in ordered) {
    if (index < loop.start) {
      dispatcher.execute(actions.sublist(index, loop.start), tx, stateLabel);
    }
    _runLoop(loop, actions, dispatcher, guards, tx, stateLabel);
    index = loop.start + loop.length;
  }
  if (index < actions.length) {
    dispatcher.execute(actions.sublist(index), tx, stateLabel);
  }
}

void _runLoop(
  LoopRange loop,
  List<ActionStep> actions,
  SdlActionExecutor dispatcher,
  GuardEvaluator guards,
  TransitionContext tx,
  String stateLabel,
) {
  final body = actions.sublist(loop.start, loop.start + loop.length);
  var iterations = 0;
  bool shouldContinue() => guards.evaluateTerm(loop.predicate);
  void runBody() {
    dispatcher.execute(body, tx, stateLabel);
    iterations++;
    if (iterations > _maxLoopIterations) {
      throw StateError('SDL loop exceeded $_maxLoopIterations iterations');
    }
  }

  if (loop.testAtEnd) {
    do {
      runBody();
    } while (shouldContinue());
  } else {
    while (shouldContinue()) {
      runBody();
    }
  }
}
