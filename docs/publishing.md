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

## Automatic releases

`.github/workflows/dependency-upgrades.yml` releases packages automatically when a green upgrade commit moves a dependency constraint. It mints a GitHub App token from the `RELEASE_APP_ID` and `RELEASE_APP_PRIVATE_KEY` secrets and uses it to push the commit and manage issues. It then runs `tool/auto_release.py` against the new commit:

- `ax25` is released when its `ax25sdl` or `modem_host` constraint in `packages/ax25/pubspec.yaml` moved. The bump is MINOR (0.x.0) when a moved constraint changes major or minor version (for example 0.1.0 -> 0.2.0 or 0.1.0 -> 1.0.0), else PATCH (for example 0.1.0 -> 0.1.1).
- `ax25_ble` is released when its `modem_host` constraint in `packages/ax25_ble/pubspec.yaml` moved, with the same minor or patch rule.
- `modem_host` is never auto-released: it has no dependencies that move this way.
- A lockfile-only change releases nothing. Consumers resolve `ax25sdl` themselves within `ax25`'s constraint, and `modem_host` within `ax25_ble`'s constraint, so a lockfile refresh within an existing constraint does not need a new dependent package release.

For each package that needs releasing, in dependency order (`ax25`, then `ax25_ble`; their dependencies `ax25sdl` and `modem_host` were already published before the green upgrade commit), the script bumps the version in `pubspec.yaml`, adds a `CHANGELOG.md` entry naming the dependency versions, commits and pushes the bump to `main` with the App token, tags `<package>-v<version>` on that commit and pushes the tag. The tag push triggers this repository's `publish-pub.yml`, which checks the tag against `pubspec.yaml` and publishes. The App token is needed because tag pushes made with `GITHUB_TOKEN` do not trigger workflows. Run `python3 tool/auto_release.py --dry-run --base <old> --head <new>` to print what a commit would bump, tag and why without changing files, commits or tags.

If the current pubspec version has no tag yet (other than the manual 0.1.0 first publish), the script does not bump past it; it raises an `Automatic release failed: <tag>` issue for the missing tag and releases nothing for that package. Any release failure raises or updates an `Automatic release failed: <tag>` issue, which only a successful release of that tag or a human closes; the ordinary green-run close step never touches it.

## When a human still tags

A human bumps the version and pushes the tag when the change is not an automated dependency constraint move: code, documentation or feature changes, every `modem_host` release, the first release of a package, `ax25sdl` releases in `packet-net/ax25sdl`, or when an automated release failed or did not run and a manual release is needed.

1. Bump `version` in the package's `pubspec.yaml` and add the matching entry at the top of its `CHANGELOG.md`.
2. Commit and push to `main` through a PR. Publish dependencies first when a bump needs a new version of one: `ax25sdl` before `ax25`; `modem_host` before `ax25` and `ax25_ble`.
3. Tag that commit and push the tag, for example:

```sh
git tag dart-v0.2.0          # ax25sdl
git tag modem_host-v0.1.1    # or ax25-v0.2.0, ax25_ble-v0.1.1
git push origin <tag>
```

The workflow checks the tag version against that package's `pubspec.yaml` and fails on a mismatch. `workflow_dispatch` runs dry runs only and never publishes.
