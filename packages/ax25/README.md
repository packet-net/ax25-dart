# ax25

AX.25 version 2.2 codec in pure Dart. It covers callsigns and SSIDs, destination and source addresses, digipeater paths, every frame type in modulo 8 and modulo 128, PID values, XID parameter fields, the next-hop lookup, reply paths and the expedited-response predicate.

## Layout

`package:ax25/ax25.dart` exports everything.

- `Callsign`: upper-case A-Z and 0-9 base of one to six characters plus SSID 0 to 15. `Callsign.parse` and `Callsign.tryParse` read canonical text `BASE` or `BASE-SSID` (SSID 0 is written `BASE`, not `BASE-0`, and leading zeros like `BASE-05` are rejected so accepted text round-trips through `toString`).
- `Ax25Address`: a destination or source address slot with its command/response C bit and reserved R bits (default 3, binary 11, for new frames; received values are preserved on re-encode). `Ax25Digipeater`: a repeater slot with its has-been-repeated H bit and reserved R bits.
- `Ax25Frame`: sealed base with `InformationFrame`, `SupervisoryFrame` and `UnnumberedFrame`. `Ax25Frame.i`, `.rr`, `.rnr`, `.rej`, `.srej`, `.sabm`, `.sabme`, `.disc`, `.dm`, `.ua`, `.frmr`, `.ui`, `.xid` and `.test` build frames. `encodeFrame` and `decodeFrame` are the codec; `decodeFrame(bytes, extended: true)` decodes modulo 128. FRMR carries 3 information octets in modulo 8 and 5 in modulo 128.
- `Ax25Frame.nextHop`: the destination, or the first digipeater whose H bit is clear. `Ax25Frame.reversePath` and `Ax25Frame.reverseDigipeaters`: the digipeater path for a reply, reversed with the H bits cleared. `Ax25Frame.isExpeditedResponse`: a response frame of type RR, RNR, REJ, SREJ, UA or DM. `Ax25Frame.isPreviousVersion`: the pre-v2.0 C-bit patterns 00 or 11 (section 6.1.2).
- `Ax25Pid`: the section 3.4 PID constants and `name`.
- `encodeXid` and `decodeXid`: XID parameter fields per section 4.3.3.7, with `XidParameters`, `ClassesOfProcedures`, `HdlcOptionalFunctions`, `RejectMode`, `XidInvalidParameter` and `XidParameterError`. `RejectMode.selectiveRejectReject` represents both REJ and SREJ bits set. Decode validates fixed always-1/always-0 bits and illegal combinations per parameter; a bad PV is returned as an `XidInvalidParameter` entry with its PI and raw PV bytes and no interpreted value, and every decoded parameter's raw PV bytes are kept in `XidParameters.rawParameters`. Bytes after the Group Length parameter field are an error.

Frames are KISS-form bytes: no opening or closing flags and no FCS.

## Errors

Decoding rejects malformed input with `Ax25DecodeException`, carrying an `Ax25DecodeError` reason and an optional octet offset. No range or type error escapes the decoder. Callsign octets with bit 0 set, an information field on an S frame or on a U frame that carries none (SABM, SABME, DISC, DM, UA), and bytes after the XID Group Length field are rejected.

## XID octet order

Multi-octet XID fields are encoded and decoded high-order octet first, as section 3.8 says ("high-order octet first") and as the Group Length rule in section 4.3.3.7 requires for GL. Section 3.8 also contains a contradictory parenthetical "(little endian)", and Figure 4.6 prints its worked-example bit-field PVs in the opposite order; the working group has not yet resolved which reading implementations should follow. This package follows the high-order-first wording and accepts the LinBPQ captured XID frame in the tests byte-exactly; a Dire Wolf low-order-first PV is reported as an invalid parameter with its raw bytes preserved.
