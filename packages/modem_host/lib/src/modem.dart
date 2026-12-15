/// The modem host interface.
library;

import 'capabilities.dart';
import 'events.dart';
import 'link_address.dart';

/// What [Modem.setIdentity] did.
enum IdentityResult {
  /// The callsign is the modem's: it was set, or it was already this one.
  accepted,

  /// Not 1 to 16 characters of A to Z, 0 to 9, '/' and '-'. Nothing changed.
  invalid,

  /// The modem already has a different callsign. Nothing changed.
  different,
}

/// The immediate answer to [Modem.send].
///
/// Accepted datagrams go into the queue. Every accepted datagram later ends
/// in exactly one [TransmittedEvent] or one [DroppedEvent].
sealed class SendAnswer {
  const SendAnswer();
}

/// The datagram is queued.
final class SendAccepted extends SendAnswer {
  const SendAccepted();
}

/// The datagram is larger than one burst to that address currently carries.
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

/// The queue for that address is full.
///
/// A [CongestionEvent] with `writable: true` follows when it drains.
final class SendQueueFull extends SendAnswer {
  const SendQueueFull();

  @override
  String toString() => 'SendQueueFull()';
}

/// The modem has no identity yet and does not transmit.
final class SendNoIdentity extends SendAnswer {
  const SendNoIdentity();

  @override
  String toString() => 'SendNoIdentity()';
}

/// Where a datagram is urgent: ordinary traffic waits for the channel,
/// expedited traffic is an acknowledgement or response and may use the
/// priority slot.
enum SendPriority { ordinary, expedited }

/// A modem host interface.
///
/// The host hands the modem datagrams and requests. The modem owns channel
/// access, rate choice and identification, and reports what happened as a
/// single ordered [events] stream. The interface knows nothing about AX.25.
abstract class Modem {
  /// What this modem offers.
  ///
  /// The statement is provisional; see [ModemCapabilities].
  ModemCapabilities get capabilities;

  /// The single ordered stream of events this modem raises.
  ///
  /// Subscribe before sending. Events are broadcast; a new listener does not
  /// receive events raised before it subscribed.
  Stream<ModemEvent> get events;

  /// Gives the modem the callsign its transmitter identifies with.
  ///
  /// A modem with no identity does not transmit and [send] returns
  /// [SendNoIdentity]. The callsign is 1 to 16 characters of upper-case A to
  /// Z, digits 0 to 9, '/' and '-'. Giving the same callsign again is
  /// [IdentityResult.accepted]; a different one is
  /// [IdentityResult.different]. It is not a link address.
  IdentityResult setIdentity(String callsign);

  /// Queues a datagram for a link address, or for [LinkAddress.everyone].
  ///
  /// [datagram] is 1 to 65535 bytes and is copied. [tag] is any host-chosen
  /// integer, compared and never interpreted; it comes back in
  /// [TransmittedEvent] or [DroppedEvent] and can be cancelled with
  /// [cancelTag]. [protocol] is 0 to 255, carried unchanged. [from] must be
  /// one of the host's own addresses and not [LinkAddress.everyone]. [to] and
  /// [from] may be key-only addresses made with [LinkAddress.fromKey]; they
  /// reach the same queue as the full address with the same key.
  ///
  /// The identity is checked first: with no identity accepted, the answer is
  /// [SendNoIdentity] even when the datagram is too large or the queue is
  /// full. Then the size and the queue are checked. Throws [ArgumentError]
  /// for a malformed argument and [StateError] after [close]. The modem's
  /// answer is returned immediately; a successful send can still be dropped
  /// later.
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  });

  /// Cancels every queued datagram with [tag] that has not gone into a burst,
  /// raising [DroppedEvent] with [DropReason.cancelled] for each.
  ///
  /// Returns how many were cancelled. A datagram already in a burst cannot be
  /// recalled. A modem with [ModemCapabilities.cancel] false returns 0.
  int cancelTag(int tag);

  /// Cancels everything queued for [address] that has not gone into a burst.
  ///
  /// [address] may be key-only and reaches the same queue as the full address
  /// with the same key. Returns how many were cancelled.
  int cancelAddress(LinkAddress address);

  /// The link state of every address the host has sent to, taken now.
  List<LinkStateEvent> snapshot();

  /// Closes the modem.
  ///
  /// Every accepted datagram still queued (and any in a burst not yet
  /// finished) ends in one [DroppedEvent] with [DropReason.linkClosed], then
  /// the event stream closes. Completes when the event stream is closed.
  /// Idempotent. A [send] after close throws [StateError].
  Future<void> close();
}
