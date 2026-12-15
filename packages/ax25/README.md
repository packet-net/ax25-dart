# ax25

AX.25 version 2.2 codec and SDL-driven link layer in pure Dart.

## Layout

`package:ax25/ax25.dart` exports everything.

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

Frames are KISS-form bytes: no opening or closing flags and no FCS.

## Link layer

The link layer walks the generated `ax25sdl` Dart tables for the data link,
management data link and link multiplexer machines. Actions, guards and events
come from the tables' closed enums; the dispatcher and guard evaluator switch
exhaustively over them.

- `Ax25Host` owns one `Modem`, calls `setIdentity(identity)` once at
  construction, subscribes to its single event stream and creates lower-level
  `Ax25Link` objects with `addLink`. It maps each frame's next hop and source
  to `LinkAddress.fromAscii(callsign)` and sends with protocol 0 (whole AX.25
  frame), a unique tag and `SendPriority.expedited` when the frame type is
  RR, RNR, REJ, SREJ, UA or DM (`Ax25Frame.isExpedited`, regardless of the
  command bit), otherwise `SendPriority.ordinary`. Frames are handed to the
  modem freely, with no per-link one-frame pacing. As pdn-soundmodem's
  `OfdmFmFramePort` does, an expedited frame is sent as ordinary while any
  ordinary frame to the same station is still outstanding, and an ordinary
  count is released on `Transmitted`, `Dropped` or refusal. The outstanding
  entry is registered before `modem.send`, so a synchronous `DroppedEvent` is
  not lost. A second copy of a frame whose first copy is still outstanding is
  not handed to the modem again; it shares the original completion, as
  pdn-soundmodem's `OfdmFmAx25Transport.Submit` does.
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
  arrives for the frame that should start it, not when the frame is queued.
  A frame refused by `send` or ended in `Dropped` leaves the tables' retry
  path to T1 (or TM201 for XID). While a frame is in flight (waiting for
  `Transmitted` or `Dropped`) T1 is held under the same `4 * T1V` hold
  ceiling as a busy channel; when the ceiling passes, T1 is armed, so a
  modem that never reports the frame cannot freeze the link's timers. Once a
  hold episode has been overridden, a new T1 is armed at once and runs
  unheld, so a busy level stuck forever still reaches N2. If the ceiling
  armed T1 for a frame still in flight, a later `Transmitted` re-arms T1 for
  a full T1V from TX-complete.
- `LinkTuner` is a port of packet-net/pdn-soundmodem's
  `OfdmFmStation/LinkTuner.cs` at commit
  `fa5e5ac748a0b25c5f32ff94960c2635472d5623`, with `ReplyWait.PeerDecodeFactor`
  from M0LTE/M0LTE.OfdmFm at commit
  `ad06f37ba60d3aab3447dbb27c3dff8dcdcab0e4`. Until the link is located, both
  rates are known and `replyWaitUpper` is positive, K is 1 and T1 is 30 s.
  Otherwise `K = clamp(burstRoom / (256 + 17 + 2), 1, 32)` and clamped to
  `modulus - 1`, and
  `T1 = replyWaitUpper + fullBurst + 1.5 * fullBurst`, where
  `fullBurst = max(2.5 s, ((256 + 17 + 2) * 8 / backRate) + 0.5 s)`.
  An adaptive link starts with that first-contact tuning in its constructor,
  before any `LinkStateEvent` and with an empty modem snapshot. On
  `Transmitted` the timer is recomputed from that burst's own
  `replyWaitUpper` and the back rate; a later link state cannot shorten a
  per-burst timer. The link is retuned once the connect dispatch has finished
  and the state is `Connected`, after the table's connect-time writes, from
  the newest link state (first contact when none has arrived).
- A plain modem (the KISS shim or any fixed configured link with no adaptive
  capability) behaves like a conventional stack: the configured `t1` is the
  initial SRT/T1V seed (`SRT = t1/2`, `T1V = 2*SRT`) and the tables' SRT
  smoothing and retry backoff run normally. `LinkTuner` does not apply to it;
  a later fixed `LinkStateEvent` does not reset the tuned values.
- T1, T3 and TM201 are held while the channel is busy (`ChannelBusyEvent`,
  when the `channelBusy` capability is true) or while any receive bracket is
  open (`ReceivingEvent` to `BurstFinishedEvent`, when `receivingBracket` is
  true), on every link and for brackets from any station, as packet.net's
  `Ax25Listener.LinkHolds` does. A busy-or-in-flight hold episode is capped
  at `4 * T1V` from its first hold; past that the timers run until nothing
  wants holding, so a busy level that never clears still reaches N2. Each
  bracket has a deadline of the burst's stated end plus 15 s (`DecodeLimit`
  from pdn-soundmodem's `OfdmFmAx25Transport`); the latest deadline bounds all
  open brackets, which are dropped with their holds when it passes. The close
  contract is exactly one `BurstFinishedEvent` per `ReceivingEvent`, in order
  per sender, so bound-dropped slots stay in the open list until their own
  late close consumes the stale entry (ignored by sequence) rather than
  closing a newer bracket early; the next close matches the newer bracket.
  T2 is never held or paused by a busy hold, a bracket or `suspendAll`, and
  still fires while the channel is busy. When a real bracket close arrives,
  any running T2 is cancelled and `LM_SEIZE_confirm` is posted for every link
  so the acknowledgement goes at once; this matches packet.net's
  `OnAdvisorBurstFinished`. An unmatched or stale `BurstFinishedEvent` returns
  without flushing T2, matching C# `OfdmFmAx25Transport.OnBurstFinished`'s
  early returns.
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

The link tests run on `FakeClock` with paired `FakeModem`s and replay the
`ax25sdl` golden traces copied from the `dart-backend` branch under
`test/traces`. The package pins `ax25sdl` to main commit
`8453fcad5f174ea2e53b71e788c70b87a216181a`. Golden-trace steps must provide
`pf` and the applicable `nr`/`ns` fields; omitting one is an error, not a
default. The trace runtime seeds `modulo` and `version_2_2` independently.
