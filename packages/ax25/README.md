# ax25

AX.25 version 2.2 codec in pure Dart. It covers callsigns and SSIDs, destination and source addresses, digipeater paths, every frame type in modulo 8 and modulo 128, PID values, XID parameter fields, the next-hop lookup and the expedited-response predicate.

## Layout

`package:ax25/ax25.dart` exports everything.

- `Callsign`: upper-case A-Z and 0-9 base of one to six characters plus SSID 0 to 15. `Callsign.parse` and `Callsign.tryParse` read `BASE` or `BASE-SSID`.
- `Ax25Address`: a destination or source address slot with its command/response C bit. `Ax25Digipeater`: a repeater slot with its has-been-repeated H bit.
- `Ax25Frame`: sealed base with `InformationFrame`, `SupervisoryFrame` and `UnnumberedFrame`. `Ax25Frame.i`, `.rr`, `.rnr`, `.rej`, `.srej`, `.sabm`, `.sabme`, `.disc`, `.dm`, `.ua`, `.frmr`, `.ui`, `.xid` and `.test` build frames. `encodeFrame` and `decodeFrame` are the codec; `decodeFrame(bytes, extended: true)` decodes modulo 128.
- `Ax25Frame.nextHop`: the destination, or the first digipeater whose H bit is clear. `Ax25Frame.isExpeditedResponse`: a response frame of type RR, RNR, REJ, SREJ, UA or DM.
- `Ax25Pid`: the section 3.4 PID constants and `name`.
- `encodeXid` and `decodeXid`: XID parameter fields per section 4.3.3.7, with `XidParameters`, `ClassesOfProcedures`, `HdlcOptionalFunctions` and `RejectMode`.

Frames are KISS-form bytes: no opening or closing flags and no FCS.

## Errors

Decoding rejects malformed input with `Ax25DecodeException`, carrying an `Ax25DecodeError` reason and an optional octet offset. No range or type error escapes the decoder.

## XID octet order

Multi-octet XID fields are encoded and decoded high-order octet first, as section 3.8 says ("high-order octet first") and as the Group Length rule in section 4.3.3.7 requires for GL. Section 3.8 also contains a contradictory parenthetical "(little endian)", and Figure 4.6 prints its worked-example bit-field PVs in the opposite order; the working group has not yet resolved which reading implementations should follow. This package follows the high-order-first wording and accepts the LinBPQ captured XID frame in the tests.
