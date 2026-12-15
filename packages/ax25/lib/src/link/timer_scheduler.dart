import 'package:modem_host/modem_host.dart';

/// Arms, cancels and queries the named SDL timers.
abstract interface class LinkTimerScheduler {
  void arm(String name, Duration duration, void Function() onExpiry);
  void cancel(String name);
  bool isRunning(String name);
  Duration timeRemaining(String name);

  /// Suspends every timer (PH-BUSY). Remaining times are preserved.
  void suspendAll();

  /// Resumes timers suspended by [suspendAll] (PH-QUIET).
  void resumeAll();

  /// Holds one named timer (for example T1 through a receive bracket).
  void holdTimer(String name);

  /// Releases a hold placed by [holdTimer].
  void releaseTimer(String name);
}

final class _ArmedTimer {
  _ArmedTimer(this.name, this.onExpiry);

  final String name;
  final void Function() onExpiry;
  ClockTimer? timer;
  Duration remaining = Duration.zero;
  Duration? deadline;
  Object? generation;
  bool running = false;
  bool suspended = false;
}

/// A timer scheduler on the injected [Clock].
final class ClockTimerScheduler implements LinkTimerScheduler {
  ClockTimerScheduler(this.clock);

  final Clock clock;
  final Map<String, _ArmedTimer> _timers = <String, _ArmedTimer>{};
  final Map<String, int> _holds = <String, int>{};
  int _globalSuspends = 0;

  @override
  void arm(String name, Duration duration, void Function() onExpiry) {
    _cancelUnderlying(name);
    final timer = _ArmedTimer(name, onExpiry);
    _timers[name] = timer;
    timer.running = true;
    if (_isPaused(name)) {
      timer.suspended = true;
      timer.remaining = duration;
    } else {
      _schedule(timer, duration);
    }
  }

  // T2 is the maximum delay before an acknowledgement, not a wait for the
  // peer: a busy channel or a hold on another timer must never freeze it.
  bool _isPaused(String name) => name != 'T2' && (_globalSuspends > 0 || (_holds[name] ?? 0) > 0);

  void _schedule(_ArmedTimer timer, Duration delay) {
    if (delay.isNegative) delay = Duration.zero;
    final generation = Object();
    timer.generation = generation;
    timer.remaining = delay;
    timer.deadline = clock.now + delay;
    timer.timer = clock.schedule(delay, () {
      if (!identical(timer.generation, generation) || !timer.running || timer.suspended) {
        return;
      }
      timer.running = false;
      timer.timer = null;
      timer.remaining = Duration.zero;
      timer.deadline = null;
      timer.generation = null;
      timer.onExpiry();
    });
  }

  void _cancelUnderlying(String name) {
    final old = _timers.remove(name);
    if (old != null) {
      old.running = false;
      old.timer?.cancel();
      old.timer = null;
      old.generation = null;
    }
  }

  @override
  void cancel(String name) => _cancelUnderlying(name);

  @override
  bool isRunning(String name) => _timers[name]?.running ?? false;

  Duration _timeRemaining(_ArmedTimer timer) {
    final deadline = timer.deadline;
    if (deadline == null) return timer.remaining;
    final left = deadline - clock.now;
    return left.isNegative ? Duration.zero : left;
  }

  @override
  Duration timeRemaining(String name) {
    final timer = _timers[name];
    if (timer == null || !timer.running) return Duration.zero;
    if (timer.suspended) return timer.remaining;
    return _timeRemaining(timer);
  }

  void _pauseNamed(String name) {
    if (name == 'T2') return;
    final timer = _timers[name];
    if (timer == null || !timer.running || timer.suspended) return;
    timer.remaining = _timeRemaining(timer);
    timer.timer?.cancel();
    timer.timer = null;
    timer.generation = null;
    timer.deadline = null;
    timer.suspended = true;
  }

  void _resumeNamed(String name) {
    final timer = _timers[name];
    if (timer == null || !timer.running || !timer.suspended) return;
    if (_isPaused(name)) return;
    timer.suspended = false;
    _schedule(timer, timer.remaining);
  }

  @override
  void suspendAll() {
    _globalSuspends++;
    for (final name in _timers.keys.toList()) {
      if (name == 'T2') continue;
      _pauseNamed(name);
    }
  }

  @override
  void resumeAll() {
    if (_globalSuspends == 0) return;
    _globalSuspends--;
    if (_globalSuspends > 0) return;
    for (final name in _timers.keys.toList()) {
      if (name == 'T2') continue;
      _resumeNamed(name);
    }
  }

  @override
  void holdTimer(String name) {
    if (name == 'T2') return;
    _holds[name] = (_holds[name] ?? 0) + 1;
    _pauseNamed(name);
  }

  @override
  void releaseTimer(String name) {
    if (name == 'T2') return;
    final count = _holds[name] ?? 0;
    if (count <= 0) return;
    if (count == 1) {
      _holds.remove(name);
    } else {
      _holds[name] = count - 1;
    }
    _resumeNamed(name);
  }
}
