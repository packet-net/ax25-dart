# ax25sdl golden traces

Copied from packet-net/ax25sdl at commit 5878ce9 (branch `dart-backend`),
`traces/*.trace.yaml`; the files are unchanged at the pinned main commit
8453fcad5f174ea2e53b71e788c70b87a216181a. They are the behavioural golden
traces for the SDL tables; the upstream project distributes them under
BSD-2-Clause with the tables derived from packethacking/ax25spec (see
ax25sdl's LICENSE and NOTICE.md).

`test/golden_traces_test.dart` replays them through the Dart driver. The
strict-xfail traces for upstream issues 43, 44, 45 and 48 pass under the
default quirk profile and are asserted to fail under the strictly faithful
profile. `seeded-replay-undeclared` is asserted to fail its replay-format
rule.
