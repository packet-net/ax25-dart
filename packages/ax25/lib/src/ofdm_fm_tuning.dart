/// Dart port of packet.net/pdn-soundmodem's AX.25 host-interface link tuner,
/// as an opt-in OFDM-FM link tuning policy.
///
/// Source: packet-net/pdn-soundmodem
/// `src/Packet.SoundModem/Modems/OfdmFmStation/LinkTuner.cs` at commit
/// fa5e5ac748a0b25c5f32ff94960c2635472d5623 (main, 2026-12-15).
/// `ReplyWait.PeerDecodeFactor` is from M0LTE/M0LTE.OfdmFm
/// `src/M0LTE.OfdmFm/ReplyWait.cs` at commit
/// ad06f37ba60d3aab3447dbb27c3dff8dcdcab0e4.
library;

import 'dart:math' as math;

import 'package:modem_host/modem_host.dart';

import 'link/link_tuning.dart';

/// What the modem says about the link to a peer, in the terms the tuner needs.
final class LinkView {
  const LinkView(
    this.located,
    this.outBitsPerSecond,
    this.backBitsPerSecond,
    this.burstRoomBytes,
    this.replyWaitUpperSeconds,
  );

  final bool located;
  final double? outBitsPerSecond;
  final double? backBitsPerSecond;
  final int burstRoomBytes;
  final double? replyWaitUpperSeconds;

  /// The view a [LinkStateEvent] gives.
  factory LinkView.fromLinkState(LinkStateEvent link) => LinkView(
        link.located,
        link.rateBitsPerSecond,
        link.recommendedRateBitsPerSecond,
        link.burstRoom ?? 0,
        link.replyWaitUpper?.inMicroseconds == null ? null : link.replyWaitUpper!.inMicroseconds / 1000000.0,
      );

  static const LinkView firstContact = LinkView(false, null, null, 0, null);
}

/// The window and the acknowledgement timer to give a link.
final class Tuning {
  const Tuning(this.k, this.t1v);

  /// Frames in flight, at least 1 and at most [LinkTuner.mostFrames].
  final int k;

  /// The acknowledgement timer.
  final Duration t1v;

  @override
  bool operator ==(Object other) => other is Tuning && other.k == k && other.t1v == t1v;

  @override
  int get hashCode => Object.hash(k, t1v);

  @override
  String toString() => 'Tuning(k: $k, t1v: $t1v)';
}

/// Sets the AX.25 window (K) and acknowledgement timer (T1V) from modem advice.
final class LinkTuner {
  static const int mostFrames = 32;
  static const int paclen = 256;

  /// A frame in a burst: the paclen and the longest AX.25 header (two
  /// addresses, a two-byte extended control field and a PID). The datagram's
  /// two-byte length is separate.
  static const int frameBytes = paclen + 17;

  /// The most audio one burst carries: the station's 2.5 s ceiling.
  static const Duration burstCeiling = Duration(milliseconds: 2500);

  /// The lead-in and opening of a burst, from the library's figures.
  static const Duration burstOverhead = Duration(milliseconds: 500);

  /// The timer before the link is located and both rates are known.
  static const Duration firstContactT1 = Duration(seconds: 30);

  /// How many seconds a Raspberry Pi 4 takes to decode a second of burst
  /// audio, the worst standard format. From ReplyWait.PeerDecodeFactor.
  static const double peerDecodeFactor = 1.5;

  /// The tuning for a [LinkStateEvent].
  static Tuning computeLinkState(LinkStateEvent link) => compute(LinkView.fromLinkState(link));

  /// The tuning for what the modem says about a link.
  static Tuning compute(LinkView link) {
    final outRate = link.outBitsPerSecond;
    final backRate = link.backBitsPerSecond;
    final replyWait = link.replyWaitUpperSeconds;
    if (!link.located ||
        outRate == null ||
        backRate == null ||
        outRate <= 0 ||
        backRate <= 0 ||
        replyWait == null ||
        replyWait <= 0) {
      return const Tuning(1, firstContactT1);
    }
    final k = (link.burstRoomBytes ~/ (frameBytes + 2)).clamp(1, mostFrames);
    return Tuning(k, timer(replyWait, backRate));
  }

  /// The timer for a burst that has just gone: its upper reply wait, a full
  /// reply burst at the rate back and our decode of it.
  static Duration timer(double replyWaitUpperSeconds, double backBitsPerSecond) {
    if (!backBitsPerSecond.isFinite || backBitsPerSecond <= 0) {
      throw ArgumentError.value(backBitsPerSecond, 'backBitsPerSecond', 'the rate back is not known');
    }
    final fullBurst = math.max(
      burstCeiling.inMicroseconds / 1000000.0,
      ((frameBytes + 2) * 8 / backBitsPerSecond) + (burstOverhead.inMicroseconds / 1000000.0),
    );
    final ourDecode = peerDecodeFactor * fullBurst;
    final total = math.max(0.0, replyWaitUpperSeconds) + fullBurst + ourDecode;
    return Duration(microseconds: (total * 1000000.0).round());
  }
}

/// OFDM-FM link tuning: first-contact K=1 and T1=30 s until the link is
/// located with both rates and a reply wait, then K from the burst room and
/// T1 from the reply wait plus a full reply burst and our decode of it.
///
/// Per-burst timers come from [TransmittedEvent] and are not shortened by a
/// later link state until the connection ends.
final class OfdmFmLinkTuning implements LinkTuningPolicy {
  OfdmFmLinkTuning();

  Duration? _perBurstT1;

  @override
  LinkTuning? initial() => _fromTuning(LinkTuner.compute(LinkView.firstContact));

  @override
  LinkTuning? onLinkState(LinkStateEvent event) {
    if (event.knowledge == LinkKnowledge.configured) return null;
    return _fromTuning(LinkTuner.computeLinkState(event));
  }

  @override
  LinkTuning? onTransmitted(TransmittedEvent event, LinkStateEvent? linkState) {
    final latest = linkState;
    if (latest == null ||
        latest.knowledge == LinkKnowledge.configured ||
        !latest.located ||
        latest.rateBitsPerSecond == null ||
        latest.rateBitsPerSecond! <= 0 ||
        latest.recommendedRateBitsPerSecond == null ||
        latest.recommendedRateBitsPerSecond! <= 0 ||
        latest.replyWaitUpper == null ||
        latest.replyWaitUpper! <= Duration.zero) {
      return null;
    }
    final replyWait = event.replyWaitUpper ?? latest.replyWaitUpper!;
    if (replyWait <= Duration.zero) return null;
    final t1 = LinkTuner.timer(
      replyWait.inMicroseconds / 1000000.0,
      latest.recommendedRateBitsPerSecond!,
    );
    _perBurstT1 = t1;
    return LinkTuning(t1: t1);
  }

  @override
  void onDisconnected() {
    _perBurstT1 = null;
  }

  @override
  LinkTuningPolicy newLink() => OfdmFmLinkTuning();

  LinkTuning _fromTuning(Tuning tuning) {
    var timer = tuning.t1v;
    final perBurst = _perBurstT1;
    if (perBurst != null && perBurst > timer) timer = perBurst;
    return LinkTuning(k: tuning.k, t1: timer);
  }
}
