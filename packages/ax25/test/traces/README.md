# ax25sdl golden traces

`*.trace.yaml` are copied from `traces/` in [packet-net/ax25sdl](https://github.com/packet-net/ax25sdl)
by `tool/sync_traces.sh`; `SOURCE` names the ax25sdl tag or commit they came from. The
upstream project distributes them under BSD-2-Clause with the tables derived from
packethacking/ax25spec (see ax25sdl's LICENSE and NOTICE.md). CI runs
`tool/sync_traces.sh --check`, which compares the trace files only (`SOURCE` is recorded
but not checked), so a lockfile bump without matching traces fails.

`test/golden_traces_test.dart` replays them through the Dart driver. The
strict-xfail traces for upstream issues 43, 44, 45 and 48 pass under the
default quirk profile and are asserted to fail under the strictly faithful
profile. `seeded-replay-undeclared` is asserted to fail its replay-format
rule.
