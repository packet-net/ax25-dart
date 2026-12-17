/// What a modem offers through the host interface.
library;

/// What a modem can do, so a host can tell an adaptive modem from a plain
/// one.
///
/// This is the Dart form of `Packet.ModemHost.ModemCapabilities` 0.1.1. Its
/// meanings, and what a host may rely on when a field is false, are in
/// packet-net/modem-host `docs/contract.md`. Every field is false unless the
/// modem sets it, so a modem built before a field is added still compiles. A
/// host branches on the individual fields it needs, never on [adaptive]
/// alone.
final class ModemCapabilities {
  const ModemCapabilities({
    this.adaptive = false,
    this.exactTransmitted = false,
    this.cancel = false,
    this.channelBusy = false,
    this.receivingBracket = false,
    this.replyWait = false,
    this.pathReport = false,
    this.burstNotDecoded = false,
    this.congestion = false,
    this.occupancy = false,
    this.expeditedFirstSlot = false,
    this.senderAddress = false,
    this.quality = false,
  });

  /// True when rate, format and room change per address, and [LinkStateEvent]
  /// describes a real path. False: rate, format and room do not change per
  /// address, and [LinkStateEvent] is not a measured path. A fixed answer from
  /// configuration is marked [LinkKnowledge.configured]: [LinkStateEvent] is
  /// raised once for an address the first time the host sends to it, and
  /// [PacketModem.snapshot] gives the same answer for every address sent to.
  final bool adaptive;

  /// True when [TransmittedEvent] is raised when the burst has left the
  /// transmitter. False: it is raised on write and is approximate; it may
  /// come before the burst leaves, and its time and airtime are estimates.
  final bool exactTransmitted;

  /// True when [PacketModem.cancelTag] and [PacketModem.cancelAddress] remove
  /// queued datagrams that have not gone into a burst, raise [DroppedEvent]
  /// with [DropReason.cancelled] for each, and return the count. False: both
  /// calls return 0, remove nothing and raise nothing.
  final bool cancel;

  /// True when [ChannelBusyEvent] is raised when the channel becomes busy or
  /// clear. False: [ChannelBusyEvent] is never raised; a host must not rely
  /// on it.
  final bool channelBusy;

  /// True when [ReceivingEvent] and [BurstFinishedEvent] bracket each received
  /// burst: one [ReceivingEvent], the burst's [ReceivedEvent] datagrams, one
  /// [BurstFinishedEvent] with the same [BurstFinishedEvent.from]. False:
  /// neither is raised; [ReceivedEvent] datagrams still arrive.
  final bool receivingBracket;

  /// True when the reply wait figures on [TransmittedEvent] and
  /// [LinkStateEvent] are filled. False: the figures on [TransmittedEvent]
  /// are zero and not to be used; those on [LinkStateEvent] are null. The
  /// [TransmittedEvent] figures are non-nullable at 0.1.0.
  final bool replyWait;

  /// True when `reportWanted` is carried and [PathReportEvent] is raised.
  /// False: `reportWanted` is ignored and [PathReportEvent] is never raised.
  final bool pathReport;

  /// True when [BurstNotDecodedEvent] is raised. False: never raised.
  final bool burstNotDecoded;

  /// True when [CongestionEvent] is raised when a queue fills and when it
  /// drains. False: never raised; a host must not wait for it.
  final bool congestion;

  /// True when [ChannelOccupancyEvent] is raised. False: never raised.
  final bool occupancy;

  /// True when an expedited datagram can use the priority slot on air. False:
  /// it is not given the priority slot; the modem may move it ahead of
  /// ordinary ones in its own queue, and a host may send everything as
  /// ordinary.
  final bool expeditedFirstSlot;

  /// True when [ReceivedEvent] says who sent the datagram ([ReceivedEvent.from])
  /// and whom it was for ([ReceivedEvent.forAddress], when not for this
  /// station), with [ReceivedEvent.addressing]. False: [ReceivedEvent.from]
  /// and [ReceivedEvent.forAddress] are null, and [ReceivedEvent.addressing]
  /// is [Addressing.unknown].
  final bool senderAddress;

  /// True when [ReceivedEvent] carries a quality figure in
  /// [ReceivedEvent.qualityDb]. False: it is null.
  final bool quality;

  /// Everything an adaptive modem provides.
  static const ModemCapabilities adaptiveModem = ModemCapabilities(
    adaptive: true,
    exactTransmitted: true,
    cancel: true,
    channelBusy: true,
    receivingBracket: true,
    replyWait: true,
    pathReport: true,
    burstNotDecoded: true,
    congestion: true,
    occupancy: true,
    expeditedFirstSlot: true,
    senderAddress: true,
    quality: true,
  );

  /// A plain fixed-rate modem without ACKMODE: no cancel, no channel busy, no
  /// receiving bracket, no reply waits, approximate transmitted times, no
  /// modem-originated events.
  static const ModemCapabilities plainModem = ModemCapabilities();

  /// Returns a copy with the named fields replaced.
  ModemCapabilities copyWith({
    bool? adaptive,
    bool? exactTransmitted,
    bool? cancel,
    bool? channelBusy,
    bool? receivingBracket,
    bool? replyWait,
    bool? pathReport,
    bool? burstNotDecoded,
    bool? congestion,
    bool? occupancy,
    bool? expeditedFirstSlot,
    bool? senderAddress,
    bool? quality,
  }) =>
      ModemCapabilities(
        adaptive: adaptive ?? this.adaptive,
        exactTransmitted: exactTransmitted ?? this.exactTransmitted,
        cancel: cancel ?? this.cancel,
        channelBusy: channelBusy ?? this.channelBusy,
        receivingBracket: receivingBracket ?? this.receivingBracket,
        replyWait: replyWait ?? this.replyWait,
        pathReport: pathReport ?? this.pathReport,
        burstNotDecoded: burstNotDecoded ?? this.burstNotDecoded,
        congestion: congestion ?? this.congestion,
        occupancy: occupancy ?? this.occupancy,
        expeditedFirstSlot: expeditedFirstSlot ?? this.expeditedFirstSlot,
        senderAddress: senderAddress ?? this.senderAddress,
        quality: quality ?? this.quality,
      );

  @override
  bool operator ==(Object other) =>
      other is ModemCapabilities &&
      adaptive == other.adaptive &&
      exactTransmitted == other.exactTransmitted &&
      cancel == other.cancel &&
      channelBusy == other.channelBusy &&
      receivingBracket == other.receivingBracket &&
      replyWait == other.replyWait &&
      pathReport == other.pathReport &&
      burstNotDecoded == other.burstNotDecoded &&
      congestion == other.congestion &&
      occupancy == other.occupancy &&
      expeditedFirstSlot == other.expeditedFirstSlot &&
      senderAddress == other.senderAddress &&
      quality == other.quality;

  @override
  int get hashCode => Object.hash(
        adaptive,
        exactTransmitted,
        cancel,
        channelBusy,
        receivingBracket,
        replyWait,
        pathReport,
        burstNotDecoded,
        congestion,
        occupancy,
        expeditedFirstSlot,
        senderAddress,
        quality,
      );

  @override
  String toString() => 'ModemCapabilities(adaptive: $adaptive, exactTransmitted: $exactTransmitted, cancel: $cancel, '
      'channelBusy: $channelBusy, receivingBracket: $receivingBracket, replyWait: $replyWait, '
      'pathReport: $pathReport, burstNotDecoded: $burstNotDecoded, congestion: $congestion, '
      'occupancy: $occupancy, expeditedFirstSlot: $expeditedFirstSlot, senderAddress: $senderAddress, '
      'quality: $quality)';
}
