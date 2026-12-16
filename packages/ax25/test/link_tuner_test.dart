import 'dart:math' as math;

import 'package:ax25/ax25.dart';
import 'package:ax25/ofdm_fm_tuning.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

/// Ported reference vectors from packet-net/pdn-soundmodem
/// tests/Packet.SoundModem.Tests/OfdmFmTool/LinkTunerTests.cs at commit
/// fa5e5ac748a0b25c5f32ff94960c2635472d5623 (the test names and values match).
/// The C# file's all-formats loop needs OfdmFm's StandardFormats/PayloadCodec
/// and its real-burst theory needs the C# StationRig; the former is covered
/// here by the two format-room vectors from that table and the latter is not
/// ported (no station simulator in this pure Dart package).
LinkStateEvent linkState({
  required bool located,
  double? outRate,
  double? backRate,
  int burstRoomBytes = 4096,
  double? replyUpperSeconds = 2.203,
  LinkKnowledge knowledge = LinkKnowledge.ownEstimate,
}) =>
    LinkStateEvent(
      address: LinkAddress.fromAscii('M0XYZ'),
      located: located,
      format: located ? 0 : null,
      rateBitsPerSecond: outRate,
      recommendedRateBitsPerSecond: backRate,
      datagramRoom: 300,
      knowledge: knowledge,
      age: Duration.zero,
      gone: false,
      burstRoom: burstRoomBytes,
      replyWaitUpper: replyUpperSeconds == null ? null : Duration(microseconds: (replyUpperSeconds * 1000000).round()),
    );

Tuning tune(LinkStateEvent state) {
  final update = OfdmFmLinkTuning().onLinkState(state);
  return Tuning(update!.k!, update.t1!);
}

Tuning at(
  double outKbit,
  double backKbit, {
  int burstRoomBytes = 4096,
  double replyUpper = 2.203,
  bool located = true,
}) =>
    tune(linkState(
      located: located,
      outRate: outKbit * 1000,
      backRate: backKbit * 1000,
      burstRoomBytes: burstRoomBytes,
      replyUpperSeconds: replyUpper,
    ));

TransmittedEvent transmitted({Duration replyWaitUpper = Duration.zero, double rate = 70400}) => TransmittedEvent(
      tag: 1,
      address: LinkAddress.fromAscii('M0XYZ'),
      burst: 1,
      format: 0,
      rateBitsPerSecond: rate,
      airtime: const Duration(milliseconds: 100),
      time: const Duration(milliseconds: 100),
      replyWaitTypical: Duration.zero,
      replyWaitUpper: replyWaitUpper,
    );

LinkTuning? burstTuning(double replyWaitSeconds, double backBitsPerSecond) {
  final state = linkState(located: true, outRate: backBitsPerSecond, backRate: backBitsPerSecond);
  final replyWait = Duration(microseconds: (replyWaitSeconds * 1000000).round());
  return OfdmFmLinkTuning().onTransmitted(
    transmitted(replyWaitUpper: replyWait, rate: backBitsPerSecond),
    state,
  );
}

// Literal expected timers from pdn-soundmodem LinkTunerTests.cs at
// fa5e5ac748a0b25c5f32ff94960c2635472d5623, evaluated with
// ReplyWait.PeerDecodeFactor = 1.5 (ReplyWait.cs at ad06f37): 2.203 + 2.5 +
// 1.5*2.5 = 8.453 s, 2.203 + 9.3 + 1.5*9.3 = 25.453 s, and the five-second
// burst timer variants 11.250 s, 28.250 s and 6.250 s.
const Duration timerAt70400 = Duration(milliseconds: 8453);
const Duration timerAt250 = Duration(milliseconds: 25453);
const Duration burstTimerAt70400 = Duration(milliseconds: 11250);
const Duration burstTimerAt250 = Duration(milliseconds: 28250);
const Duration burstTimerAtZeroWait70400 = Duration(milliseconds: 6250);

void main() {
  test('Until_the_link_is_located_and_both_rates_are_known_it_is_one_frame_and_thirty_seconds', () {
    expect(tune(linkState(located: false, outRate: null, backRate: null, burstRoomBytes: 0, replyUpperSeconds: null)),
        const Tuning(1, Duration(seconds: 30)));
    expect(
      tune(linkState(located: false, outRate: 70400, backRate: 70400)),
      const Tuning(1, Duration(seconds: 30)),
      reason: 'not located: the rates are not about this peer yet',
    );
    expect(
      tune(linkState(located: true, outRate: 70400, backRate: null)),
      const Tuning(1, Duration(seconds: 30)),
      reason: 'the way back is not known',
    );
    expect(
      tune(linkState(located: true, outRate: null, backRate: 70400)),
      const Tuning(1, Duration(seconds: 30)),
    );
    expect(
      tune(linkState(located: true, outRate: 0, backRate: 70400)),
      const Tuning(1, Duration(seconds: 30)),
    );
    expect(
      tune(linkState(located: true, outRate: 70400, backRate: 70400, replyUpperSeconds: null)),
      const Tuning(1, Duration(seconds: 30)),
      reason: 'no reply wait: no path to time yet',
    );
  });

  test('The_window_is_the_frames_one_burst_carries', () {
    expect(at(12.5, 12.5, burstRoomBytes: 3574).k, 12, reason: '3574 bytes hold 12 frames of 275');
    expect(at(26.1, 26.1, burstRoomBytes: 7456).k, 27, reason: '7456 bytes hold 27 frames of 275');
    expect(at(70.4, 70.4, burstRoomBytes: 44).k, 1, reason: 'first contact carries less than one full frame');
  });

  test('The_window_is_the_burst_room_divided_by_a_frame_and_its_length', () {
    expect(at(70.4, 70.4, burstRoomBytes: 0).k, 1);
    expect(at(70.4, 70.4, burstRoomBytes: 274).k, 1,
        reason: 'one frame needs 275 bytes, the frame and its two-byte length');
    expect(at(70.4, 70.4, burstRoomBytes: 275).k, 1);
    expect(at(70.4, 70.4, burstRoomBytes: 550).k, 2);
    expect(at(70.4, 70.4, burstRoomBytes: 275 * LinkTuner.mostFrames).k, LinkTuner.mostFrames);
    expect(at(70.4, 70.4, burstRoomBytes: 1000000).k, LinkTuner.mostFrames);
  });

  test('The_window_is_the_frames_one_burst_carries_at_every_rate', () {
    // The two vectors from the C# test's format table which the pure package
    // can evaluate without OfdmFm's PayloadCodec: 12.5 kbit/s gives 3574
    // bytes (12 frames) and 26.1 kbit/s gives 7456 bytes (27 frames).
    for (final (outRate, backRate, room, expected) in <(double, double, int, int)>[
      (12500, 12500, 3574, 12),
      (26100, 26100, 7456, 27),
    ]) {
      final computed = tune(linkState(located: true, outRate: outRate, backRate: backRate, burstRoomBytes: room));
      expect(computed.k, math.min(LinkTuner.mostFrames, math.max(1, room ~/ (LinkTuner.frameBytes + 2))));
      expect(computed.k, expected, reason: 'room $room bytes a burst');
    }
  });

  test('The_timer_is_the_upper_wait_plus_a_full_reply_burst_and_our_decode_of_it', () {
    expect(LinkTuner.peerDecodeFactor, 1.5);
    expect(at(70.4, 70.4).t1v, timerAt70400);
    expect(at(70.4, 0.25).t1v, timerAt250);
  });

  test('A_zero_or_negative_link_state_reply_wait_gives_first_contact', () {
    for (final replyWait in <double>[0.0, -0.5]) {
      expect(
        tune(linkState(located: true, outRate: 70400, backRate: 70400, replyUpperSeconds: replyWait)),
        const Tuning(1, Duration(seconds: 30)),
      );
    }
  });

  test('The_timer_follows_the_rate_back_only', () {
    expect(
      at(70.4, 70.4).t1v,
      at(0.25, 70.4).t1v,
      reason: 'the window follows the rate out, the timer the rate back',
    );
    expect(
      at(70.4, 0.25).t1v,
      greaterThan(at(70.4, 12.5).t1v),
      reason: 'a long frame at the slow back rate makes the reply burst longer',
    );
  });

  test('The_timer_never_falls_under_the_upper_reply_wait', () {
    for (final rate in <double>[250.0, 12500.0, 26100.0, 70400.0, 1e9]) {
      expect(at(70.4, rate / 1000).t1v, greaterThanOrEqualTo(const Duration(microseconds: 2203000)));
    }
  });

  test('The_timer_for_the_burst_that_just_went_is_its_own_upper_wait_plus_a_full_reply_burst_and_our_decode', () {
    expect(burstTuning(5.0, 70400)?.t1, burstTimerAt70400);
    expect(burstTuning(5.0, 250)?.t1, burstTimerAt250);
    expect(burstTuning(-1, 70400), isNull, reason: 'a nonsensical reply wait leaves T1 unchanged');
    expect(burstTuning(0, 70400), isNull, reason: 'a zero reply wait leaves T1 unchanged');
    expect(LinkTuner.timer(-1, 70400), burstTimerAtZeroWait70400, reason: 'the arithmetic is held at no wait');
    expect(() => LinkTuner.timer(5.0, 0), throwsArgumentError);
  });

  test('A_falling_rate_shrinks_the_window_and_lengthens_the_timer', () {
    final fast = at(70.4, 70.4, burstRoomBytes: 20112);
    final middle = at(26.1, 26.1, burstRoomBytes: 7456);
    final slow = at(12.5, 0.25, burstRoomBytes: 3574);
    expect(fast.k, greaterThan(middle.k));
    expect(middle.k, greaterThan(slow.k));
    expect(slow.t1v, greaterThan(fast.t1v));
  });

  test('Policy_maps_LinkStateEvent_fields', () {
    final event = linkState(
      located: true,
      outRate: 70400,
      backRate: 70400,
      burstRoomBytes: 4096,
      replyUpperSeconds: 2.203,
      knowledge: LinkKnowledge.report,
    );
    final update = OfdmFmLinkTuning().onLinkState(event)!;
    expect(update.k, 14);
    expect(update.t1, timerAt70400);
  });

  test('Policy_keeps_a_per_burst_timer_against_a_shorter_link_state', () {
    final policy = OfdmFmLinkTuning();
    final state = linkState(located: true, outRate: 70400, backRate: 70400);
    final burst = policy.onTransmitted(transmitted(replyWaitUpper: const Duration(seconds: 5)), state)!;
    expect(burst.k, isNull);
    expect(burst.t1, burstTimerAt70400);
    final later = policy.onLinkState(
      linkState(
        located: true,
        outRate: 70400,
        backRate: 70400,
        burstRoomBytes: 4096,
        replyUpperSeconds: 0.1,
      ),
    )!;
    expect(later.t1, burstTimerAt70400, reason: 'a later link state cannot shorten a per-burst timer');
    policy.onDisconnected();
    final afterDisconnect = policy.onLinkState(
      linkState(
        located: true,
        outRate: 70400,
        backRate: 70400,
        burstRoomBytes: 4096,
        replyUpperSeconds: 0.1,
      ),
    )!;
    expect(afterDisconnect.t1, lessThan(burstTimerAt70400));
  });

  test('Policy_ignores_a_configured_link_state', () {
    expect(
      OfdmFmLinkTuning()
          .onLinkState(linkState(located: true, outRate: 70400, backRate: 70400, knowledge: LinkKnowledge.configured)),
      isNull,
    );
  });
}
