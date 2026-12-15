/// Events a modem raises to its host.
library;

import 'dart:typed_data';

import 'link_address.dart';

/// How a received burst was addressed.
enum Addressing {
  /// To this station.
  toThisStation,

  /// To everyone, a broadcast.
  toEveryone,

  /// To everyone, for one address the sender had not located.
  forAddressNotYetLocated,

  /// The modem cannot determine how the burst was addressed, as a plain KISS
  /// modem that sees only opaque frame bytes.
  unknown,
}

/// Why a datagram accepted by [Modem.send] never went on air.
enum DropReason {
  /// The host cancelled it.
  cancelled,

  /// It waited in the queue too long.
  expired,

  /// The link format fell after it was accepted, so it no longer fits one
  /// burst.
  noLongerFits,

  /// The address was forgotten before the datagram went.
  forgotten,

  /// The modem or its byte link closed before the datagram went.
  linkClosed,
}

/// Where the modem's idea of a link came from.
enum LinkKnowledge {
  /// First contact: nothing is known yet.
  firstContact,

  /// The modem's own estimate from listening.
  ownEstimate,

  /// A report from the other station.
  report,

  /// A fixed value from configuration, as a plain modem gives.
  configured,
}

/// What kind of burst the modem sent that the host did not ask for.
enum ModemSentKind {
  /// A lone report.
  report,

  /// An identification burst.
  identification,

  /// A burst that tells the channel where one of the host's addresses lives.
  announcement,

  /// A Clash: an identification burst that tells a station to move to
  /// another station number.
  clash,

  /// A sounding: a stepped tone for a neighbour to measure deviation.
  sounding,

  /// A calibration burst: a data burst carrying only calibration items.
  calibration,
}

/// What state the path to a located address is in.
enum LinkPathState {
  /// The address is located and the path is not being queried.
  up,

  /// A burst that asked for a report went unanswered and the modem is
  /// querying until it hears a report or gives up.
  beingQueried,

  /// A query gave up, or the address was forgotten.
  gone,
}

/// Base class of every event a [Modem.events] stream carries.
///
/// The single stream is ordered: every event is delivered in the order the
/// modem raised it, and datagram outcomes share one order. Consumers switch
/// exhaustively on the sealed subtypes.
sealed class ModemEvent {
  const ModemEvent();
}

/// A burst from another station has been heard and is being received.
///
/// Raised when the header is read, before any datagram from the burst arrives.
/// Every [ReceivingEvent] is closed by exactly one [BurstFinishedEvent] with
/// the same [from], even if the burst fails to decode or is dropped. A host
/// may hold a retry timer from this event to the closing one (design entry
/// 21). A modem whose capability
/// [ModemCapabilities.receivingBracket] is false does not raise this event.
final class ReceivingEvent extends ModemEvent {
  const ReceivingEvent({required this.from, required this.expectedEnd});

  /// The link address the sender is known by, or null when no address is
  /// known. May be key-only.
  final LinkAddress? from;

  /// The expected end of the burst's audio, on the modem clock. It may
  /// already be in the past for a short burst whose header was read late.
  final Duration expectedEnd;

  @override
  String toString() => 'ReceivingEvent(from: $from, expectedEnd: $expectedEnd)';
}

/// Everything a received burst carried has been handed up, or the burst could
/// not be decoded.
///
/// Raised once for each [ReceivingEvent], after that burst's datagrams, with
/// the same [from] value as the opening [ReceivingEvent].
final class BurstFinishedEvent extends ModemEvent {
  const BurstFinishedEvent({required this.from, required this.decoded});

  /// The address bracket opened by [ReceivingEvent.from].
  final LinkAddress? from;

  /// True when the burst's payload was decoded, false when it failed to
  /// decode or was dropped.
  final bool decoded;

  @override
  String toString() => 'BurstFinishedEvent(from: $from, decoded: $decoded)';
}

/// A datagram's burst has left the transmitter.
///
/// This is the point to start a host retry timer. With a modem whose
/// capability [ModemCapabilities.exactTransmitted] is false, [time] is when
/// the bytes were written to the transport, not when they left the air.
final class TransmittedEvent extends ModemEvent {
  const TransmittedEvent({
    required this.tag,
    required this.to,
    required this.burst,
    required this.format,
    required this.rateBitsPerSecond,
    required this.airtime,
    required this.time,
    this.replyWaitTypical,
    this.replyWaitUpper,
  });

  /// The host's tag on the datagram.
  final int tag;

  /// The link address the datagram was for, or [LinkAddress.everyone]. May be
  /// key-only when the host sent to a key-only address.
  final LinkAddress to;

  /// The burst number the datagram went in.
  final int burst;

  /// The format number the burst went at.
  final int format;

  /// That format's rate, bits per second.
  final double rateBitsPerSecond;

  /// How long the burst was on air.
  final Duration airtime;

  /// When the burst left the transmitter, on the modem clock.
  final Duration time;

  /// The typical reply wait for this burst, or null when the modem does not
  /// give one.
  final Duration? replyWaitTypical;

  /// The upper reply wait for this burst, or null when the modem does not
  /// give one.
  final Duration? replyWaitUpper;

  @override
  String toString() => 'TransmittedEvent(tag: $tag, to: $to, burst: $burst, format: $format, '
      'rate: $rateBitsPerSecond, airtime: $airtime, time: $time, '
      'replyWaitTypical: $replyWaitTypical, replyWaitUpper: $replyWaitUpper)';
}

/// A datagram that will not go out.
///
/// Every accepted datagram ends in exactly one [TransmittedEvent] or one
/// [DroppedEvent].
final class DroppedEvent extends ModemEvent {
  const DroppedEvent({required this.tag, required this.reason});

  /// The host's tag on the datagram.
  final int tag;

  /// Why it was dropped.
  final DropReason reason;

  @override
  String toString() => 'DroppedEvent(tag: $tag, reason: $reason)';
}

/// A datagram arrived for this station or for everyone.
final class ReceivedEvent extends ModemEvent {
  const ReceivedEvent({
    required this.datagram,
    required this.from,
    required this.protocol,
    required this.addressing,
    this.forAddress,
    this.qualityDb,
  });

  /// The datagram's bytes. Treat them as read-only.
  final Uint8List datagram;

  /// The link address it was sent from. May be key-only; null when the modem
  /// does not know one (a plain KISS modem carries none).
  final LinkAddress? from;

  /// The protocol byte the sender gave, carried unchanged.
  final int protocol;

  /// How the burst was addressed; [Addressing.unknown] for a modem such as
  /// the KISS shim that cannot tell.
  final Addressing addressing;

  /// The address a burst for an address not yet located was for, when that is
  /// known. May be key-only.
  final LinkAddress? forAddress;

  /// How well the burst was received, dB, or null when the modem does not
  /// measure it.
  final double? qualityDb;

  @override
  String toString() => 'ReceivedEvent(bytes: ${datagram.length}, from: $from, protocol: $protocol, '
      'addressing: $addressing, forAddress: $forAddress, qualityDb: $qualityDb)';
}

/// A datagram in a burst addressed to another station.
///
/// Separate from [ReceivedEvent] so a host that wants only its own traffic
/// never sees other stations' traffic. This event is proposed upstream
/// (design entry 20) and not yet in the C# API.
final class OverheardEvent extends ModemEvent {
  const OverheardEvent({
    required this.datagram,
    required this.from,
    required this.protocol,
    this.qualityDb,
  });

  /// The datagram's bytes. Treat them as read-only.
  final Uint8List datagram;

  /// The link address it was sent from. May be key-only, or null when
  /// unknown.
  final LinkAddress? from;

  /// The protocol byte the sender gave.
  final int protocol;

  /// How well the burst was received, dB, or null when not measured.
  final double? qualityDb;

  @override
  String toString() =>
      'OverheardEvent(bytes: ${datagram.length}, from: $from, protocol: $protocol, qualityDb: $qualityDb)';
}

/// A report came back about the path to a station.
final class PathReportEvent extends ModemEvent {
  const PathReportEvent({required this.address, this.recommendedFormat, required this.failed});

  /// The link address the report is about. May be key-only.
  final LinkAddress address;

  /// The format the reporting station recommends, or null if none.
  final int? recommendedFormat;

  /// True when the station heard a burst from this one and could not decode
  /// it.
  final bool failed;

  @override
  String toString() => 'PathReportEvent(address: $address, recommendedFormat: $recommendedFormat, failed: $failed)';
}

/// A station heard a burst from this one and could not decode it.
///
/// A hint: the modem resends nothing.
final class BurstNotDecodedEvent extends ModemEvent {
  BurstNotDecodedEvent({required this.address, required List<int> tags}) : tags = List<int>.unmodifiable(tags);

  /// The link address the burst was sent to. May be key-only.
  final LinkAddress address;

  /// The tags of the datagrams in that burst.
  final List<int> tags;

  @override
  String toString() => 'BurstNotDecodedEvent(address: $address, tags: $tags)';
}

/// What the modem knows of a link to an address the host has sent to changed.
final class LinkStateEvent extends ModemEvent {
  const LinkStateEvent({
    required this.address,
    required this.located,
    this.format,
    this.rateBitsPerSecond,
    this.recommendedRateBitsPerSecond,
    required this.datagramRoom,
    required this.knowledge,
    required this.age,
    required this.gone,
    this.burstRoom,
    this.pathState,
    this.replyWaitTypical,
    this.replyWaitUpper,
  });

  /// The address.
  final LinkAddress address;

  /// True when the modem knows where the address lives.
  final bool located;

  /// The format now used for it, or null when none is known.
  final int? format;

  /// The rate this modem sends to it at, bits per second, or null.
  final double? rateBitsPerSecond;

  /// The rate this modem has said the opposite direction supports, bits per
  /// second, or null.
  final double? recommendedRateBitsPerSecond;

  /// The largest datagram, in bytes, one burst to it carries now.
  final int datagramRoom;

  /// Where the format knowledge came from.
  final LinkKnowledge knowledge;

  /// How old that knowledge is.
  final Duration age;

  /// True when the address was located and the station forgot it; it is then
  /// not located.
  final bool gone;

  /// The bytes one burst to the address carries within the airtime ceiling at
  /// the format now used, or null when the modem does not give it.
  final int? burstRoom;

  /// The path's state, or null when the modem does not give one.
  final LinkPathState? pathState;

  /// The typical reply wait for a full burst at the current format, or null
  /// when the modem does not give one.
  final Duration? replyWaitTypical;

  /// The upper reply wait for a full burst at the current format, or null
  /// when the modem does not give one.
  final Duration? replyWaitUpper;

  @override
  String toString() => 'LinkStateEvent(address: $address, located: $located, format: $format, '
      'rate: $rateBitsPerSecond, recommendedRate: $recommendedRateBitsPerSecond, '
      'datagramRoom: $datagramRoom, knowledge: $knowledge, age: $age, gone: $gone, '
      'burstRoom: $burstRoom, pathState: $pathState, '
      'replyWaitTypical: $replyWaitTypical, replyWaitUpper: $replyWaitUpper)';
}

/// The channel became busy or clear.
final class ChannelBusyEvent extends ModemEvent {
  const ChannelBusyEvent({required this.busy});

  /// True when busy, false when clear.
  final bool busy;

  @override
  String toString() => 'ChannelBusyEvent(busy: $busy)';
}

/// One split of the time the channel was busy.
final class OccupancyShare {
  const OccupancyShare({
    required this.busy,
    required this.own,
    required this.othersRead,
    required this.unreadable,
  });

  /// The share of the window the channel was busy, 0 to 1.
  final double busy;

  /// The share held by this modem's own transmissions.
  final double own;

  /// The share held by other stations' bursts it could read.
  final double othersRead;

  /// The rest: a signal that could not be read.
  final double unreadable;

  @override
  String toString() => 'OccupancyShare(busy: $busy, own: $own, othersRead: $othersRead, unreadable: $unreadable)';
}

/// Channel occupancy over the last minute and the last ten minutes.
final class OccupancyEvent extends ModemEvent {
  const OccupancyEvent({required this.time, required this.lastMinute, required this.lastTenMinutes});

  /// The modem clock when the figures were taken.
  final Duration time;

  /// The share of the last minute, split three ways.
  final OccupancyShare lastMinute;

  /// The share of the last ten minutes, split three ways.
  final OccupancyShare lastTenMinutes;

  @override
  String toString() => 'OccupancyEvent(time: $time, lastMinute: $lastMinute, lastTenMinutes: $lastTenMinutes)';
}

/// Push-back for a slow link.
final class CongestionEvent extends ModemEvent {
  const CongestionEvent({required this.address, required this.writable});

  /// The address the queue is for. May be key-only.
  final LinkAddress address;

  /// False when the queue is full and a send is refused, true when it has
  /// drained enough to take datagrams again.
  final bool writable;

  @override
  String toString() => 'CongestionEvent(address: $address, writable: $writable)';
}

/// The modem put a burst on air that the host did not ask for.
final class ModemSentEvent extends ModemEvent {
  const ModemSentEvent({required this.kind, this.address, required this.format});

  /// What kind of burst it was.
  final ModemSentKind kind;

  /// The address it was for, or null when it has none (identification). May
  /// be key-only.
  final LinkAddress? address;

  /// The format it went at.
  final int format;

  @override
  String toString() => 'ModemSentEvent(kind: $kind, address: $address, format: $format)';
}

/// An identification burst from another station was decoded.
final class IdentifiedEvent extends ModemEvent {
  const IdentifiedEvent({required this.callsign, required this.capability});

  /// The callsign the station sent.
  final String callsign;

  /// The modem's capability word from the burst.
  final int capability;

  @override
  String toString() => 'IdentifiedEvent(callsign: $callsign, capability: $capability)';
}
