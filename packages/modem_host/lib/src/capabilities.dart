/// What a modem offers through the host interface.
library;

/// A statement of what a modem can do, so a host can tell an adaptive modem
/// from a plain one.
///
/// This statement is provisional. Upstream (packet-net/pdn-soundmodem
/// host-interface.md) has not settled one; these fields are the minimum the
/// KISS shim and an adaptive modem need. Fields may be added or renamed when
/// upstream defines it.
///
/// Every field is optional to the constructor and defaults to false, so
/// adding a field later is not a breaking change for a modem that constructs
/// a statement without it. A host should branch on the individual fields it
/// needs rather than on [adaptive]. The adaptive modem supports everything
/// here. The KISS shim in this package (`KissModem`) reports what its TNC and
/// configuration provide: no cancel, no channel busy, no path reports, no
/// receiving bracket, and exact transmitted only when ACKMODE is in use.
final class ModemCapabilities {
  const ModemCapabilities({
    this.adaptive = false,
    this.exactTransmitted = false,
    this.cancel = false,
    this.channelBusy = false,
    this.pathReport = false,
    this.burstNotDecoded = false,
    this.occupancy = false,
    this.overheard = false,
    this.modemSent = false,
    this.expeditedFirstSlot = false,
    this.identified = false,
    this.receivingBracket = false,
  });

  /// True when link rate, format and datagram room change per address and a
  /// [LinkStateEvent] describes a real path. False for a fixed-rate modem such
  /// as a KISS TNC, where every address gets the same fixed answer.
  final bool adaptive;

  /// True when [TransmittedEvent] is raised when the burst has left the
  /// transmitter (an ACKMODE echo, for example). False when it is raised once
  /// the write is accepted by the link, which is only approximate.
  final bool exactTransmitted;

  /// True when [Modem.cancelTag] and [Modem.cancelAddress] remove queued
  /// datagrams and raise [DroppedEvent] with [DropReason.cancelled].
  final bool cancel;

  /// True when [ChannelBusyEvent] is raised.
  final bool channelBusy;

  /// True when report-wanted requests are carried and [PathReportEvent] is
  /// raised.
  final bool pathReport;

  /// True when [BurstNotDecodedEvent] is raised.
  final bool burstNotDecoded;

  /// True when [OccupancyEvent] is raised.
  final bool occupancy;

  /// True when [OverheardEvent] is raised for bursts addressed to other
  /// stations.
  final bool overheard;

  /// True when [ModemSentEvent] is raised for bursts the host did not ask for.
  final bool modemSent;

  /// True when an expedited datagram can use the priority slot on air. False
  /// when expedited only moves ahead in the host-side queue.
  final bool expeditedFirstSlot;

  /// True when [IdentifiedEvent] is raised for another station's
  /// identification.
  final bool identified;

  /// True when [ReceivingEvent] and [BurstFinishedEvent] bracket each received
  /// burst, so a host can hold a retry timer from header to finish.
  final bool receivingBracket;

  /// Everything an adaptive modem provides.
  static const ModemCapabilities adaptiveModem = ModemCapabilities(
    adaptive: true,
    exactTransmitted: true,
    cancel: true,
    channelBusy: true,
    pathReport: true,
    burstNotDecoded: true,
    occupancy: true,
    overheard: true,
    modemSent: true,
    expeditedFirstSlot: true,
    identified: true,
    receivingBracket: true,
  );

  /// A plain fixed-rate modem without ACKMODE: no cancel, no channel busy, no
  /// path reports, approximate transmitted times, no modem-originated events,
  /// no receiving bracket.
  static const ModemCapabilities plainModem = ModemCapabilities();

  @override
  String toString() => 'ModemCapabilities(adaptive: $adaptive, exactTransmitted: $exactTransmitted, cancel: $cancel, '
      'channelBusy: $channelBusy, pathReport: $pathReport, burstNotDecoded: $burstNotDecoded, '
      'occupancy: $occupancy, overheard: $overheard, modemSent: $modemSent, '
      'expeditedFirstSlot: $expeditedFirstSlot, identified: $identified, '
      'receivingBracket: $receivingBracket)';
}
