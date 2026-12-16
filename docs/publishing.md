# Publishing to pub.dev

The first version of each package (0.1.0) is published by hand from a workstation: pub.dev automated publishing can only be enabled after the package exists. Order: `ax25sdl`, `modem_host`, `ax25`, `ax25_ble`. All four packages go under the verified publisher `m0lte.uk`. Use Dart 3.13.7 for the pure Dart packages and Flutter 3.47.8 (which bundles Dart 3.13.7) for `ax25_ble`, matching CI.

## First publish

Done on 2026-12-16: all four packages were published at 0.1.0 by hand, then transferred to the verified publisher `m0lte.uk`. New packages in either repository need the same once: publish the first version by hand with `dart pub publish` (or `flutter pub publish`), transfer it to `m0lte.uk` on its Admin page, then enable automated publishing as below.

## Enable automated publishing

For each package, in order (`ax25sdl`, `modem_host`, `ax25`, `ax25_ble`), open its **Admin** tab (`https://pub.dev/packages/<package>/admin`), find **Automated publishing**, click **Enable publishing from GitHub Actions**, and set:

| Package | Repository | Tag pattern |
| --- | --- | --- |
| `ax25sdl` | `packet-net/ax25sdl` | `dart-v{{version}}` |
| `modem_host` | `packet-net/ax25-dart` | `modem_host-v{{version}}` |
| `ax25` | `packet-net/ax25-dart` | `ax25-v{{version}}` |
| `ax25_ble` | `packet-net/ax25-dart` | `ax25_ble-v{{version}}` |

Tick **push events**. Leave **workflow_dispatch events** and the **environment requirement** off.

Both repositories use `.github/workflows/publish-pub.yml`. It authenticates with GitHub OIDC (`id-token: write`), so no pub.dev token is stored in GitHub. pub.dev only accepts an OIDC token from a workflow triggered by a tag push.

## Later releases

1. Bump `version` in the package's `pubspec.yaml` and add the matching entry at the top of its `CHANGELOG.md`.
2. Commit and push to `main` through a PR. Publish dependencies first when a bump needs a new version of one: `ax25sdl` before `ax25`; `modem_host` before `ax25` and `ax25_ble`. When a new `ax25sdl` version arrives, the daily dependency-upgrade workflow commits the dependency and trace bump on green; a human then bumps and publishes `ax25` first, then `ax25_ble` if needed.
3. Tag that commit and push the tag, for example:

```sh
git tag dart-v0.2.0          # ax25sdl
git tag modem_host-v0.1.1    # or ax25-v0.2.0, ax25_ble-v0.1.1
git push origin <tag>
```

The workflow checks the tag version against that package's `pubspec.yaml` and fails on a mismatch. `workflow_dispatch` runs dry runs only and never publishes.
