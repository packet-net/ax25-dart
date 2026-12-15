# Working in ax25-dart

- A Dart pub workspace for `modem_host` and `ax25`. Both are pure Dart: no Flutter, no `dart:io` outside the TCP link, so they run on Android, iOS, desktop and web. `ax25_ble` is a separate Flutter package outside the workspace, with its own `pubspec.yaml`, `analysis_options.yaml` and CI job; only `ax25_ble` may depend on Flutter.
- `modem_host` knows nothing about AX.25. `ax25` depends on `modem_host`, never the other way.
- The host interface follows packet-net/pdn-soundmodem `docs/dev/ofdm-fm/host-interface.md` and the C# `Station` API in M0LTE/M0LTE.OfdmFm. When they move, this follows. Record any place we differ, and why, in `packages/modem_host/README.md`.
- AX.25 behaviour comes from the ax25sdl tables. Do not hand-write state machine logic the tables cover. The tables encode AX.25 2.2 with errata, which has known faults; a fault traced to the tables is reported against ax25sdl/ax25spec, not patched around silently.
- AX.25 parsing goes through this library's own codec; no ad-hoc byte poking elsewhere.
- Every clock is injectable. Tests run on a fake clock: no real waits, no elapsed-time assertions.
- Tests must fail when the behaviour they cover is broken. No seed picking.
- Format with `dart format` (120 columns, set in analysis_options.yaml). `dart analyze` clean.
- Printed and user-facing text: plain ASCII, one line, terse. No em or en dashes anywhere.
- CI runs on pushes to main only (self-hosted runners). Never add pull_request triggers.
