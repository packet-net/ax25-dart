/// Events a modem raises to its host.
library;

import 'dart:typed_data';

import 'link_address.dart';

/// How a burst that carried a datagram was addressed.
enum Addressing {
  /// To this modem: the sender located one of the host's addresses here.
  toThisStation,

  /// To everyone, for no address in particular: a broadcast.
  toEveryone,

  /// To everyone, for one address the sender had not located. The modem does
  /// not filter on it: the datagram may be for one of the host's addresses or
  /// for another modem's.
  forAddressNotYetLocated,

  /// The modem cannot tell how the burst was addressed, as a plain KISS modem
  /// that sees only opaque frame bytes.
  unknown,
}

/// Why a datagram accepted by [PacketModem.send] never went out.
enum DropReason {
  /// The host cancelled it.
  cancelled,

  /// It waited too long, for example a KISS TNC that never acknowledged it.
  expired,

  /// The link's format fell after the datagram was accepted, so it is now
  /// larger than one burst at that format carries. The host sees the new room
  /// in [LinkStateEvent].
  noLongerFits,

  /// The link to the modem closed, for example a KISS TNC's connection,
  /// before the datagram went.
  linkClosed,
}

/// Where the modem's idea of a link's rate came from.
enum LinkKnowledge {
  /// First contact: nothing is known yet.
  firstContact,

  /// The modem's own estimate from listening.
  ownEstimate,

  /// A report from another modem.
  report,

  /// A fixed value from configuration, as a plain modem gives.
  configured,
}

/// What state the path to a located address is in.
enum LinkPathState {
  /// The modem knows where the address lives and is not asking whether the
  /// path is still there.
  up,

  /// A burst that asked for a report went unanswered and the modem is asking
  /// with a query until it hears a report or gives up.
  beingQueried,

  /// A query gave up and nothing has been heard since, or the address was
  /// located and the modem has forgotten it. It is not located in the
  /// forgetful case; after a give-up the address stays located and its
  /// traffic goes again, but the path is not called up until the modem is
  /// heard.
  gone,
}

/// Base class of every event a [PacketModem.events] stream carries.
///
/// The single stream is ordered: every event is delivered in the order the
/// modem raised it, and datagram outcomes share one order. Consumers switch
/// exhaustively on the sealed subtypes.
sealed class ModemEvent {
  const ModemEvent();
}

/// The header of a burst from another modem has been read: the modem is
/// receiving from that neighbour until the stated end of the burst's
/// transmission.
///
/// Raised when the header is read, before any of the burst's datagrams are
/// handed up. Every one is closed by exactly one [BurstFinishedEvent],
/// whatever becomes of the burst. A modem whose capability
/// [ModemCapabilities.receivingBracket] is false does not raise this event.
final class ReceivingEvent extends ModemEvent {
  const ReceivingEvent({required this.from, required this.expectedEnd});

  /// The link address the sender is known by: an address the host has sent to
  /// that lives at it, else one learned from its traffic, else null when no
  /// address is known. May be key-only. When the sender has several, the
  /// lowest key names it. The same value is carried by the
  /// [BurstFinishedEvent] that closes the bracket, whatever is learned while
  /// the burst is decoded.
  final LinkAddress? from;

  /// The end of the burst's transmission, on the modem clock. The header
  /// states it, but a short burst's header is read after the burst has ended,
  /// so this can be in the past when the event is raised.
  final Duration expectedEnd;

  @override
  bool operator ==(Object other) => other is ReceivingEvent && from == other.from && expectedEnd == other.expectedEnd;

  @override
  int get hashCode => Object.hash(from, expectedEnd);

  @override
  String toString() => 'ReceivingEvent(from: $from, expectedEnd: $expectedEnd)';
}

/// Everything a burst carried has been handed up, or it can carry nothing: it
/// failed to decode, it was dropped from the decode queue, or it was lost
/// before it could be received.
///
/// Raised once for each [ReceivingEvent], after that burst's last datagram
/// (if any), with the same [from] value as the opening [ReceivingEvent]. A
/// host holding a retry timer for the neighbour may let it run from here.
final class BurstFinishedEvent extends ModemEvent {
  const BurstFinishedEvent({required this.from, required this.decoded});

  /// The address the bracket was opened with, the same value as the
  /// [ReceivingEvent.from] that it closes.
  final LinkAddress? from;

  /// True when the burst's payload was decoded (a burst with no coded payload
  /// counts as decoded when its header was read); false when it failed to
  /// decode, was dropped from the decode queue, or was lost.
  final bool decoded;

  @override
  bool operator ==(Object other) => other is BurstFinishedEvent && from == other.from && decoded == other.decoded;

  @override
  int get hashCode => Object.hash(from, decoded);

  @override
  String toString() => 'BurstFinishedEvent(from: $from, decoded: $decoded)';
}

/// A datagram's burst has left the transmitter.
///
/// The start point for the host's retry timer. With a modem whose capability
/// [ModemCapabilities.exactTransmitted] is false, [time] is when the bytes
/// were written to the transport and the time and airtime are estimates.
final class TransmittedEvent extends ModemEvent {
  const TransmittedEvent({
    required this.tag,
    required this.address,
    required this.burst,
    required this.format,
    required this.rateBitsPerSecond,
    required this.airtime,
    required this.time,
    required this.replyWaitTypical,
    required this.replyWaitUpper,
  });

  /// The host's tag on the datagram.
  final int tag;

  /// The link address it was for, or [LinkAddress.everyone] for a datagram
  /// sent to everyone. May be key-only when the host sent to a key-only
  /// address.
  final LinkAddress address;

  /// The burst number the datagram went in.
  final int burst;

  /// The format it went at, an opaque number the modem chooses, or null if it
  /// has none.
  final int? format;

  /// That format's rate, bits per second.
  final double rateBitsPerSecond;

  /// How long the burst was on air.
  final Duration airtime;

  /// When the burst left the transmitter, on the modem clock.
  final Duration time;

  /// The typical reply wait for this burst: from [time] to the start of a
  /// prompt reply, including the neighbour's decode of this burst.
  ///
  /// Zero when [ModemCapabilities.replyWait] is false; the figure is then not
  /// to be used. Non-nullable at 0.1.0.
  final Duration replyWaitTypical;

  /// The upper reply wait for this burst: the typical wait with the longer
  /// notice time used when no carrier indication is supplied and the ordinary
  /// access wait a reply that misses the first slot pays, or the high of the
  /// recent measured excess plus this burst's decode estimate once one has
  /// been measured. Never below [replyWaitTypical].
  ///
  /// Zero when [ModemCapabilities.replyWait] is false; the figure is then not
  /// to be used. Non-nullable at 0.1.0.
  final Duration replyWaitUpper;

  @override
  bool operator ==(Object other) =>
      other is TransmittedEvent &&
      tag == other.tag &&
      address == other.address &&
      burst == other.burst &&
      format == other.format &&
      rateBitsPerSecond == other.rateBitsPerSecond &&
      airtime == other.airtime &&
      time == other.time &&
      replyWaitTypical == other.replyWaitTypical &&
      replyWaitUpper == other.replyWaitUpper;

  @override
  int get hashCode =>
      Object.hash(tag, address, burst, format, rateBitsPerSecond, airtime, time, replyWaitTypical, replyWaitUpper);

  @override
  String toString() => 'TransmittedEvent(tag: $tag, address: $address, burst: $burst, format: $format, '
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

  /// Why it will not go out.
  final DropReason reason;

  @override
  bool operator ==(Object other) => other is DroppedEvent && tag == other.tag && reason == other.reason;

  @override
  int get hashCode => Object.hash(tag, reason);

  @override
  String toString() => 'DroppedEvent(tag: $tag, reason: $reason)';
}

/// A datagram arrived.
///
/// The datagram's memory is valid only during the handler call: copy it to
/// keep it. With [ModemCapabilities.senderAddress] false, [from] and
/// [forAddress] are null and [addressing] is [Addressing.unknown]; with
/// [ModemCapabilities.quality] false, [qualityDb] is null.
final class ReceivedEvent extends ModemEvent {
  const ReceivedEvent({
    required this.datagram,
    required this.from,
    required this.protocol,
    required this.addressing,
    this.forAddress,
    this.qualityDb,
  });

  /// The datagram's bytes. Valid only during the handler call; copy them to
  /// keep them.
  final Uint8List datagram;

  /// The link address it was sent from, key-only when only its key is known,
  /// or null when the modem does not know one (a plain KISS modem carries
  /// none).
  final LinkAddress? from;

  /// Its protocol byte (see [LinkProtocol]). The modem does nothing with it
  /// but carry it: a host ignores datagrams of a protocol it does not speak.
  final int protocol;

  /// How its burst was addressed; [Addressing.unknown] for a modem such as
  /// the KISS shim that cannot tell.
  final Addressing addressing;

  /// The address a burst for an address not yet located is for, key-only when
  /// only its key is known, else null.
  final LinkAddress? forAddress;

  /// How well the burst was received, dB, or null when the modem does not
  /// measure it.
  final double? qualityDb;

  @override
  bool operator ==(Object other) =>
      other is ReceivedEvent &&
      _bytesEqual(datagram, other.datagram) &&
      from == other.from &&
      protocol == other.protocol &&
      addressing == other.addressing &&
      forAddress == other.forAddress &&
      qualityDb == other.qualityDb;

  @override
  int get hashCode => Object.hash(Object.hashAll(datagram), from, protocol, addressing, forAddress, qualityDb);

  @override
  String toString() => 'ReceivedEvent(bytes: ${datagram.length}, from: $from, protocol: $protocol, '
      'addressing: $addressing, forAddress: $forAddress, qualityDb: $qualityDb)';
}

/// A report came back about the path to a modem.
final class PathReportEvent extends ModemEvent {
  const PathReportEvent({required this.address, this.recommendedFormat, required this.failed});

  /// The link address the host sent to that lives at the modem that sent it.
  /// May be key-only.
  final LinkAddress address;

  /// The format it recommends, or null if none.
  final int? recommendedFormat;

  /// True when it heard a burst from this modem and could not decode it.
  final bool failed;

  @override
  bool operator ==(Object other) =>
      other is PathReportEvent &&
      address == other.address &&
      recommendedFormat == other.recommendedFormat &&
      failed == other.failed;

  @override
  int get hashCode => Object.hash(address, recommendedFormat, failed);

  @override
  String toString() => 'PathReportEvent(address: $address, recommendedFormat: $recommendedFormat, failed: $failed)';
}

/// Another modem heard a burst from this one and could not decode it.
///
/// A hint: the modem resends nothing.
final class BurstNotDecodedEvent extends ModemEvent {
  BurstNotDecodedEvent({required this.address, required List<int> tags}) : tags = List<int>.unmodifiable(tags);

  /// The link address the burst was sent to. May be key-only.
  final LinkAddress address;

  /// The tags of the datagrams in that burst.
  final List<int> tags;

  @override
  bool operator ==(Object other) =>
      other is BurstNotDecodedEvent && address == other.address && _bytesEqual(tags, other.tags);

  @override
  int get hashCode => Object.hash(address, Object.hashAll(tags));

  @override
  String toString() => 'BurstNotDecodedEvent(address: $address, tags: $tags)';
}

/// What the modem knows of the link to a link address the host has sent to
/// changed.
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
    required this.burstRoom,
    this.pathState,
    this.replyWaitTypical,
    this.replyWaitUpper,
  });

  /// The address.
  final LinkAddress address;

  /// True when the modem knows where the address lives; the other fields then
  /// describe the link to that modem. False when it does not: datagrams for
  /// it go to everyone, marked for that address, [format] and
  /// [rateBitsPerSecond] are null, [knowledge] is
  /// [LinkKnowledge.firstContact], and [datagramRoom] is the room in a burst
  /// to everyone for one address.
  final bool located;

  /// The format now used to it, or null if none yet.
  final int? format;

  /// That format's rate, bits per second, or null: the rate the modem sends
  /// to the address at.
  final double? rateBitsPerSecond;

  /// The rate, bits per second, of the format the modem has recommended to
  /// the modem the address lives at (what it has told them the path from them
  /// supports), or null when it has recommended nothing yet, and for an
  /// address not located: the rate in the other direction. A plain modem
  /// always gives null.
  final double? recommendedRateBitsPerSecond;

  /// The largest datagram, in bytes, one burst to it now carries.
  final int datagramRoom;

  /// Where the format came from.
  final LinkKnowledge knowledge;

  /// How old that knowledge is.
  final Duration age;

  /// True when the address was located and the modem forgot it: for example,
  /// the modem it lived at went unheard. It is then not located.
  final bool gone;

  /// The bytes one burst to the address carries within the modem's airtime
  /// ceiling, at the format now used, less the modem's own overhead in the
  /// burst; a datagram takes its own two-byte length as well.
  ///
  /// Control items that carry no datagram are not counted, as the modem
  /// leaves them out when a datagram would not otherwise fit. For an address
  /// not located, the burst is one to everyone for the address, at the
  /// modem's first-contact rate. It is the figure a link layer divides by its
  /// frame size to get frames per burst.
  final int burstRoom;

  /// The path's state: up, being queried, or gone from a query given up until
  /// the modem is heard again. Null for an address that has never been
  /// located, where there is no path to describe.
  final LinkPathState? pathState;

  /// The typical reply wait for the path, for a full burst at the current
  /// format (the [burstRoom] burst): seconds from [TransmittedEvent.time] to
  /// the start of a prompt reply. Null for an address not located, where no
  /// path is known, and when [ModemCapabilities.replyWait] is false.
  final Duration? replyWaitTypical;

  /// The upper reply wait for the same full burst: the same with the longer
  /// notice time used when no carrier indication is supplied and the ordinary
  /// access wait a reply that misses the first slot pays, or the high of the
  /// recent measured excess plus the full burst's decode estimate once one
  /// has been measured. It is never below [replyWaitTypical]. Null for an
  /// address not located, and when [ModemCapabilities.replyWait] is false.
  ///
  /// A retry timer started at a burst's end takes
  /// [TransmittedEvent.replyWaitUpper] for that burst, not this full-burst
  /// figure. The measured figures count no time the channel was busy with
  /// another modem.
  final Duration? replyWaitUpper;

  @override
  bool operator ==(Object other) =>
      other is LinkStateEvent &&
      address == other.address &&
      located == other.located &&
      format == other.format &&
      rateBitsPerSecond == other.rateBitsPerSecond &&
      recommendedRateBitsPerSecond == other.recommendedRateBitsPerSecond &&
      datagramRoom == other.datagramRoom &&
      knowledge == other.knowledge &&
      age == other.age &&
      gone == other.gone &&
      burstRoom == other.burstRoom &&
      pathState == other.pathState &&
      replyWaitTypical == other.replyWaitTypical &&
      replyWaitUpper == other.replyWaitUpper;

  @override
  int get hashCode => Object.hash(address, located, format, rateBitsPerSecond, recommendedRateBitsPerSecond,
      datagramRoom, knowledge, age, gone, burstRoom, pathState, replyWaitTypical, replyWaitUpper);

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
  bool operator ==(Object other) => other is ChannelBusyEvent && busy == other.busy;

  @override
  int get hashCode => busy.hashCode;

  @override
  String toString() => 'ChannelBusyEvent(busy: $busy)';
}

/// The share of a window the channel was busy, split by what held it. Each
/// share is 0 to 1; [busy] is their sum.
final class ChannelOccupancyShare {
  const ChannelOccupancyShare({
    required this.busy,
    required this.own,
    required this.othersRead,
    required this.unreadable,
  });

  /// The share of the window the channel was busy.
  final double busy;

  /// The share held by this modem's own transmissions.
  final double own;

  /// The share held by other modems' bursts that were found and read.
  final double othersRead;

  /// The rest: a signal that could not be read, or the host's carrier
  /// indication with nothing decodable under it.
  final double unreadable;

  @override
  bool operator ==(Object other) =>
      other is ChannelOccupancyShare &&
      busy == other.busy &&
      own == other.own &&
      othersRead == other.othersRead &&
      unreadable == other.unreadable;

  @override
  int get hashCode => Object.hash(busy, own, othersRead, unreadable);

  @override
  String toString() =>
      'ChannelOccupancyShare(busy: $busy, own: $own, othersRead: $othersRead, unreadable: $unreadable)';
}

/// The channel occupancy is reported at the fixed interval, with the modem's
/// clock on the figures.
final class ChannelOccupancyEvent extends ModemEvent {
  const ChannelOccupancyEvent({required this.time, required this.lastMinute, required this.lastTenMinutes});

  /// The modem clock when the figures were taken.
  final Duration time;

  /// The share of the last minute, split three ways.
  final ChannelOccupancyShare lastMinute;

  /// The share of the last ten minutes, split three ways.
  final ChannelOccupancyShare lastTenMinutes;

  @override
  bool operator ==(Object other) =>
      other is ChannelOccupancyEvent &&
      time == other.time &&
      lastMinute == other.lastMinute &&
      lastTenMinutes == other.lastTenMinutes;

  @override
  int get hashCode => Object.hash(time, lastMinute, lastTenMinutes);

  @override
  String toString() => 'ChannelOccupancyEvent(time: $time, lastMinute: $lastMinute, lastTenMinutes: $lastTenMinutes)';
}

/// Push-back for a slow link.
final class CongestionEvent extends ModemEvent {
  const CongestionEvent({required this.address, required this.writable});

  /// The address the queue is for. May be key-only.
  final LinkAddress address;

  /// False when the queue is full and a send would be refused; true when it
  /// has drained.
  final bool writable;

  @override
  bool operator ==(Object other) => other is CongestionEvent && address == other.address && writable == other.writable;

  @override
  int get hashCode => Object.hash(address, writable);

  @override
  String toString() => 'CongestionEvent(address: $address, writable: $writable)';
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
