# ax25_ble

Bluetooth LE byte links for KISS modems on Android and iOS. Both links implement `ByteLink` from `package:modem_host/modem_host.dart`, so a `KissModem` runs over them unchanged.

## Links

- `TdBl1ByteLink`: a TIDRADIO TD-BL-1 BLE-to-UART adapter. Scans for the advertised name `TIDRADIO KIT`, checks the dongle's serial baud rate on connect, changes it and resets the dongle when needed, then exposes the radio's byte stream.
- `KissBleByteLink`: the generic KISS-over-BLE service used by Mobilinkd TNC3/TNC4 and other radios. Scans by service UUID, subscribes to incoming KISS bytes and writes outgoing bytes to the TX characteristic.

```dart
import 'package:ax25_ble/ax25_ble.dart';
import 'package:modem_host/modem_host.dart';

final link = await TdBl1ByteLink.connect(UniversalBleCentral());
final modem = KissModem(link: link);
```

`KissBleByteLink.connect(UniversalBleCentral())` has the same shape. Both links take an optional `Clock` (default `SystemClock`), `scanTimeout`, `connectTimeout` and `preferredMtu` (default 517). Tests pass `FakeClock` from `modem_host`.

## Plugin choice and licence evidence

Checked from the downloaded pub.dev archives and pub.dev API on 2026-12-15:

- **Chosen: `universal_ble` 3.5.0.** Its `LICENSE` in `https://pub.dev/api/archives/universal_ble-3.5.0.tar.gz` is the BSD 3-Clause License, "Copyright (c) 2024, Navideck Labs", with no commercial-use restriction. The pubspec lists Android and iOS (plus Linux, macOS, web and Windows), and 3.5.0 was published 2026-12-15. Its README states it is free for commercial or personal use under BSD 3-Clause.
- **Rejected: `flutter_blue_plus` 2.3.17.** Its `LICENSE` in `https://pub.dev/api/archives/flutter_blue_plus-2.3.17.tar.gz` is the "FlutterBluePlus License Version 1.6", which says "For for-profit use and by for-profit organizations, a commercial license is required." That is not a permissive licence. Releases up to 1.36.8 were BSD-3; releases from 2.0.0 onward use this licence (the archive also carries `LICENSE.md` explaining the split).
- **Alternative: `flutter_reactive_ble` 5.6.0.** Its `LICENSE` in `https://pub.dev/api/archives/flutter_reactive_ble-5.6.0.tar.gz` is a BSD licence, "Copyright Signify Holding", with no commercial restriction. It supports Android and iOS and was published 2026-09-23. It passes the licence and maintenance checks; `universal_ble` was chosen because its latest release is more recent and it exposes MTU negotiation and connection-change streams directly.

The plugin sits behind `BleBackend` and `BlePeripheral` in `lib/src/ble_backend.dart`: scan, connect, service discovery, write with or without response, notification subscribe and unsubscribe, MTU request, and disconnect events. `UniversalBleCentral` in `lib/src/universal_ble_central.dart` is the only code that imports `universal_ble`. Link logic is tested against `FakeBleCentral` and `FakeBlePeripheral` in `test/fake_ble.dart`, with no plugin and no hardware.

## TD-BL-1 protocol

From https://github.com/PACKET-P/tidradio-bl1 `docs/PROTOCOL.md`. All UUIDs are 16-bit values in the base form `0000xxxx-0000-1000-8000-00805f9b34fb`:

| Service | Characteristic | Properties | Use |
| --- | --- | --- | --- |
| `FF00` | `FF01` | notify | bytes from the radio |
| `FF00` | `FF02` | write without response | bytes to the radio |
| `FF00` | `FF21` | notify | replies to AT commands |
| `FF00` | `FF22` | write with response | AT commands |

- Radio data is written to `FF02` with write without response. Each write is split into chunks of the negotiated ATT payload, `max(20, MTU - 3)`, so 20 bytes when the MTU is 23 (the default) and 20 bytes when MTU negotiation fails or is unsupported.
- Radio data arrives as notifications on `FF01` and is delivered as `ByteLink.input`.
- AT commands are written as `<command>\r\n` to `FF22` with write with response. Replies arrive on `FF21`; NUL bytes are stripped and a reply is complete when the accumulated text ends with `OK`. The default `atTimeout` is 3 seconds on the injected clock.
- On connect the link sends `AT+BAUD?` and parses `+BAUD: <rate>bps`. When the rate differs from the requested `baudRate` (default 115200), it sends `AT+BAUD=<code>`, waits `baudApplyDelay` (300 ms by default, as in the tidradio-bl1 reference library), sends `AT+RST` (a failed reset write is ignored because the dongle drops the link), waits `resetDelay` (6 seconds by default) on the injected clock, reconnects to the same device id, subscribes again, and confirms the rate with another `AT+BAUD?`. A wrong confirmed rate or a missing `OK` fails the connect with `BleLinkException` or `TimeoutException`.
- Baud codes: 9600 = 2, 38400 = 5, 57600 = 6, 115200 = 7. Any other requested `baudRate` throws `ArgumentError` before scanning.

## KISS-over-BLE protocol

The service and characteristic UUIDs come from three primary sources:

- The BLE-KISS API specification, https://github.com/hessu/aprs-specs/blob/master/BLE-KISS-API.md, section "Magic UUID constants": service `00000001-ba2a-46c9-ae49-01b0961f68bb`, TX write characteristic `00000002-ba2a-46c9-ae49-01b0961f68bb`, RX notify/read characteristic `00000003-ba2a-46c9-ae49-01b0961f68bb`.
- Mobilinkd's open-source firmware: `mobilinkd/tnc3-firmware` `TNC/bm78_eeprom.cpp` and `mobilinkd/tnc4-firmware` `Core/TNC/bm78_eeprom.cpp`, EEPROM records 0x0360, 0x0370 and 0x0380, which store the same three UUIDs.
- Mobilinkd's iOS configuration app, `mobilinkd/iosTncConfig`, `Mobilinkd TNC Config/UUIDKey.swift`, which names the same three UUIDs.

`KissBleByteLink` scans with `withServices: [00000001-ba2a-46c9-ae49-01b0961f68bb]`, discovers that service, subscribes to notifications on the RX characteristic `...03`, and writes to the TX characteristic `...02`. Writes use write with response by default, as the BLE-KISS API describes the TX characteristic ("Write KISS data, response"); pass `writeWithResponse: false` for write without response. Chunking uses the same negotiated payload rule as the TD-BL-1 link. There are no AT commands on this link.

## Link behaviour

- Writes are queued and chained in call order, the same model as the TCP byte link: one write's chunks complete before the next write starts, and a long write is split in order to the negotiated payload.
- A link drop is reported once through `ByteLink.closed`. `ByteLink.input` closes at the same time, pending and later writes fail with `StateError`, and `close()` after a drop still succeeds.
- `close()` is idempotent. It waits for writes accepted before the call, unsubscribes notifications, disconnects, closes the input stream and completes `closed` once. Calling `close()` again returns without repeating teardown.
- A failed write completes that write with the error, closes the link once and releases the unsubscribe and disconnect cleanup in the background.

## Permissions

No sample app is included. The host app adds the permissions.

Android (`android/app/src/main/AndroidManifest.xml`):

```xml
<uses-permission android:name="android.permission.BLUETOOTH_SCAN"
    android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="28" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
```

On Android 12 (API 31) and later, request `BLUETOOTH_SCAN` and `BLUETOOTH_CONNECT` at run time before scanning, for example with `UniversalBle.requestPermissions()` in `universal_ble`. On Android 11 and earlier, scanning also needs the location permission (`ACCESS_FINE_LOCATION`, and `ACCESS_COARSE_LOCATION` on older releases); request it at run time. Drop the `neverForLocation` flag only if the app uses BLE scans to derive location.

iOS (`ios/Runner/Info.plist`):

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Connect to Bluetooth LE radio adapters and TNCs.</string>
```

iOS 13 and later prompts for Bluetooth the first time the app scans or connects; without this key the app is terminated on access. The host app also needs the `universal_ble` plugin registration from a normal Flutter build.

## Tests

From the repository root:

```
~/flutter/bin/dart pub get
~/flutter/bin/dart format --output=none --set-exit-if-changed .
~/flutter/bin/dart analyze --fatal-infos
```

Then in `packages/ax25_ble`:

```
~/flutter/bin/flutter test
```

The tests inject `FakeClock`; no test waits on real time or uses hardware.

## Hardware check list for a TD-BL-1 on PACKET/P

This check list has not been run here: there is no TD-BL-1 or radio on this machine.

1. On the radio running PACKET/P, configure its programming-port serial console for 115200 8N1 (PACKET/P menu: Packet, USB serial, Terminal, as in `tidradio-bl1/docs/TROUBLESHOOTING.md`). Plug the TD-BL-1 into the radio's programming port and power both on. Close any other app holding the dongle (only one central can connect).
2. In the host app, grant Bluetooth permissions, then call `TdBl1ByteLink.connect(UniversalBleCentral())`. Expect the scan to find `TIDRADIO KIT` and connect without pairing or a PIN. Expect no exception from `connect`, which means `FF00` was discovered with `FF01`, `FF02`, `FF21` and `FF22`, both notifications were subscribed, and `AT+BAUD?` returned the wanted rate or was corrected.
3. If the dongle was last used with Odmaster on another radio model, its stored rate may not be 115200. Expect `connect` to send `AT+BAUD=7`, `AT+RST`, wait about 6 seconds, reconnect, and confirm `+BAUD: 115200bps` before resolving. Expect the whole connect to take about 7 seconds longer in that case. If `connect` times out, check `AT+BAUD?` returns text with `OK` on `FF21` (a NUL-only reply means the command was not understood).
4. Subscribe to `link.input`, then `await link.write([0x0D])`. Expect notifications on `FF01` whose bytes joined together are `\r\nPACKET/P TNC (HELP for commands)\r\n\r\ncmd:` (chunk boundaries can fall anywhere, including inside the text).
5. Write a longer console line such as `HELP\r` (more than 20 bytes) in one `link.write` call. Expect the console's reply on `FF01` with no lost or reordered characters, exercising chunking to the negotiated payload (20 bytes when the MTU is 23).
6. Power off the dongle or move out of range. Expect `link.closed` to complete once, `link.input` to close and a later `link.write` to throw `StateError`.
7. Call `TdBl1ByteLink.connect(UniversalBleCentral())` again. Expect it to find the dongle and return a working link. Without the dongle, expect a scan timeout rather than a hang.
