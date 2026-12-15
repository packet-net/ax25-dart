# modem_host

The modem-neutral host interface between a packet host and a modem, as a Dart API, plus an in-memory fake modem for host tests.

The host interface replaces KISS. KISS sits behind it as a backwards-compatibility shim (`KissModem`) and is the only real backend for now; other modems will implement the host interface directly. The design currently lives at packet-net/pdn-soundmodem `docs/dev/ofdm-fm/host-interface.md` and follows the C# `Station` API; when packet.net moves the interface to a modem-neutral package, this package will track it. It is pure Dart and works on the web. It knows nothing about AX.25.

## Layout

- `package:modem_host/modem_host.dart` is the interface, the value types, the clock, the KISS codec and shim, and the fake modem. It imports no `dart:io`.
- `package:modem_host/tcp.dart` is the TCP byte link. It is the only library in the package that imports `dart:io`; the main import never touches it, so web builds are unaffected.

## The interface

The interface is modem-neutral: nothing in it belongs to one modulation or modem family. `Modem` is the abstract class. A host subscribes to `events`, calls `setIdentity` once at start, and then uses `send`, `cancelTag`, `cancelAddress`, `snapshot` and `close`.

Requests:

- `setIdentity(String callsign)`: the transmitter identifier. Until accepted, `send` returns `SendNoIdentity`. Same callsign again is `accepted`, a different one is `different`, and anything outside 1 to 16 characters of upper-case A to Z, digits 0 to 9, `/` and `-` is `invalid`.
- `send(datagram, to, from, protocol, tag, reportWanted, priority)`: returns a sealed `SendAnswer` at once. `SendAccepted`, `SendTooLarge` (with the datagram size and the room that fitted), `SendQueueFull`, or `SendNoIdentity`. The identity is checked first, so with no identity the answer is `SendNoIdentity` even when the datagram would be too large. Any error in the arguments throws `ArgumentError`, and a send after `close` throws `StateError`.
- `cancelTag(int tag)` and `cancelAddress(LinkAddress address)`: remove queued datagrams that have not gone into a burst, raise `DroppedEvent` with `DropReason.cancelled` for each, and return how many were removed. A datagram already in a burst cannot be recalled. A modem without the `cancel` capability returns 0.
- `snapshot()`: the `LinkStateEvent` of every address the host has sent to, taken now.
- `close()`: every accepted datagram still queued or in a burst ends in one `DroppedEvent` with `DropReason.linkClosed`, then the event stream closes. Completes when the event stream is closed. Idempotent.

Events:

Every event is a subclass of the sealed `ModemEvent`:

- `ReceivingEvent(from, expectedEnd)` and `BurstFinishedEvent(from, decoded)`: the bracket around one received burst.
- `TransmittedEvent(tag, to, burst, format, rateBitsPerSecond, airtime, time, replyWaitTypical, replyWaitUpper)`
- `DroppedEvent(tag, reason)`
- `ReceivedEvent(datagram, from, protocol, addressing, forAddress, qualityDb)`
- `OverheardEvent(datagram, from, protocol, qualityDb)`
- `LinkStateEvent(address, located, format, rateBitsPerSecond, recommendedRateBitsPerSecond, datagramRoom, knowledge, age, gone, burstRoom, pathState, replyWaitTypical, replyWaitUpper)`
- `PathReportEvent(address, recommendedFormat, failed)`
- `BurstNotDecodedEvent(address, tags)`
- `ChannelBusyEvent(busy)`
- `OccupancyEvent(time, lastMinute, lastTenMinutes)`
- `CongestionEvent(address, writable)`
- `ModemSentEvent(kind, address, format)` with `ModemSentKind` report, identification, announcement, clash, sounding, calibration
- `IdentifiedEvent(callsign, capability)`

Every accepted datagram ends in exactly one `TransmittedEvent` or one `DroppedEvent`.

### One stream, and why

Events arrive on the single `Stream<ModemEvent> events`, not one stream per kind. All events are ordered together, which matters for the exactly-one `TransmittedEvent` or `DroppedEvent` rule and means a host switches exhaustively on the sealed event type from one subscription. Events are broadcast: subscribe before sending, because a listener does not receive events raised before it subscribed.

### Tags

A tag is a Dart `int` chosen by the host. The modem compares it and returns it in `TransmittedEvent`, `DroppedEvent` and `BurstNotDecodedEvent`, and cancels by it. The modem never interprets it.

### Link addresses

`LinkAddress` is 1 to 32 opaque bytes the host chooses, or an address known only by its key. It compares and copies bytes and never reads them as text or addresses. `LinkAddress.everyone` is the reserved broadcast address; it is not valid as a `from` address.

The `key` is the CRC-32 of the bytes exactly as in C# `LinkAddress`: polynomial 0x04C11DB7, started at all ones, each byte most significant bit first, nothing reflected and nothing inverted. `LinkAddress.keyOf(bytes)` gives it without making an address, and `LinkAddress.fromAscii` rejects code units above 0x7F. A key-only address made with `LinkAddress.fromKey(key)` is equal only to another key-only address with the same key, not to the byte address with that key. `send` and `cancelAddress` accept key-only addresses and reach the same queue as the full address with that key. Events carry key-capable addresses; a fake pair delivery reports the sender by its key-only address (as a real modem that learned only the CRC-32 key does).

## Capabilities (provisional)

`Modem.capabilities` is a `ModemCapabilities` statement so a host can tell an adaptive modem from a plain one. Upstream has not settled this statement; the fields here are the minimum `KissModem` and an adaptive modem need, and they may change when upstream defines it.

Every constructor field is optional and defaults to false, so adding a field later does not break a modem that constructs a capability statement without it.

| Field | Meaning |
| --- | --- |
| `adaptive` | Link rate, format and room change per address (`LinkStateEvent` is a real path). |
| `exactTransmitted` | `TransmittedEvent` is raised when the burst left the transmitter. False means it is raised on write and is approximate. |
| `cancel` | `cancelTag` and `cancelAddress` remove queued datagrams. |
| `channelBusy` | `ChannelBusyEvent` is raised. |
| `pathReport` | `reportWanted` is carried and `PathReportEvent` is raised. |
| `burstNotDecoded` | `BurstNotDecodedEvent` is raised. |
| `occupancy` | `OccupancyEvent` is raised. |
| `overheard` | `OverheardEvent` is raised for other stations' traffic. |
| `modemSent` | `ModemSentEvent` is raised for bursts the host did not ask for. |
| `expeditedFirstSlot` | An expedited datagram can use the priority slot on air. False means expedited only moves ahead in a host-side queue. |
| `identified` | `IdentifiedEvent` is raised for another station's identification. |
| `receivingBracket` | `ReceivingEvent` and `BurstFinishedEvent` bracket each received burst. |

`ModemCapabilities.adaptiveModem` has all fields true. `ModemCapabilities.plainModem` has all false, which is a fixed-rate modem without ACKMODE.

## KISS shim

`KissModem` is the backwards-compatibility shim behind the host interface and the only backend for now. It implements the reduced host interface over a KISS TNC on any `ByteLink` (a stream in, a write out, a close and a `closed` future that completes once). The byte link abstraction is in `package:modem_host/modem_host.dart`; TCP, serial and Bluetooth plug in by implementing `ByteLink`.

`KissCodec` encodes KISS frames and `KissDecoder` decodes a byte stream:

- FEND 0xC0, FESC 0xDB, TFEND 0xDC, TFESC 0xDD from the 1987 KISS TNC protocol (`ax25spec/doc/kiss-tnc-protocol.md`, sections 2 and 3). Every byte between delimiters, the command byte included, is escaped.
- The command byte has the port in the high nibble and the command in the low nibble (0 data, 1 TXDELAY, 2 persistence, 3 slot time, 4 TX tail, 5 full duplex, 6 set hardware, 0x0C ACKMODE).
- ACKMODE is the G8BPQ command 0x0C (`ax25spec/doc/multi-drop-kiss-operation.md`, "Acknowledgment Mode"): the host sends `FEND (port<<4)|0x0C idHi idLo data FEND` and the TNC echoes `FEND (port<<4)|0x0C idHi idLo FEND` when the frame has been sent.
- The decoder tolerates arbitrary chunk boundaries, ignores junk before the first FEND and empty frames between FENDs, drops an over-size frame (default cap 8192 unescaped bytes) and resynchronises at the next FEND, discards a malformed escape pair while continuing assembly, and drops a partial frame when a FEND arrives while an escape is pending (that FEND starts the next frame).

`KissConfiguration` has `port` (0 to 15), `ackMode` (off by default), `ackTimeout` (default 2 minutes), `rateBitsPerSecond`, `format` and `datagramRoom`.

- With `ackMode: true` the low 16 bits of the host tag are sent as the ACKMODE id and `TransmittedEvent` is raised when the matching echo arrives; `exactTransmitted` is true. A duplicate echo or an unknown id is ignored. Tags that share their low 16 bits while both are outstanding are not distinguished by the TNC, so their echoes complete the oldest first. If no echo arrives within `ackTimeout`, measured on the injected clock, the datagram ends in `DroppedEvent` with `DropReason.expired` and a later echo is ignored. Dire Wolf does not support ACKMODE: it treats command 0x0C as XKISS and does not transmit such frames, so leave `ackMode` off with Dire Wolf.
- With `ackMode: false` (the default) the frame goes as a KISS data frame and `TransmittedEvent` is raised when the link write completes; `exactTransmitted` is false and the airtime is estimated from the datagram length and the configured rate.
- `setIdentity` validates and stores the callsign but does not put it on air; the TNC does its own identification or none. Without an identity `send` returns `SendNoIdentity`.
- Capabilities: `adaptive` false, `cancel` false, `channelBusy` false, `pathReport` false, `burstNotDecoded` false, `occupancy` false, `overheard` false, `modemSent` false, `expeditedFirstSlot` false, `identified` false, `receivingBracket` false, and `exactTransmitted` from `ackMode`. The shim does not raise `ReceivingEvent` or `BurstFinishedEvent`.
- Addresses, including key-only addresses, are accepted and ignored: the KISS frame carries the tag id (with ACKMODE) and the datagram only. `LinkState` is one fixed answer from configuration, with knowledge `configured`; the shim reports it on the first send to an address and in `snapshot`.
- Expedited datagrams go ahead of queued ordinary ones in the shim's own queue only. `cancelTag` and `cancelAddress` return 0 and remove nothing.
- Received KISS data frames on the configured port are raised as `ReceivedEvent` with `from` null, `protocol` 0x00 (a whole AX.25 frame), `addressing` `Addressing.unknown` and `qualityDb` null. Other ports, parameter commands and empty data frames are ignored.
- Optional KISS parameter commands are sent only when the host calls `setTxDelay`, `setPersistence` or `setSlotTime`; nothing is sent by default.
- `close()` drops queued, in-flight and pending ACKMODE datagrams with `DropReason.linkClosed`, closes the event stream and closes the byte link. The same happens when the byte link closes under it. A send after close throws `StateError`.

## TCP byte link

`TcpByteLink.connect(host, port, timeout: ..., closeTimeout: ..., clock: ...)` from `package:modem_host/tcp.dart` connects to a TCP server such as Dire Wolf, LinBPQ or pdn-soundmodem and implements `ByteLink`. `TcpByteLink(socket, closeTimeout: ..., clock: ...)` wraps an already connected `Socket`.

- The connect timeout defaults to 5 seconds and throws `TimeoutException` when it passes; a failed connection throws `SocketException` sooner and cancels the timeout. The timeout timer uses the injected `Clock`, so tests drive it with `FakeClock`. The attempt uses `Socket.startConnect`; on timeout its `ConnectionTask` is cancelled, and any socket that arrives later is destroyed.
- `write` copies the bytes and chains writes in call order so concurrent writes do not interleave or clash; each waits for the socket flush. After close it throws `StateError`, and a write failure closes the link before rethrowing, even if the read side is healthy.
- `close` waits for writes already accepted before it finishes or fails, then flushes, closes the sending side, destroys the socket, cancels the subscription and is idempotent. The input stream ends and `closed` completes. The wait is bounded by `closeTimeout` (default 5 seconds) on the injected clock: when it expires, the socket is destroyed, pending writes fail with a one-line `TimeoutException`, and `close` completes.
- Pausing the `input` subscription pauses the socket stream and resuming it resumes reading.
- When the far end closes (normal end of stream or socket error), the input stream ends, any error is forwarded on it, the socket is destroyed and the subscription cancelled, and `closed` completes. A later close completes too.

## The fake modem

`FakeModem` implements `Modem` in memory on an injectable `Clock`. Tests pass a `FakeClock` and call `advance`; nothing waits on real time.

- `setIdentity` follows the same rules as the interface.
- `send` validates, checks identity first, enforces link `datagramRoom`, copies the datagram, starts the next datagram immediately when nothing is transmitting, and queues the rest. Each transmitted datagram is one burst, completing after `airtime` on the clock; burst numbers increment and wrap modulo 16.
- `maxQueuedPerAddress` bounds a queue (null for unlimited, at least 1 otherwise) and raises `CongestionEvent` when it fills and when it drains. A full queue returns `SendQueueFull`.
- `cancelTag` and `cancelAddress` cancel queued datagrams and pending injected drops, not the one on air.
- `configureLink` sets format, rate each way, room, knowledge, burst room, path state, reply waits and age origin for an address; lowering `datagramRoom` drops queued datagrams that no longer fit with `DropReason.noLongerFits`. `forgetLink` marks it gone and drops its queue with `DropReason.forgotten`. Both raise `LinkStateEvent` when the address has been sent to.
- `injectDrops(count, reason, delay)` drops the next accepted datagrams with a chosen reason after a chosen delay, through `DroppedEvent`; cancellation still wins if it happens first.
- `pairWith` connects two fakes both ways: each transmission raises `ReceivingEvent` on the peer, then at completion the peer gets `ReceivedEvent` (or `toEveryone` for a broadcast) and `BurstFinishedEvent(decoded: true)`. `from` is key-only. Closing mid-burst closes the peer bracket with `decoded: false`. `unpair` removes the link.
- `close` drops active, queued and scheduled drops with `DropReason.linkClosed` and closes the event stream; sends after close throw `StateError`.
- Expedited datagrams go ahead of ordinary ones in the fake's own queue only. The fake does not simulate channel access, reports, occupancy or overhearing.

## Differences from the C# `Station` API

1. **Single event stream instead of separate C# events.** Dart exposes one ordered `Stream<ModemEvent>` of sealed subclasses. The order across event kinds is part of the contract, and a host can switch exhaustively on one subscription.
2. **Sealed send answer instead of `SendResult` enum.** `SendAnswer` is a sealed hierarchy, and `SendTooLarge` carries the size and maximum room. Dart has no method overloads, and the sealed answer makes failure detail explicit.
3. **Tags are `int`, not a `HostTag` wrapper.** The host chooses them; the modem only compares them. The C# struct adds no behaviour in Dart.
4. **Link addresses keep the C# CRC-32 key, with key-only addresses as values.** `LinkAddress.key` and `LinkAddress.fromKey` match C# `Key` and `FromKey`; `isKeyOnly` and the equality rule match too. Instead of separate `FromKey`/`ForKey` integer fields, events carry `LinkAddress` values that may be key-only. `from` and `forAddress` are nullable because a plain KISS modem knows neither address; their addressing is `Addressing.unknown`.
5. **`cancelTag` and `cancelAddress` instead of overloaded `Cancel`.** Dart has no method overloading.
6. **`LinkStateEvent` carries the C# adaptive fields as nullable optionals.** `burstRoom`, `pathState`, `replyWaitTypical` and `replyWaitUpper` are present and null when a modem does not give them. It also adds `LinkKnowledge.configured` for fixed plain modems.
7. **`TransmittedEvent` carries reply waits as nullable optionals.** `replyWaitTypical` and `replyWaitUpper` are present and null when a modem does not give them. Time is a `Duration` on the modem clock rather than sample-clock seconds.
8. **Send has no `format` override yet.** C# `Station.Send` takes an optional format number; the Dart interface does not expose it yet.
9. **No `OverheardEvent` in C# yet.** It is proposed upstream (design entry 20) and included here because the event list asks for it.
10. **`DropReason` adds `forgotten` and `linkClosed`.** The host interface document lists a forgotten link as a drop reason, and a modem or byte link closing must still end each accepted datagram in exactly one outcome. C# has `Cancelled`, `Expired` and `NoLongerFits`.
11. **`ReceivedEvent` and `OverheardEvent` carry `qualityDb` and `from` as nullable.** Plain modems have neither; an adaptive modem fills both, with `from` key-capable. C# requires a key and a quality figure.
12. **`ModemSentEvent` carries an optional address.** C# has kind and format; the host interface document says station as well, so an adaptive modem can say which address a report was for. All six C# `ModemSentKind` values are present.
13. **`ReceivingEvent` and `BurstFinishedEvent` are present with a capability flag.** They mirror the C# bracket and carry `Duration` instead of sample seconds; `ModemCapabilities.receivingBracket` says whether a modem raises them. Other C# audio-layer events (`IdentificationDue`, transmit requests, trace) are not in this package because it defines the host-level interface and a fake, not the adaptive waveform pipeline.
14. **`Modem.close()` is added.** C# `Station` has no close call; Dart closes by ending queued datagrams with `linkClosed` and closing the event stream.
15. **Capabilities are a host-side statement with optional fields.** C# has an on-air capability word on identification bursts; this package adds the provisional `ModemCapabilities` object whose fields default false so adding one is not breaking.
16. **`OccupancyEvent` corresponds to C# `ChannelOccupancyReported`.** The three-way split is kept.
17. **`SetIdentity` returns an `IdentityResult` enum** with the same accepted, invalid and different meanings as C# `IdentityResult`. As documented, identity is checked before size or queue in `send`.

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
