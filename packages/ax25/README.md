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
  `Ax25Frame.isExpeditedResponse`: a response frame of type RR, RNR, REJ, SREJ,
  UA or DM. `Ax25Frame.isPreviousVersion`: the pre-v2.0 C-bit patterns 00 or
  11 (section 6.1.2).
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
  frame), a unique tag and `SendPriority.expedited` when
  `frame.isExpeditedResponse` is true, otherwise `SendPriority.ordinary`.
- `Ax25Link` is the per-link object for the session/listener layer to wrap.
  It exposes `connect`, `disconnect`, `sendData`, `sendUnitData`, `flowOff`,
  `flowOn`, `state`, `context`, `signals`, `mdlSignals` and `postEvent`.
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
  path to T1 (or TM201 for XID).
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
  On `Transmitted` the timer is recomputed from that burst's own
  `replyWaitUpper` and the back rate; a later link state cannot shorten a
  per-burst timer. The link is retuned after the connect transition from the
  newest link state.
- A plain modem (the KISS shim or any fixed LinkState with no adaptive
  capability) keeps the configured `t1` and `k`. The C# daemon's
  `KissTcpServer` has no LinkTuner path; the KISS host owns T1 and K, so the
  Dart shim behaves like a conventional stack with the configured values.
- T1 is held while `ChannelBusyEvent` says the channel is busy (when the
  `channelBusy` capability is true) and through `ReceivingEvent` to
  `BurstFinishedEvent` (when `receivingBracket` is true). T2 is not held: it
  is the backstop for the delayed acknowledgement. When `BurstFinishedEvent`
  arrives, any running T2 is cancelled and `LM_SEIZE_confirm` is posted so
  the acknowledgement goes at once; this matches packet.net's
  `OnAdvisorBurstFinished`.
- One un-Transmitted frame is allowed in the modem per link at a time; the
  next queued I frame is handed over when `Transmitted` or `Dropped` arrives.
  This keeps an expedited response from overtaking an earlier I frame that
  still carries an older N(R).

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
`test/traces`.
