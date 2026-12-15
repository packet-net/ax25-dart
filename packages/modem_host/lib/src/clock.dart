/// Clocks for the host interface.
library;

import 'dart:async';

/// A clock the modem uses for event times and scheduled work.
///
/// Every clock in the package is injectable. Tests pass a [FakeClock] and
/// advance it explicitly, so no test waits on real time.
abstract interface class Clock {
  /// The time on this clock.
  Duration get now;

  /// Runs [callback] once when the clock reaches this instant.
  ///
  /// Throws [ArgumentError] when [delay] is negative.
  ClockTimer schedule(Duration delay, void Function() callback);
}

/// A scheduled callback that can be cancelled before it runs.
abstract interface class ClockTimer {
  /// True until the callback runs or the timer is cancelled.
  bool get isActive;

  /// Prevents the callback from running. Safe to call more than once.
  void cancel();
}

/// A clock backed by the system stopwatch and real timers.
///
/// Hosts use this with a live modem. Tests use [FakeClock] instead.
final class SystemClock implements Clock {
  final Stopwatch _stopwatch = Stopwatch()..start();

  @override
  Duration get now => _stopwatch.elapsed;

  @override
  ClockTimer schedule(Duration delay, void Function() callback) {
    if (delay.isNegative) {
      throw ArgumentError.value(delay, 'delay', 'A clock delay must not be negative.');
    }
    return _SystemTimer(delay, callback);
  }
}

final class _SystemTimer implements ClockTimer {
  late final Timer _timer;
  bool _active = true;

  _SystemTimer(Duration delay, void Function() callback) {
    _timer = Timer(delay, () {
      _active = false;
      callback();
    });
  }

  @override
  bool get isActive => _active;

  @override
  void cancel() {
    if (_active) {
      _active = false;
      _timer.cancel();
    }
  }
}

/// A deterministic clock for tests.
///
/// Time starts at zero and only moves when [advance] is called. Due timers run
/// in due-time order, at their own due time, before [advance] returns.
final class FakeClock implements Clock {
  Duration _now = Duration.zero;
  final List<_FakeTimer> _timers = <_FakeTimer>[];
  int _nextSequence = 0;

  @override
  Duration get now => _now;

  @override
  ClockTimer schedule(Duration delay, void Function() callback) {
    if (delay.isNegative) {
      throw ArgumentError.value(delay, 'delay', 'A clock delay must not be negative.');
    }
    final timer = _FakeTimer(this, _now + delay, _nextSequence++, callback);
    _timers.add(timer);
    return timer;
  }

  /// The number of timers registered and not yet run or cancelled.
  int get activeTimers => _timers.where((timer) => timer.isActive).length;

  /// Moves time forward by [duration], running every timer due on the way.
  ///
  /// A timer scheduled by another timer's callback during the advance runs too
  /// if its due time is within this advance.
  void advance(Duration duration) {
    if (duration.isNegative) {
      throw ArgumentError.value(duration, 'duration', 'A clock advance must not be negative.');
    }
    final target = _now + duration;
    while (true) {
      _FakeTimer? next;
      for (final timer in _timers) {
        if (!timer.isActive || timer.due > target) {
          continue;
        }
        if (next == null || timer.due < next.due || (timer.due == next.due && timer.sequence < next.sequence)) {
          next = timer;
        }
      }
      if (next == null) {
        break;
      }
      _now = next.due;
      next.disarm();
      next.callback();
    }
    _now = target;
  }
}

final class _FakeTimer implements ClockTimer {
  final FakeClock _clock;
  final Duration due;
  final int sequence;
  final void Function() callback;
  bool _active = true;

  _FakeTimer(this._clock, this.due, this.sequence, this.callback);

  @override
  bool get isActive => _active;

  void disarm() {
    if (_active) {
      _active = false;
      _clock._timers.remove(this);
    }
  }

  @override
  void cancel() => disarm();
}
