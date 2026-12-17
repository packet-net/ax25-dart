# modem_host

The modem-neutral host interface between a packet host and a modem, as a Dart API, plus an in-memory fake modem for host tests.

The contract is `Packet.ModemHost` 0.1.2 in packet-net/modem-host, documented in its [docs/contract.md](https://github.com/packet-net/modem-host/blob/main/docs/contract.md). This package is the Dart form of that contract and tracks version 0.1.2. The host interface replaces KISS; KISS sits behind it as a backwards-compatibility shim (`KissModem`) and is the only real backend for now; other modems implement the interface directly. It is pure Dart and works on the web. It knows nothing about AX.25.

## Layout

- `package:modem_host/modem_host.dart` is the interface, the value types, the clock, the KISS codec and shim, and the fake modem. It imports no `dart:io`.
- `package:modem_host/tcp.dart` is the TCP byte link. It is the only library in the package that imports `dart:io`; the main import never touches it, so web builds are unaffected.

## The interface

The interface is modem-neutral: nothing in it belongs to one modulation or modem family. `PacketModem` is the abstract class. A host subscribes to `events`, calls `setIdentity` once at start, and then uses `send`, `cancelTag`, `cancelAddress`, `snapshot` and `close`. `now` is the modem's clock in `Duration`, the same clock every event time is on.

Requests:

- `setIdentity(String callsign)`: the transmitter identifier. Until accepted, `send` returns `SendNoIdentity`. Same callsign again is `accepted`, a different one is `different`, and anything outside 1 to 16 characters of upper-case A to Z, digits 0 to 9, `/` and `-` is `invalid`. It is not a link address, and several modems may use the same one.
- `send(datagram, to, from, protocol, tag, reportWanted, priority)`: returns a sealed `SendAnswer` at once. `SendAccepted`, `SendTooLarge` (with the datagram size and the room that fitted), `SendQueueFull`, or `SendNoIdentity`. The identity is checked first, so with no identity the answer is `SendNoIdentity` even when the datagram would be too large. `reportWanted` is carried only when `pathReport` is true and is otherwise ignored. `to` and `from` may be key-only addresses; addresses with the same key are one station. Any error in the arguments throws `ArgumentError`, and a send after `close` throws `StateError`. A modem may raise events before a send returns.
- `cancelTag(int tag)` and `cancelAddress(LinkAddress address)`: remove queued datagrams that have not gone into a burst, raise `DroppedEvent` with `DropReason.cancelled` for each, and return how many were removed. A datagram already in a burst cannot be recalled. A modem without the `cancel` capability returns 0, removes nothing and raises nothing.
- `snapshot()`: the `LinkStateEvent` of every address the host has sent to, taken now, in the order they were first sent to. `LinkAddress.everyone` has no entry. A plain modem gives one fixed configured answer per address, the same answer as the `LinkStateEvent` it raised when the host first sent to that address.
- `close()`: closing because the link went or because the host closes does the same. Every accepted datagram still waiting, queued or in a burst, ends in one `DroppedEvent` with `DropReason.linkClosed`, then the event stream closes and the modem raises nothing more. Completes when the event stream is closed. Idempotent.

Events:

Every event is a subclass of the sealed `ModemEvent`:

- `ReceivingEvent(from, expectedEnd)` and `BurstFinishedEvent(from, decoded)`: the bracket around one received burst. `from` is nullable when no address is known; both carry the same value.
- `TransmittedEvent(tag, address, burst, format, rateBitsPerSecond, airtime, time, replyWaitTypical, replyWaitUpper)`. `format` is nullable. The reply waits are non-nullable and are zero when `replyWait` is false.
- `DroppedEvent(tag, reason)`
- `ReceivedEvent(datagram, from, protocol, addressing, forAddress, qualityDb)`. `from` and `forAddress` are nullable and may be key-only; `qualityDb` is nullable.
- `LinkStateEvent(address, located, format, rateBitsPerSecond, recommendedRateBitsPerSecond, datagramRoom, knowledge, age, gone, burstRoom, pathState, replyWaitTypical, replyWaitUpper)`. `burstRoom` is non-nullable; the reply waits are null when `replyWait` is false or the address is not located.
- `PathReportEvent(address, recommendedFormat, failed)`
- `BurstNotDecodedEvent(address, tags)`
- `ChannelBusyEvent(busy)`
- `ChannelOccupancyEvent(time, lastMinute, lastTenMinutes)` with `ChannelOccupancyShare`
- `CongestionEvent(address, writable)`

`LinkProtocol` holds the protocol byte constants: `ax25Frame` 0x00, `ip` 0xCC, `arp` 0xCD, `netRom` 0xCF and `noLayer3` 0xF0.

Every accepted datagram ends in exactly one `TransmittedEvent` or one `DroppedEvent`, never both and never twice. A datagram refused by `send` is not queued and gets no outcome. When the modem closes, because its link went or the host closed or disposed it, every datagram still waiting ends in `DroppedEvent` with `DropReason.linkClosed`, and after that the modem raises nothing more. A datagram that waited too long, for example a KISS TNC that never echoed its ACKMODE id, has `DropReason.expired`.

### Threading

The C# contract says a modem accepts `SetIdentity`, `Send`, `Cancel` and `Snapshot` from any thread outside its own event handlers and serialises them itself. A handler returns promptly, must not block on another thread that calls the modem, copies any memory it keeps (`ReceivedEvent.Datagram` is valid only during the call), and calls nothing on the modem except `NowSeconds`. Handlers of one event run in subscription order; the host subscribes before it sends. A modem may raise events before a host call returns. `NowSeconds` is safe to call from inside a handler while the modem's lock is held and raises nothing.

In Dart there is one isolate, so there are no threads and no locks. Calls may come from any async context outside the modem's own event handlers, and the modem serialises them itself. A handler still returns promptly and calls nothing on the modem except `now`; it must not send, cancel or otherwise call back into the modem, because the modem may be mid-call or updating its own state. A handler copies any datagram it keeps. Handlers of one event run in subscription order, and the host subscribes before it sends. A modem may raise events before a host call returns.

### One stream, and why

Events arrive on the single `Stream<ModemEvent> events`, not one stream per kind. All events are ordered together, which matters for the exactly-one `TransmittedEvent` or `DroppedEvent` rule and means a host switches exhaustively on the sealed event type from one subscription. Events are broadcast: subscribe before sending, because a listener does not receive events raised before it subscribed.

### Tags

A tag is a Dart `int` chosen by the host. The modem compares it and returns it in `TransmittedEvent`, `DroppedEvent` and `BurstNotDecodedEvent`, and cancels by it. The modem never interprets it.

### Link addresses

`LinkAddress` is 1 to 32 opaque bytes the host chooses, or an address known only by its key. It compares and copies bytes and never reads them as text or addresses. `LinkAddress.everyone` is the reserved broadcast address; it is not valid as a `from` address.

The `key` is the CRC-32 of the bytes exactly as in C# `LinkAddress`: polynomial 0x04C11DB7, started at all ones, each byte most significant bit first, nothing reflected and nothing inverted. `LinkAddress.keyOf(bytes)` gives it without making an address, and `LinkAddress.fromAscii` rejects code units above 0x7F. A key-only address made with `LinkAddress.fromKey(key)` is equal only to another key-only address with the same key, not to the byte address with that key. `send` and `cancelAddress` accept key-only addresses. Addresses with the same key are one station to every modem: a key-only address reaches the station first sent to by its full address, and `LinkStateEvent`, `snapshot` and `TransmittedEvent` carry the first address the host gave. A fake pair delivery reports the sender by its key-only address (as a real modem that learned only the CRC-32 key does).

## Capabilities

`PacketModem.capabilities` is a `ModemCapabilities` statement matching `Packet.ModemHost.ModemCapabilities` 0.1.2. Every constructor field is optional and defaults to false, so adding a field later does not break a modem that constructs a capability statement without it. A host branches on the individual fields it needs, never on `adaptive` alone. What a host may rely on when a field is false is in the contract.

| Field | Meaning |
| --- | --- |
| `adaptive` | Rate, format and room change per address, and `LinkStateEvent` describes a real path. False: fixed values from configuration, marked `LinkKnowledge.configured`, raised once per address on the first send and returned by `snapshot`; `rateBitsPerSecond` is the configured rate and `recommendedRateBitsPerSecond` is null. |
| `exactTransmitted` | `TransmittedEvent` is raised when the burst has left the transmitter. False means it is raised on write and is approximate. |
| `cancel` | `cancelTag` and `cancelAddress` remove queued datagrams. |
| `channelBusy` | `ChannelBusyEvent` is raised when the channel becomes busy or clear. |
| `receivingBracket` | `ReceivingEvent` and `BurstFinishedEvent` bracket each received burst. |
| `replyWait` | The reply wait figures on `TransmittedEvent` and `LinkStateEvent` are filled. False means transmitted ones are zero and not to be used, and link-state ones are null. |
| `pathReport` | `reportWanted` is carried and `PathReportEvent` is raised. |
| `burstNotDecoded` | `BurstNotDecodedEvent` is raised. |
| `congestion` | `CongestionEvent` is raised when a queue fills and when it drains. |
| `occupancy` | `ChannelOccupancyEvent` is raised. |
| `expeditedFirstSlot` | An expedited datagram can use the priority slot on air. False means the modem may move an expedited datagram ahead in its own queue, and a host may send everything as ordinary. |
| `senderAddress` | `ReceivedEvent` says who sent it (`from`) and whom it was for (`forAddress`, when not for this station), with `addressing`. False means `from` and `forAddress` are null and `addressing` is `Addressing.unknown`. |
| `quality` | `ReceivedEvent` carries a quality figure in `qualityDb`. False means it is null. |

`ModemCapabilities.adaptiveModem` has all fields true. `ModemCapabilities.plainModem` has all false, which is a fixed-rate modem without ACKMODE.

## KISS shim

`KissModem` is the backwards-compatibility shim behind the host interface and the only backend for now. It implements `PacketModem` over a KISS TNC on any `ByteLink` (a stream in, a write out, a close and a `closed` future that completes once). The byte link abstraction is in `package:modem_host/modem_host.dart`; TCP, serial and Bluetooth plug in by implementing `ByteLink`.

`KissCodec` encodes KISS frames and `KissDecoder` decodes a byte stream:

- FEND 0xC0, FESC 0xDB, TFEND 0xDC, TFESC 0xDD from the 1987 KISS TNC protocol (`ax25spec/doc/kiss-tnc-protocol.md`, sections 2 and 3). Every byte between delimiters, the command byte included, is escaped.
- The command byte has the port in the high nibble and the command in the low nibble (0 data, 1 TXDELAY, 2 persistence, 3 slot time, 4 TX tail, 5 full duplex, 6 set hardware, 0x0C ACKMODE).
- ACKMODE is the G8BPQ command 0x0C (`ax25spec/doc/multi-drop-kiss-operation.md`, "Acknowledgment Mode"): the host sends `FEND (port<<4)|0x0C idHi idLo data FEND` and the TNC echoes `FEND (port<<4)|0x0C idHi idLo FEND` when the frame has been sent.
- The decoder tolerates arbitrary chunk boundaries, ignores junk before the first FEND and empty frames between FENDs, drops an over-size frame (default cap 8192 unescaped bytes) and resynchronises at the next FEND, discards a malformed escape pair while continuing assembly, and drops a partial frame when a FEND arrives while an escape is pending (that FEND starts the next frame).

`KissConfiguration` has `port` (0 to 15), `ackMode` (off by default), `ackTimeout` (default 2 minutes), `rateBitsPerSecond`, `format` and `datagramRoom`.

- With `ackMode: true` the low 16 bits of the host tag are sent as the ACKMODE id and `TransmittedEvent` is raised when the matching echo arrives; `exactTransmitted` is true. A duplicate echo or an unknown id is ignored. Tags that share their low 16 bits while both are outstanding are not distinguished by the TNC, so their echoes complete the oldest first. If no echo arrives within `ackTimeout`, measured on the injected clock, the datagram ends in `DroppedEvent` with `DropReason.expired` and a later echo is ignored. Dire Wolf does not support ACKMODE: it treats command 0x0C as XKISS and does not transmit such frames, so leave `ackMode` off with Dire Wolf.
- With `ackMode: false` (the default) the frame goes as a KISS data frame and `TransmittedEvent` is raised when the link write completes; `exactTransmitted` is false and the airtime is estimated from the datagram length and the configured rate.
- ACKMODE is one choice for the whole modem, made in `KissConfiguration`, not per datagram.
- The TNC's channel access parameters are the shim's own methods (`setTxDelay`, `setPersistence`, `setSlotTime`), not part of the host interface.
- `setIdentity` validates and stores the callsign but does not put it on air; the TNC does its own identification or none. Without an identity `send` returns `SendNoIdentity`.
- Capabilities: `adaptive`, `cancel`, `channelBusy`, `receivingBracket`, `replyWait`, `pathReport`, `burstNotDecoded`, `congestion`, `occupancy`, `expeditedFirstSlot`, `senderAddress` and `quality` are all false; `exactTransmitted` is true only with `ackMode`. The shim never raises `ReceivingEvent`, `BurstFinishedEvent`, `ChannelBusyEvent`, `PathReportEvent`, `BurstNotDecodedEvent`, `CongestionEvent` or `ChannelOccupancyEvent`.
- Addresses, including key-only addresses, are accepted and ignored: the KISS frame carries the tag id (with ACKMODE) and the datagram only. Addresses with the same key are one station and events carry the first address the host gave. `LinkState` is one fixed answer from configuration, with knowledge `configured`, `rateBitsPerSecond` the configured rate, `recommendedRateBitsPerSecond` null (a plain modem recommends nothing) and `burstRoom` equal to `datagramRoom`; the shim reports it on the first send to an address and in `snapshot`, and both carry the same answer. `TransmittedEvent` carries zero reply waits.
- Expedited datagrams go ahead of queued ordinary ones in the shim's own queue only. `cancelTag` and `cancelAddress` return 0, remove nothing and raise nothing.
- Received KISS data frames on the configured port are raised as `ReceivedEvent` with `from` null, `protocol` `LinkProtocol.ax25Frame` (0x00, a whole AX.25 frame), `addressing` `Addressing.unknown`, `forAddress` null and `qualityDb` null. Other ports, parameter commands and empty data frames are ignored.
- Optional KISS parameter commands are sent only when the host calls `setTxDelay`, `setPersistence` or `setSlotTime`; nothing is sent by default.
- `close()` drops queued, in-flight and pending ACKMODE datagrams with `DropReason.linkClosed`, closes the event stream and closes the byte link. The same happens when the byte link closes under it. A send after close throws `StateError`. After close the shim raises nothing more.

## TCP byte link

`TcpByteLink.connect(host, port, timeout: ..., closeTimeout: ..., clock: ...)` from `package:modem_host/tcp.dart` connects to a TCP server such as Dire Wolf, LinBPQ or pdn-soundmodem and implements `ByteLink`. `TcpByteLink(socket, closeTimeout: ..., clock: ...)` wraps an already connected `Socket`.

- The connect timeout defaults to 5 seconds and throws `TimeoutException` when it passes; a failed connection throws `SocketException` sooner and cancels the timeout. The timeout timer uses the injected `Clock`, so tests drive it with `FakeClock`. The attempt uses `Socket.startConnect`; on timeout its `ConnectionTask` is cancelled, and any socket that arrives later is destroyed.
- `write` copies the bytes and chains writes in call order so concurrent writes do not interleave or clash; each waits for the socket flush. After close it throws `StateError`, and a write failure closes the link before rethrowing, even if the read side is healthy.
- `close` waits for writes already accepted before it finishes or fails, then flushes, closes the sending side, destroys the socket, cancels the subscription and is idempotent. The input stream ends and `closed` completes. The wait is bounded by `closeTimeout` (default 5 seconds) on the injected clock: when it expires, the socket is destroyed, pending writes fail with a one-line `TimeoutException`, and `close` completes.
- Pausing the `input` subscription pauses the socket stream and resuming it resumes reading.
- When the far end closes (normal end of stream or socket error), the input stream ends, any error is forwarded on it, the socket is destroyed and the subscription cancelled, and `closed` completes. A later close completes too.

## The fake modem

`FakeModem` implements `PacketModem` in memory on an injectable `Clock`. Tests pass a `FakeClock` and call `advance`; nothing waits on real time. It obeys the capability fields it declares.

- `setIdentity` follows the same rules as the interface.
- `send` validates, checks identity first, enforces link `datagramRoom`, copies the datagram, starts the next datagram immediately when nothing is transmitting, and queues the rest. Each transmitted datagram is one burst, completing after `airtime` on the clock; burst numbers increment and wrap modulo 16. Addresses with the same key share one queue and one link state, and events carry the first address the host gave.
- `maxQueuedPerAddress` bounds a queue (null for unlimited, at least 1 otherwise) and raises `CongestionEvent` when it fills and when it drains, if `congestion` is true. A full queue returns `SendQueueFull`.
- `replyWait` false means transmitted reply waits are zero and link-state ones are null; true reports the configured waits, or zero when none were configured.
- `cancelTag` and `cancelAddress` cancel queued datagrams and pending injected drops, not the one on air, when `cancel` is true.
- `configureLink` sets format, rate each way, room, knowledge, burst room, path state, reply waits and age origin for an address; `burstRoom` defaults to `datagramRoom`. Lowering `datagramRoom` drops queued datagrams that no longer fit with `DropReason.noLongerFits`. `forgetLink` marks the address gone and not located; queued datagrams are not dropped but go out marked for the address. Both raise `LinkStateEvent` when the address has been sent to. A non-adaptive fake keeps one fixed configured answer per address: its `LinkState` knowledge is always `configured`, its recommended rate is null, `forgetLink` throws `StateError`, and `configureLink` throws `StateError` once the address has been sent to.
- `injectDrops(count, reason, delay)` drops the next accepted datagrams with a chosen reason after a chosen delay, through `DroppedEvent`; cancellation still wins if it happens first.
- `pairWith` connects two fakes both ways: each transmission raises `ReceivingEvent` on the peer when the peer reports `receivingBracket`, then at completion the peer gets `ReceivedEvent` and `BurstFinishedEvent(decoded: true)`. `from` is key-only when the receiver reports `senderAddress`; otherwise `from` and `forAddress` are null and `addressing` is `Addressing.unknown`. `qualityDb` is the configured quality when the receiver reports `quality`, otherwise null. Closing mid-burst closes the peer bracket with `decoded: false`. `unpair` removes the link.
- `close` drops active, queued and scheduled drops with `DropReason.linkClosed` and closes the event stream; sends after close throw `StateError`. After close the fake raises nothing more.
- Expedited datagrams go ahead of ordinary ones in the fake's own queue only. The fake does not simulate channel access, reports, occupancy or overhearing.

## Dart-idiom differences from C# Packet.ModemHost 0.1.2

1. **Single event stream instead of separate C# events.** Dart exposes one ordered `Stream<ModemEvent>` of sealed subclasses. The order across event kinds is part of the contract, and a host can switch exhaustively on one subscription.
2. **Sealed send answer instead of `SendResult` enum, and named cancel methods.** `SendAnswer` is a sealed hierarchy, and `SendTooLarge` carries the size and maximum room. Dart has no method overloads, so `cancelTag` and `cancelAddress` replace `Cancel(tag)` and `Cancel(address)`.
3. **Tags are `int`, not a `HostTag` wrapper.** The host chooses them; the modem only compares them.
4. **Times are `Duration` on the modem clock.** `now` is the Dart form of C# `NowSeconds`. Event time fields drop the C# `Seconds` suffix: `expectedEnd`, `time`, `airtime`, `age`, the reply waits and occupancy `time`.
5. **An absent link address is null.** Dart has no default empty `LinkAddress`, so `LinkAddress.isEmpty` is not present and `ReceivingEvent.from` and `BurstFinishedEvent.from` are nullable where C# uses its default empty address. `LinkAddress.fromAscii` rejects code units above 0x7F rather than replacing them.
6. **Interface and enum names follow Dart.** `PacketModem` is named after C# `IPacketModem`; `For` is `forAddress` because `for` is reserved. `ModemCapabilities` is a final class with a const constructor and fields defaulting false instead of a C# record with init properties.
7. **Argument errors and post-close sends use Dart exceptions.** Invalid arguments throw `ArgumentError` and a send after close throws `StateError`, Dart's equivalents of the C# exceptions.
8. **No separate lifetime interface.** C# 0.1.2 adds the optional `IModemLifetime` (`IsClosed`, and a `Closed` event raised once after the `LinkClosed` drops). In Dart the event stream closing is that signal: every modem has it, it comes after the `linkClosed` drops, and nothing follows it. `KissModem.isClosed` is the Dart form of `IsClosed`.

## Tests

From the repository root:

```
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
```

Then in `packages/modem_host`:

```
dart test
```

## License

[BSD-2-Clause](LICENSE).
