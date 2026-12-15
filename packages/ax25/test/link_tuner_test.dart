import 'dart:math' as math;

import 'package:ax25/ax25.dart';
import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

/// Ported reference vectors from packet-net/pdn-soundmodem
/// tests/Packet.SoundModem.Tests/OfdmFmTool/LinkTunerTests.cs at commit
/// fa5e5ac748a0b25c5f32ff94960c2635472d5623 (the test names and values match).
/// The C# file's all-formats loop needs OfdmFm's StandardFormats/PayloadCodec
/// and its real-burst theory needs the C# StationRig; the former is covered
/// here by the two format-room vectors from that table and the latter is not
/// ported (no station simulator in this pure Dart package).
Tuning at(
  double outKbit,
  double backKbit, {
  int burstRoomBytes = 4096,
  double replyUpper = 2.203,
  bool located = true,
}) =>
    LinkTuner.compute(LinkView(located, outKbit * 1000, backKbit * 1000, burstRoomBytes, replyUpper));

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
    expect(LinkTuner.compute(const LinkView(false, null, null, 0, null)), const Tuning(1, Duration(seconds: 30)));
    expect(
      LinkTuner.compute(const LinkView(false, 70400, 70400, 4096, 2.203)),
      const Tuning(1, Duration(seconds: 30)),
      reason: 'not located: the rates are not about this peer yet',
    );
    expect(
      LinkTuner.compute(const LinkView(true, 70400, null, 4096, 2.203)),
      const Tuning(1, Duration(seconds: 30)),
      reason: 'the way back is not known',
    );
    expect(
      LinkTuner.compute(const LinkView(true, null, 70400, 4096, 2.203)),
      const Tuning(1, Duration(seconds: 30)),
    );
    expect(
      LinkTuner.compute(const LinkView(true, 0, 70400, 4096, 2.203)),
      const Tuning(1, Duration(seconds: 30)),
    );
    expect(
      LinkTuner.compute(const LinkView(true, 70400, 70400, 4096, null)),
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
      final computed = LinkTuner.compute(LinkView(true, outRate, backRate, room, 2.203));
      expect(computed.k, math.min(LinkTuner.mostFrames, math.max(1, room ~/ (LinkTuner.frameBytes + 2))));
      expect(computed.k, expected, reason: 'room $room bytes a burst');
    }
  });

  test('The_timer_is_the_upper_wait_plus_a_full_reply_burst_and_our_decode_of_it', () {
    expect(LinkTuner.peerDecodeFactor, 1.5);
    expect(at(70.4, 70.4).t1v, timerAt70400);
    expect(at(70.4, 0.25).t1v, timerAt250);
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
    expect(LinkTuner.timer(5.0, 70400), burstTimerAt70400);
    expect(LinkTuner.timer(5.0, 250), burstTimerAt250);
    expect(LinkTuner.timer(-1, 70400), burstTimerAtZeroWait70400, reason: 'a nonsensical figure is held at no wait');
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

  test('LinkView_from_LinkStateEvent_maps_fields', () {
    final event = LinkStateEvent(
      address: LinkAddress.fromAscii('M0XYZ'),
      located: true,
      format: 0,
      rateBitsPerSecond: 70400,
      recommendedRateBitsPerSecond: 70400,
      datagramRoom: 300,
      knowledge: LinkKnowledge.report,
      age: Duration.zero,
      gone: false,
      burstRoom: 4096,
      replyWaitUpper: const Duration(microseconds: 2203000),
    );
    expect(LinkView.fromLinkState(event).burstRoomBytes, 4096);
    expect(LinkTuner.computeLinkState(event).k, 14);
  });
}
