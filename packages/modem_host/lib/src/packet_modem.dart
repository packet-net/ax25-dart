/// The modem host interface.
library;

import 'capabilities.dart';
import 'events.dart';
import 'link_address.dart';

/// What [PacketModem.setIdentity] did.
enum IdentityResult {
  /// The callsign is the modem's: it was set, or it was already this one.
  /// Nothing changes if it was.
  accepted,

  /// Not 1 to 16 characters of A to Z, 0 to 9, '/' and '-'. Nothing changes.
  invalid,

  /// The modem has a different callsign already. Nothing changes: to change
  /// callsign, make a new modem.
  different,
}

/// The immediate answer to [PacketModem.send].
///
/// Accepted datagrams go into the queue. Every accepted datagram later ends
/// in exactly one [TransmittedEvent] or one [DroppedEvent].
sealed class SendAnswer {
  const SendAnswer();
}

/// The datagram is queued. Its fate is told by the modem's [TransmittedEvent]
/// or [DroppedEvent].
final class SendAccepted extends SendAnswer {
  const SendAccepted();
}

/// The datagram is larger than one burst to that address carries at the
/// format it would go at now (see [LinkStateEvent.datagramRoom]).
///
/// The modem never splits a datagram. [size] is the datagram's length and
/// [maximumRoom] is what fitted when it was refused.
final class SendTooLarge extends SendAnswer {
  const SendTooLarge({required this.size, required this.maximumRoom});

  final int size;
  final int maximumRoom;

  @override
  String toString() => 'SendTooLarge(size: $size, maximumRoom: $maximumRoom)';
}

/// The queue to that address holds its limit of airtime.
///
/// A [CongestionEvent] with `writable: true` follows when it drains, when
/// [ModemCapabilities.congestion] is true.
final class SendQueueFull extends SendAnswer {
  const SendQueueFull();

  @override
  String toString() => 'SendQueueFull()';
}

/// The modem has no identity yet ([PacketModem.setIdentity]) and does not
/// transmit. Nothing is queued.
final class SendNoIdentity extends SendAnswer {
  const SendNoIdentity();

  @override
  String toString() => 'SendNoIdentity()';
}

/// How urgent a datagram is: ordinary ones wait their turn for the channel;
/// an expedited one (an acknowledgement or response) may use the first slot
/// after a burst.
enum SendPriority { ordinary, expedited }

/// The modem as a packet host sees it: requests from the host and events from
/// the modem.
///
/// The contract a modem keeps is in packet-net/modem-host `docs/contract.md`
/// (C# `Packet.ModemHost` 0.1.1). The Dart form uses one ordered event stream
/// instead of separate events, a sealed [SendAnswer] instead of a
/// `SendResult` enum, `int` tags, and [Duration] times on the modem clock.
///
/// Threads, in Dart: the modem runs on one isolate. Calls may come from any
/// async context outside the modem's own event handlers, and the modem
/// serialises them itself. A handler runs on that isolate, returns promptly,
/// and calls nothing on the modem except [now]: it must not send, cancel or
/// otherwise call back into the modem, because the modem may be mid-call or
/// updating its own state. A handler copies any memory it keeps:
/// [ReceivedEvent.datagram] is valid only during the call. Handlers of one
/// event run in subscription order; the host subscribes before it sends. A
/// modem may raise events before a host call returns.
abstract class PacketModem {
  /// What this modem can do.
  ///
  /// A host branches on the individual fields it needs, never on [adaptive]
  /// alone.
  ModemCapabilities get capabilities;

  /// The modem's clock. Every time in an event is on this clock.
  ///
  /// This is the one modem member an event handler may call: it reads the
  /// clock while the modem's state may be held and raises nothing.
  Duration get now;

  /// The single ordered stream of events this modem raises.
  ///
  /// Subscribe before sending. Events are broadcast; a new listener does not
  /// receive events raised before it subscribed.
  Stream<ModemEvent> get events;

  /// Gives the modem the callsign its transmitter identifies with.
  ///
  /// Until it has one the modem does not transmit and [send] returns
  /// [SendNoIdentity]. The callsign is 1 to 16 characters of upper-case A to
  /// Z, digits 0 to 9, '/' and '-'. Giving the same callsign again is
  /// [IdentityResult.accepted] and changes nothing; a different one is
  /// [IdentityResult.different]: to change callsign, make a new modem. It is
  /// not a link address, and several modems may use the same one.
  IdentityResult setIdentity(String callsign);

  /// Queues a datagram for a link address, or for [LinkAddress.everyone], and
  /// says whether it was taken.
  ///
  /// [datagram] is 1 to 65535 bytes and is copied. An accepted datagram ends
  /// in exactly one [TransmittedEvent] or one [DroppedEvent]. A refused send
  /// queues nothing and raises nothing for the datagram.
  ///
  /// The identity is checked first: with no identity the answer is
  /// [SendNoIdentity], even when the datagram is too large or the queue is
  /// full. Then the size and the queue are checked. [protocol] is 0 to 255,
  /// carried unchanged (see [LinkProtocol]); the modem does not filter on it.
  /// [tag] is any host-chosen integer, compared and never interpreted; it
  /// comes back in [TransmittedEvent] or [DroppedEvent] and cancels with
  /// [cancelTag]. [from] must be one of the host's own addresses and not
  /// [LinkAddress.everyone]. [to] and [from] may be key-only addresses made
  /// with [LinkAddress.fromKey]; a key-only address reaches the same queue as
  /// the full address with its key. [reportWanted] asks for a report on the
  /// path and is carried only when [ModemCapabilities.pathReport] is true;
  /// otherwise it is ignored. [priority] marks an acknowledgement or
  /// response expedited.
  ///
  /// Throws [ArgumentError] for a malformed argument and [StateError] after
  /// [close]. A modem may raise events before this returns. The modem answers
  /// immediately; a successful send can still be dropped later.
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  });

  /// Drops every queued datagram with [tag] that has not gone into a burst and
  /// raises [DroppedEvent] with [DropReason.cancelled] for each; returns how
  /// many were removed.
  ///
  /// A datagram already in a burst cannot be recalled. A modem with
  /// [ModemCapabilities.cancel] false returns 0, removes nothing and raises
  /// nothing.
  int cancelTag(int tag);

  /// Drops every queued datagram for [address] that has not gone into a burst
  /// and raises [DroppedEvent] with [DropReason.cancelled] for each; returns
  /// how many were removed.
  ///
  /// [address] may be key-only and reaches the same station as the full
  /// address with its key. A datagram already in a burst cannot be recalled.
  /// A modem with [ModemCapabilities.cancel] false returns 0, removes nothing
  /// and raises nothing.
  int cancelAddress(LinkAddress address);

  /// What the modem knows of every link address the host has sent to, taken
  /// now, in the order they were first sent to.
  ///
  /// [LinkAddress.everyone] has no entry. A modem with
  /// [ModemCapabilities.adaptive] false gives one fixed answer from
  /// configuration per address, marked [LinkKnowledge.configured]: the same
  /// answer as the [LinkStateEvent] it raised when the host first sent to that
  /// address.
  List<LinkStateEvent> snapshot();

  /// Closes the modem.
  ///
  /// Closing because the link went or because the host closes does the same:
  /// every accepted datagram still queued (and any in a burst not yet
  /// finished) ends in one [DroppedEvent] with [DropReason.linkClosed], then
  /// the event stream closes and the modem raises nothing more. Completes
  /// when the event stream is closed. Idempotent. A [send] after close throws
  /// [StateError].
  Future<void> close();
}
