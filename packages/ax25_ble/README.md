# ax25_ble

Bluetooth LE byte links for KISS modems on Android and iOS. The `modem_host` host interface is modem-neutral and replaces KISS; `KissModem` is the backwards-compatibility shim behind it and the only backend for now. Both links implement `ByteLink` from `package:modem_host/modem_host.dart`, so a `KissModem` runs over them unchanged. This is a separate Flutter package outside the root Dart pub workspace, with its own `pubspec.yaml`, `analysis_options.yaml` and CI job.

## Links

- `TdBl1ByteLink`: a TIDRADIO TD-BL-1 BLE-to-UART adapter. Scans for the advertised name `TIDRADIO KIT` (passing a name prefix to the platform where it is supported), checks the dongle's serial baud rate on connect, changes it and resets the dongle when needed, then exposes the radio's byte stream. Pass `deviceId` to connect directly to a chosen dongle when several advertise the same name.
- `KissBleByteLink`: the generic KISS-over-BLE service used by Mobilinkd TNC3/TNC4 and other radios. Scans by service UUID, subscribes to incoming KISS bytes and writes outgoing bytes to the TX characteristic.

```dart
import 'package:ax25_ble/ax25_ble.dart';
import 'package:modem_host/modem_host.dart';

final link = await TdBl1ByteLink.connect(UniversalBleCentral());
final modem = KissModem(link: link);
```

`KissBleByteLink.connect(UniversalBleCentral())` has the same shape. Both links take an optional `Clock` (default `SystemClock`), `scanTimeout`, `connectTimeout`, `closeTimeout` (default 5 seconds) and `preferredMtu` (default 517). Tests pass `FakeClock` from `modem_host`.

## Plugin choice and licence evidence

Checked from the downloaded pub.dev archives and pub.dev API on 2026-12-15:

- **Chosen: `universal_ble` 3.5.0.** Its `LICENSE` in `https://pub.dev/api/archives/universal_ble-3.5.0.tar.gz` is the BSD 3-Clause License, "Copyright (c) 2024, Navideck Labs", with no commercial-use restriction. The pubspec lists Android and iOS (plus Linux, macOS, web and Windows), and 3.5.0 was published 2026-12-15. Its README states it is free for commercial or personal use under BSD 3-Clause.
- **Rejected: `flutter_blue_plus` 2.3.17.** Its `LICENSE` in `https://pub.dev/api/archives/flutter_blue_plus-2.3.17.tar.gz` is the "FlutterBluePlus License Version 1.6", which says "For for-profit use and by for-profit organizations, a commercial license is required." That is not a permissive licence. Releases up to 1.36.8 were BSD-3; releases from 2.0.0 onward use this licence (the archive also carries `LICENSE.md` explaining the split).
- **Alternative: `flutter_reactive_ble` 5.6.0.** Its `LICENSE` in `https://pub.dev/api/archives/flutter_reactive_ble-5.6.0.tar.gz` is a BSD licence, "Copyright Signify Holding", with no commercial restriction. It supports Android and iOS and was published 2026-09-23. It passes the licence and maintenance checks; `universal_ble` was chosen because its latest release is more recent and it exposes MTU negotiation and connection-change streams directly.

The plugin sits behind `BleBackend` and `BlePeripheral` in `lib/src/ble_backend.dart`: scan, connect, service discovery with characteristic write properties, write with or without response, notification subscribe and unsubscribe, MTU request, and disconnect events. `UniversalBleCentral` in `lib/src/universal_ble_central.dart` is the only code that imports `universal_ble`. Link logic is tested against `FakeBleCentral` and `FakeBlePeripheral` in `test/fake_ble.dart`, with no plugin and no hardware; the tests use their own literal UUID strings.

## TD-BL-1 protocol

From https://github.com/PACKET-P/tidradio-bl1 `docs/PROTOCOL.md`. All UUIDs are 16-bit values in the base form `0000xxxx-0000-1000-8000-00805f9b34fb`:

| Service | Characteristic | Properties | Use |
| --- | --- | --- | --- |
| `FF00` | `FF01` | notify | bytes from the radio |
| `FF00` | `FF02` | write without response | bytes to the radio |
| `FF00` | `FF21` | notify | replies to AT commands |
| `FF00` | `FF22` | write with response | AT commands |

- Radio data is written to `FF02` with write without response in fixed 20-byte chunks regardless of the negotiated MTU. The dongle has no flow control and its maximum MTU is unknown; an MTU request is still attempted where the platform allows it, but the TD-BL-1 write chunk is always 20 bytes.
- Radio data arrives as notifications on `FF01` and is delivered as `ByteLink.input`. Data arriving during the initial AT exchange is buffered and delivered in order once the link is returned only when no baud change happens. When the baud rate changes, that data is discarded with the old connection before `AT+RST`.
- AT commands are written as `<command>\r\n` to `FF22` with write with response. Replies arrive on `FF21`; NUL bytes are stripped and a reply is complete only when the accumulated text ends with `OK` (text with `OK` in the middle and more after it does not complete). The default `atTimeout` is 3 seconds on the injected clock. Timeout messages give durations in milliseconds.
- On connect the link sends `AT+BAUD?` and parses `+BAUD: <rate>bps`. When the rate differs from the requested `baudRate` (default 115200), it sends `AT+BAUD=<code>`, waits `baudApplyDelay` (300 ms by default, as in the tidradio-bl1 reference library), sends `AT+RST` (a failed reset write is ignored because the dongle drops the link), waits `resetDelay` (6 seconds by default) on the injected clock, reconnects to the same device id, subscribes again, and confirms the rate with another `AT+BAUD?`. A wrong confirmed rate fails the connect with `BleLinkException`.
- A reconnect that fails after reset raises `BleLinkException` with the one-line message `TD-BL-1 did not come back after the baud change.` A drop during setup, including the AT exchange, raises `BleLinkException` with `TD-BL-1 disconnected during setup.` rather than an AT timeout.
- Baud codes: 9600 = 2, 38400 = 5, 57600 = 6, 115200 = 7. Any other requested `baudRate` throws `ArgumentError` before scanning.

## KISS-over-BLE protocol

The service and characteristic UUIDs come from three primary sources:

- The BLE-KISS API specification, https://github.com/hessu/aprs-specs/blob/master/BLE-KISS-API.md, section "Magic UUID constants": service `00000001-ba2a-46c9-ae49-01b0961f68bb`, TX write characteristic `00000002-ba2a-46c9-ae49-01b0961f68bb`, RX notify/read characteristic `00000003-ba2a-46c9-ae49-01b0961f68bb`.
- Mobilinkd's open-source firmware: `mobilinkd/tnc3-firmware` `TNC/bm78_eeprom.cpp` and `mobilinkd/tnc4-firmware` `Core/TNC/bm78_eeprom.cpp`, EEPROM records 0x0360, 0x0370 and 0x0380, which store the same three UUIDs.
- Mobilinkd's iOS configuration app, `mobilinkd/iosTncConfig`, `Mobilinkd TNC Config/UUIDKey.swift`, which names the same three UUIDs.

`KissBleByteLink` scans with `withServices: [00000001-ba2a-46c9-ae49-01b0961f68bb]`, discovers that service, subscribes to notifications on the RX characteristic `...03`, and writes to the TX characteristic `...02`. Chunking uses `max(20, MTU - 3)` capped at 512 bytes, the ATT attribute value limit.

Write mode follows the TX characteristic: write without response when it advertises `writeWithoutResponse`, otherwise write with response. The BLE-KISS API specification labels the TX characteristic "Write KISS data, response", while Mobilinkd's `iosTncConfig` comments the same characteristic "(Property = Write without response)" and its `BleWriteQueue` writes with `.withoutResponse`; TNC3/TNC4 firmware advertises both write modes. The link follows the advertised property, so Mobilinkd TNCs get write without response and a characteristic with only write gets write with response. There are no AT commands on this link.

## Link behaviour

- Writes are queued and chained in call order, the same model as the TCP byte link: one write's chunks complete before the next write starts, and a long write is split in order to the configured payload.
- A link drop is reported once through `ByteLink.closed`, fails pending and later writes with `StateError`, closes `ByteLink.input`, and releases the peripheral (unsubscribes notifications and calls disconnect so the plugin tears down its listener). `close()` after a drop still succeeds.
- `close()` is idempotent and bounded by `closeTimeout` (default 5 seconds) on the injected clock. It waits for writes accepted before the call, unsubscribes notifications, disconnects, closes the input stream and completes `closed` once. When the timeout expires, pending writes fail with a one-line `TimeoutException` giving the timeout in milliseconds, the link tears down its subscriptions and peripheral, and `close()` completes. A disconnect during close finishes the close immediately.
- A failed write completes that write with the error, closes the link once and releases the peripheral.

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

iOS 13 and later prompts for Bluetooth when the central manager is created (on the app's first use of the plugin), not necessarily at the first scan; without this key the app is terminated on access. To keep a connection or receive notifications while the app is in the background, add the `bluetooth-central` background mode (only if the app needs background BLE):

```xml
<key>UIBackgroundModes</key>
<array>
  <string>bluetooth-central</string>
</array>
```

The host app also needs the `universal_ble` plugin registration from a normal Flutter build.

## Tests

From the repository root, for the pure Dart workspace packages:

```
~/flutter/bin/dart pub get
~/flutter/bin/dart format --output=none --set-exit-if-changed .
~/flutter/bin/dart analyze --fatal-infos
```

Then in `packages/ax25_ble` (outside the workspace, with its own pubspec and analysis options):

```
~/flutter/bin/flutter pub get
~/flutter/bin/flutter analyze
~/flutter/bin/flutter test
```

The tests inject `FakeClock`; no test waits on real time or uses hardware. CI has a Dart job for the workspace and a Flutter job for this package.

## Hardware check list for a TD-BL-1 on PACKET/P

This check list has not been run here: there is no TD-BL-1 or radio on this machine.

1. On the radio running PACKET/P, configure its programming-port serial console for 115200 8N1 (PACKET/P menu: Packet, USB serial, Terminal, as in `tidradio-bl1/docs/TROUBLESHOOTING.md`). Plug the TD-BL-1 into the radio's programming port and power both on. Close any other app holding the dongle (only one central can connect).
2. In the host app, grant Bluetooth permissions, then call `TdBl1ByteLink.connect(UniversalBleCentral())`. Expect the scan to find `TIDRADIO KIT` and connect without pairing or a PIN. Expect no exception from `connect`, which means `FF00` was discovered with `FF01`, `FF02`, `FF21` and `FF22`, both notifications were subscribed, and `AT+BAUD?` returned the wanted rate or was corrected. With several dongles advertising the same name, list them and pass the chosen one's `deviceId` to skip scanning.
3. If the dongle was last used with Odmaster on another radio model, its stored rate may not be 115200. Expect `connect` to send `AT+BAUD=7`, `AT+RST`, wait about 6 seconds, reconnect, and confirm `+BAUD: 115200bps` before resolving. Expect the whole connect to take about 7 seconds longer in that case. If the dongle does not come back, expect `BleLinkException: TD-BL-1 did not come back after the baud change.` If `connect` times out instead, check `AT+BAUD?` returns text with `OK` on `FF21` (a NUL-only reply means the command was not understood).
4. Subscribe to `link.input`, then `await link.write([0x0D])`. Expect notifications on `FF01` whose bytes joined together are `\r\nPACKET/P TNC (HELP for commands)\r\n\r\ncmd:` (chunk boundaries can fall anywhere, including inside the text).
5. Write `HELP\r` (5 bytes). Expect the PACKET/P help text on `FF01`. This checks the console path but is shorter than one BLE write chunk.
6. Write a line longer than 20 bytes in one `link.write` call, for example `0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ\r` (37 bytes). Expect a console reply on `FF01` and the console still answering a following `\r` with the prompt; no characters are lost or reordered across the 20-byte BLE chunks. The link always uses 20-byte chunks for TD-BL-1 radio data, even if a larger MTU was negotiated.
7. Put PACKET/P's programming port in KISS mode (the KISS TNC serial mode rather than the Terminal console) at 115200 8N1. Wrap the same link in `KissModem(link: link, clock: clock)` and subscribe to `modem.events`. Call `setIdentity` with your callsign and `send` a small datagram. Expect `SendAccepted`, then one `TransmittedEvent` with the tag and the radio transmitting. Have a second station send a KISS frame, or feed one to the radio, and expect a `ReceivedEvent` carrying the datagram from `FF01`. This checks the KISS shim and ByteLink together on real hardware.
8. Power off the dongle or move out of range. Expect `link.closed` to complete once, `link.input` to close, a later `link.write` to throw `StateError`, and the peripheral connection to be released once.
9. Call `TdBl1ByteLink.connect(UniversalBleCentral())` again. Expect it to find the dongle and return a working link. Without the dongle, expect a scan timeout rather than a hang.

## License

[BSD-2-Clause](LICENSE).
