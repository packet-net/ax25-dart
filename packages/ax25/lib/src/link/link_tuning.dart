import 'package:modem_host/modem_host.dart';

/// A K and/or T1 update to apply to a link.
///
/// A null field leaves that value as it is.
final class LinkTuning {
  const LinkTuning({this.k, this.t1});

  /// Frames in flight.
  final int? k;

  /// The acknowledgement timer.
  final Duration? t1;

  @override
  bool operator ==(Object other) => other is LinkTuning && other.k == k && other.t1 == t1;

  @override
  int get hashCode => Object.hash(k, t1);

  @override
  String toString() => 'LinkTuning(k: ${k ?? '-'}, t1: ${t1 ?? '-'})';
}

/// Opt-in link tuning from modem advice.
///
/// Without a policy every modem, adaptive or not, uses the configured K and
/// T1 and the tables' own SRT smoothing and retry backoff. A policy may set
/// K and T1 from the link-state facts the host interface supplies: link-state
/// reports (located, rates each way, burst room, reply waits) and transmitted
/// bursts (airtime, reply waits). Returning null applies nothing.
///
/// The host calls [newLink] once per link so each link has its own per-link
/// state.
abstract interface class LinkTuningPolicy {
  /// Tuning to apply before any link state is known, or null.
  LinkTuning? initial();

  /// Tuning for a link-state report, or null to leave K and T1 alone.
  LinkTuning? onLinkState(LinkStateEvent event);

  /// Tuning for a transmitted burst, or null to leave K and T1 alone.
  ///
  /// Called only when the modem's `exactTransmitted` capability is true, so
  /// the burst's airtime and reply waits are measured at the transmitter.
  /// [linkState] is the latest link-state report for the address, or null.
  LinkTuning? onTransmitted(TransmittedEvent event, LinkStateEvent? linkState);

  /// The link disconnected; discard any per-connection tuning state.
  void onDisconnected();

  /// A fresh policy with the same configuration, for another link.
  LinkTuningPolicy newLink();
}
