# ax25

AX.25 version 2.2 codec and SDL-driven link layer in pure Dart, over the modem-neutral host interface in `modem_host`. The host interface replaces KISS; KISS is a backwards-compatibility shim behind it and the only backend for now.

## Layout

`package:ax25/ax25.dart` exports the codec, link layer, sessions and tuning policy interface. The opt-in OFDM-FM tuning policy is in `package:ax25/ofdm_fm_tuning.dart` and is not exported by `package:ax25/ax25.dart`.

The codec covers callsigns and SSIDs, destination and source addresses,
digipeater paths, every frame type in modulo 8 and modulo 128, PID values,
XID parameter fields, the next-hop lookup, reply paths and the
expedited-response predicate.

- `Callsign`: upper-case A-Z and 0-9 base of one to six characters plus SSID
  0 to 15. `Callsign.parse` and `Callsign.tryParse` read canonical text `BASE`
  or `BASE-SSID` (SSID 0 is written `BASE`, not `BASE-0`, and leading zeros
  like `BASE-05` are rejected so accepted text round-trips through
  `toString`).
- `Ax25Address`: a destination or source address slot with its command/response
  C bit and reserved R bits (default 3, binary 11, for new frames; received
  values are preserved on re-encode). `Ax25Digipeater`: a repeater slot with
  its has-been-repeated H bit and reserved R bits.
- `Ax25Frame`: sealed base with `InformationFrame`, `SupervisoryFrame` and
  `UnnumberedFrame`. `Ax25Frame.i`, `.rr`, `.rnr`, `.rej`, `.srej`, `.sabm`,
  `.sabme`, `.disc`, `.dm`, `.ua`, `.frmr`, `.ui`, `.xid` and `.test` build
  frames. `encodeFrame` and `decodeFrame` are the codec;
  `decodeFrame(bytes, extended: true)` decodes modulo 128. FRMR carries 3
  information octets in modulo 8 and 5 in modulo 128.
- `Ax25Frame.nextHop`: the destination, or the first digipeater whose H bit is
  clear. `Ax25Frame.reversePath` and `Ax25Frame.reverseDigipeaters`: the
  digipeater path for a reply, reversed with the H bits cleared.
  `Ax25Frame.isExpedited`: type RR, RNR, REJ, SREJ, UA or DM regardless of
  the command/response bit, matching pdn-soundmodem's `Ax25Header.IsExpedited`.
  `Ax25Frame.isExpeditedResponse`: the subset that is also a response frame
  (response C bits). `Ax25Frame.isPreviousVersion`: the pre-v2.0 C-bit
  patterns 00 or 11 (section 6.1.2).
- `Ax25Pid`: the section 3.4 PID constants and `name`.
- `encodeXid` and `decodeXid`: XID parameter fields per section 4.3.3.7, with
  `XidParameters`, `ClassesOfProcedures`, `HdlcOptionalFunctions`, `RejectMode`,
  `XidInvalidParameter` and `XidParameterError`. `RejectMode.selectiveRejectReject`
  represents both REJ and SREJ bits set. Decode validates fixed always-1/always-0
  bits and illegal combinations per parameter; a bad PV is returned as an
  `XidInvalidParameter` entry with its PI and raw PV bytes and no interpreted
  value, and every decoded parameter's raw PV bytes are kept in
  `XidParameters.rawParameters`. Bytes after the Group Length parameter field
  are an error.

Frame encoding uses the KISS byte form: no opening or closing flags and no FCS.

## Link layer

The link layer runs over the modem-neutral host interface. It walks the
generated `ax25sdl` Dart tables for the data link, management data link and
link multiplexer machines. Actions, guards and events come from the tables'
closed enums; the dispatcher and guard evaluator switch exhaustively over
them.

- `Ax25Host` owns one `Modem`, calls `setIdentity(identity)` once at
  construction, subscribes to its single event stream and creates lower-level
  `Ax25Link` objects with `addLink`. Optional `localCallsigns` add other
  destination callsigns the host answers transiently, optional
  `onInboundFrame` sees every decoded inbound frame before routing so a
  higher layer can add a link synchronously for a first SABM/SABME or observe
  UI frames, `onModemError` receives modem event stream errors without ending
  the host, and `onModemClosed` runs when the modem event stream ends.
  `Ax25LinkOptions.copyWith` replaces named link options. It maps each frame's next hop and source
  to `LinkAddress.fromAscii(callsign)` and sends with protocol 0 (whole AX.25
  frame), a unique tag and `SendPriority.expedited` when the frame type is
  RR, RNR, REJ, SREJ, UA or DM (`Ax25Frame.isExpedited`, regardless of the
  command bit), otherwise `SendPriority.ordinary`. Frames are handed to the
  modem freely, with no per-link one-frame pacing. These are host-interface
  behaviours gated only by the modem's capability statement: an expedited
  frame is downgraded to ordinary while any ordinary frame to the same
  station is still outstanding, and an ordinary count is released on
  `Transmitted`, `Dropped` or refusal. The outstanding entry is registered
  before `modem.send`, so a synchronous `DroppedEvent` is not lost. A second
  copy of a frame whose first copy is still outstanding is not handed to the
  modem again; it shares the original completion.
- `Ax25Link` is the per-link object for the session/listener layer to wrap.
  It exposes `connect({bool? extended, List<Callsign>? digipeaters})`,
  `disconnect`, `sendData`, `sendUnitData` (both with an optional per-call
  `digipeaters` override), `flowOff`, `flowOn`, `state`, `context`, `signals`,
  `mdlSignals` and `postEvent`. The digipeater path given at connect (or set
  on the context) is carried by outbound SABM/SABME and I/UI frames; replies
  to a digipeated frame use the reversed inbound path, as packet.net's
  `ActionDispatcher.ReversedTriggerPath` and `FrameSpecExtensions` do. A
  responder accepting an inbound SABM/SABME sets its link path to that
  frame's reverse path, so later queued I frames and T1/T3-started enquiries
  travel back the same way.
- Table dispatch selects the unique matching transition. An input with no
  candidate transition in the current state is discarded, recorded with
  `transitionId` `unhandled`, and reported through `SdlHooks.onUnhandledEvent`
  (also exposed as `Ax25Link.onUnhandledEvent`), matching the TS runtime's
  session driver. Only candidates with no guard match, or more than one
  matching transition, throw the typed `SdlTableException`. Subroutine lookup
  errors (unknown name, no matching path, ambiguous path) remain typed errors.
- Inbound frames route by decoded AX.25 destination/source callsigns. XID
  commands and responses go to the management data link, which drives the
  XID parameter negotiation tables and applies the agreed parameters. FRMR
  goes to the management data link while it is negotiating, otherwise to the
  data link. A peer with no added link gets a transient Disconnected link with
  `acceptIncoming: false`, so an unknown SABM or SABME draws DM.
- Saves are held in arrival order and consumed on entering the first state
  that does not save them, including chained replays.
- `LinkMultiplexer` walks the link multiplexer table pages and subroutines.
  It serialises client frames through a physical-layer callback; because the
  modem owns channel access, PH-SEIZE Request is granted immediately.

### Timers, window and host advice

- Every timer runs on the injected `Clock`. T1 starts when `Transmitted`
  arrives for the frame that should start it, not when the frame is queued;
  the reported time is exact only when the modem's `exactTransmitted`
  capability is true, and is the transport write time otherwise. A frame
  refused by `send` or ended in `Dropped` leaves the tables' retry path to T1
  (or TM201 for XID). While a frame is in flight (waiting for
  `Transmitted` or `Dropped`) T1 is held under the same `4 * T1V` hold
  ceiling as a busy channel; when the ceiling passes, T1 is armed, so a
  modem that never reports the frame cannot freeze the link's timers. Once a
  hold episode has been overridden, a new T1 is armed at once and runs
  unheld, so a busy level stuck forever still reaches N2. If the ceiling
  armed T1 for a frame still in flight, a later `Transmitted` re-arms T1 for
  a full T1V from TX-complete.
- Link tuning is opt-in. With no tuning policy selected, every modem, adaptive
  or not, behaves conventionally: the configured `t1` is the initial SRT/T1V
  seed (`SRT = t1/2`, `T1V = 2*SRT`) and the tables' own SRT smoothing and
  retry backoff run. `LinkTuningPolicy` (exported by `package:ax25/ax25.dart`)
  receives the link-state facts the host interface gives (the `LinkStateEvent`
  fields and, when `exactTransmitted` is true, the `TransmittedEvent` airtime
  and reply waits) and returns a K and/or T1 update or nothing. Select a
  policy through `Ax25LinkOptions.tuningPolicy` or the matching `Ax25Station`
  options. A modem that reports the `adaptive` capability still gets the
  conventional default unless the app selects a policy. A link-state report
  with `LinkKnowledge.configured` restores the configured K and T1 and stops
  policy tuning for that link.
- The OFDM-FM arithmetic is one opt-in policy, `OfdmFmLinkTuning` in
  `package:ax25/ofdm_fm_tuning.dart`, not exported by
  `package:ax25/ax25.dart`. It is a port of packet-net/pdn-soundmodem's
  `OfdmFmStation/LinkTuner.cs` at commit
  `fa5e5ac748a0b25c5f32ff94960c2635472d5623`, with `ReplyWait.PeerDecodeFactor`
  from M0LTE/M0LTE.OfdmFm at commit
  `ad06f37ba60d3aab3447dbb27c3dff8dcdcab0e4`. Until the link is located, both
  rates are known and `replyWaitUpper` is positive, K is 1 and T1 is 30 s.
  Otherwise `K = clamp(burstRoom / (256 + 17 + 2), 1, 32)` and clamped to
  `modulus - 1`, and
  `T1 = replyWaitUpper + fullBurst + 1.5 * fullBurst`, where
  `fullBurst = max(2.5 s, ((256 + 17 + 2) * 8 / backRate) + 0.5 s)`.
  It starts with first-contact tuning before any `LinkStateEvent` and with an
  empty modem snapshot. On `Transmitted` the timer is recomputed from that
  burst's own `replyWaitUpper` and the back rate; a later link state cannot
  shorten a per-burst timer. The link is retuned once the connect dispatch
  has finished and the state is `Connected`, after the table's connect-time
  writes, from the newest link state (first contact when none has arrived).
- Host-interface timer holds: T1, T3 and TM201 are held while the channel is
  busy (`ChannelBusyEvent`, when the `channelBusy` capability is true) or
  while any receive bracket is open (`ReceivingEvent` to `BurstFinishedEvent`,
  when `receivingBracket` is true), on every link and for brackets from any
  station. A busy-or-in-flight hold episode is capped at `4 * T1V` from its
  first hold; past that the timers run until nothing wants holding, so a busy
  level that never clears still reaches N2. Each bracket has a deadline of the
  burst's stated end plus 15 s; the latest deadline bounds all open brackets,
  which are dropped with their holds when it passes. The close contract is
  exactly one `BurstFinishedEvent` per `ReceivingEvent`, in order per sender,
  so bound-dropped slots stay in the open list until their own late close
  consumes the stale entry (ignored by sequence) rather than closing a newer
  bracket early; the next close matches the newer bracket. T2 is never held or
  paused by a busy hold, a bracket or `suspendAll`, and still fires while the
  channel is busy. When a real bracket close arrives, any running T2 is
  cancelled and `LM_SEIZE_confirm` is posted for every link so the
  acknowledgement goes at once. An unmatched or stale `BurstFinishedEvent`
  returns without flushing T2.
- The I-frame queue is a FIFO for new data. Old retransmissions re-enter at
  the head in their own order (after any old entries already queued and ahead
  of fresh data), and a fresh frame pushed back after popping (peer busy or
  window full) returns at the head of the fresh entries, per the golden-trace
  queue policy.

### Table quirks and known faults

`Ax25SessionQuirks.defaults` ports the TypeScript runtime's default profile
for confirmed table defects; `Ax25SessionQuirks.strictlyFaithful` runs the
tables as drawn. The default profile corrects `AX.25` issues 9, 13, 41, 42, 43,
44, 45, 48, 50 and 114, and ignores SREJ commands. The upstream strict-xfail
golden traces for issues 43, 44, 45 and 48 pass under the default profile and
stay failing under the strictly faithful profile. The timer-recovery drain
decrement (issue 47) is already corrected in the current Dart tables.

The segmenter/reassembler is not implemented in this package yet; the
`segmentFirstCarriesL3Pid` quirk field is the hook for it.

Packet.net and ax25-ts both bind the `version_2_2` guard directly to their
modulo-128 flag (`IsExtended`/`isExtended`), and their XID negotiation assigns
that flag from the agreed modulo. The Dart runtime keeps `context.version22`
for the guard and keeps it equal to `context.isExtended` on every production
path: the Set Version 2.0/2.2 boxes, Set Extended/Normal and modulo verbs set
both, and MDL negotiation preparation/copy sets both from the link's modulus.
The golden-trace harness seeds `modulo` and `version_2_2` independently to
match the ax25sdl reference interpreter, which lets the mod-8 SREJ traces run
at modulo 8 with SREJ enabled. There is no packet.net/ax25-ts difference to
decide.

## Sessions and listening

`Ax25Station` owns one `Modem` and one or more callsigns. The first callsign
is the modem identity; additional callsigns are other local addresses. It
wraps `Ax25Host` and adds connected sessions, a listener and UI frames. All
timers, retries and link tuning still come from the link layer.

```dart
final station = Ax25Station(
  modem,
  callsign: Callsign.parse('M0LTE'),
  callsigns: [Callsign.parse('M0LTE-1')],
  clock: clock,
);

final first = station.listen(callsigns: [Callsign.parse('M0LTE')]);
final second = station.listen(callsigns: [Callsign.parse('M0LTE-1')]);
first.listen((session) {
  // Same Ax25Session shape as connect().
});
second.listen((session) {
  // Both subscriptions receive every accepted session.
});
station.listen(); // adds every remaining station callsign

final session = await station.connect(
  Callsign.parse('GB7CIP'),
  via: [Callsign.parse('DIGI1')],
);
session.data.listen((chunk) { /* Uint8List */ });
await session.write(bytes);
await session.disconnect();
final reason = await session.done;
```

- `connect(to, {from, via, extended})` returns a `Future<Ax25Session>`.
  `from` defaults to the identity callsign and must belong to the station.
  `via` is the digipeater path. The initial modulo is 8 unless
  `extended: true` asks for modulo 128. Failures throw one of the sealed
  `Ax25ConnectException` subclasses: `Ax25ConnectRefused` (peer sent DM),
  `Ax25ConnectTimedOut` (N2 retry limit reached) or `Ax25ConnectClosed`
  (station or modem closed before the UA). Each `message` is one terse line.
- `listen({callsigns})` starts accepting inbound SABM/SABME on those
  callsigns (all station callsigns when omitted) and returns the `incoming`
  broadcast stream of accepted sessions. Calling it again for other callsigns
  adds them to the listening set; every subscriber sees every accepted
  session, and sessions accepted before a subscription are not kept.
  `stopListening({callsigns})` stops new accepts; existing sessions continue.
  A station callsign that is not listening draws DM through the link layer's
  transient non-accepting Disconnected link, exactly as a non-listening
  `Ax25Host`.
- `Ax25Session` exposes `local` and `remote` callsigns, a single-subscription
  `data` stream (buffered until listened; one chunk per received I-frame),
  `write(bytes, {pid})`, `disconnect()` and `done`. Pausing the `data`
  subscription sends flow-off through the link layer (the peer sees RNR) and
  resuming sends flow-on; frames already in flight while paused are buffered.
  `write` splits bytes into chunks of at most the link's current N1 and posts
  them to the link's I-frame queue; its future completes when the chunks are
  queued, not when the peer acknowledges them. It does not reassemble across
  N1 boundaries. `done` completes with an `Ax25CloseReason`:
  `localDisconnect`, `remoteDisconnect`, `timeout`, `reset` or `linkClosed`.
  `disconnect()` asks the peer to disconnect and waits for `done`.
- `sendUi(to, info, {from, pid, via})` sends a connectionless UI command
  through the same link layer path, with or without a connected session,
  carrying `via` on both paths. Every received UI command the modem delivers
  is emitted on the station's `ui` broadcast stream as an `Ax25UiFrame`
  (`source`, `destination`, `pid`, `info`, `via`), including beacons and
  unproto traffic addressed elsewhere; UI responses are not emitted, and
  frames heard before a listener subscribes are not kept.
- `station.errors` is a broadcast stream of errors raised by the modem's
  event stream. An event error is reported there and does not close the
  station; only the modem event stream ending does.
- `station.close()` ends active sessions with `linkClosed`, fails a pending
  connect with `Ax25ConnectClosed`, closes the station's streams and closes
  the modem. Closing the modem under a station does the same for sessions
  without closing the modem again.

## Errors

Decoding rejects malformed input with `Ax25DecodeException`, carrying an
`Ax25DecodeError` reason and an optional octet offset. No range or type error
escapes the decoder. Callsign octets with bit 0 set, an information field on
an S frame or on a U frame that carries none (SABM, SABME, DISC, DM, UA), and
bytes after the XID Group Length field are rejected.

## XID octet order

Multi-octet XID fields are encoded and decoded high-order octet first, as
section 3.8 says ("high-order octet first") and as the Group Length rule in
section 4.3.3.7 requires for GL. Section 3.8 also contains a contradictory
parenthetical "(little endian)", and Figure 4.6 prints its worked-example
bit-field PVs in the opposite order; the working group has not yet resolved
which reading implementations should follow. This package follows the
high-order-first wording and accepts the LinBPQ captured XID frame in the
tests byte-exactly; a Dire Wolf low-order-first PV is reported as an invalid
parameter with its raw bytes preserved.

## Tests

From the repository root:

```
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
```

Then in `packages/ax25`:

```
dart test
```

The session tests also run two stations over paired `FakeModem`s and over a
pair of `KissModem`s wired back to back through a fake TNC byte link, all on
`FakeClock`.

The interop test is tagged `interop` and is skipped by default through
`packages/ax25/dart_test.yaml`. It dials a KISS TCP server carrying a real
AX.25 stack, connects, waits for data, writes `INFO\r`, expects a reply and
disconnects. Run it with:

```
AX25_INTEROP_HOST=127.0.0.1 \
AX25_INTEROP_PORT=8100 \
AX25_INTEROP_CALLSIGN=M0LTE \
AX25_INTEROP_PEER=PN0TST \
dart test --run-skipped -t interop
```

The defaults are those values. It was run against a LinBPQ 6.0.25.41
container (`m0lte/linbpq:latest`) with a KISS-TCP port config:

```
SIMPLE=1
NODECALL=PN0TST
NODEALIAS=PNTST
LOCATOR=IO91WL
CTEXT:
PN0TST interop node
***
PORT
 ID=KISS
 TYPE=ASYNC
 PROTOCOL=KISS
 TCPPORT=8100
 CHANNEL=A
 SPEED=1200
 FRACK=3000
 RESPTIME=200
 RETRIES=5
 MAXFRAME=4
 PACLEN=256
 QUALITY=192
ENDPORT
```

Run the container with that `bpq32.cfg` in `/data` and publish port 8100.
The stack sends its CTEXT banner on connect and answers `INFO` with node
data; disconnect completes with `Ax25CloseReason.localDisconnect` when the
stack acknowledges DISC.

The link tests run on `FakeClock` with paired `FakeModem`s and replay the
`ax25sdl` golden traces copied from the `dart-backend` branch under
`test/traces`. Until `ax25sdl` 0.1.0 is on pub.dev, the repository root
`pubspec.yaml` overrides the `ax25sdl` dependency to main commit
`8453fcad5f174ea2e53b71e788c70b87a216181a`; the override is dropped once the
package is published (see the repository README, "Releasing"). Golden-trace
steps must provide `pf` and the applicable `nr`/`ns` fields; omitting one is
an error, not a default. The trace runtime seeds `modulo` and `version_2_2`
independently.

## License

[BSD-2-Clause](LICENSE).
