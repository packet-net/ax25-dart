# Publishing to pub.dev

The first version of each package (0.1.0) is published by hand from a workstation: pub.dev automated publishing can only be enabled after the package exists. Order: `ax25sdl`, `modem_host`, `ax25`, `ax25_ble`. Use Dart 3.13.7 for the pure Dart packages and Flutter 3.47.8 (which bundles Dart 3.13.7) for `ax25_ble`, matching CI.

## First publish

### 1. ax25sdl

From `packet-net/ax25sdl` at the commit that adds the pub.dev metadata and `.github/workflows/publish-pub.yml`:

```sh
git clone https://github.com/packet-net/ax25sdl.git
cd ax25sdl
git checkout <ax25sdl-commit>
cd spec/dart
dart pub get
dart pub publish --dry-run
dart pub publish
```

### 2. ax25-dart

From `packet-net/ax25-dart` at the commit that adds the pub.dev metadata, overrides and `.github/workflows/publish-pub.yml`:

```sh
git clone https://github.com/packet-net/ax25-dart.git
cd ax25-dart
git checkout <ax25-dart-commit>
```

`ax25sdl` 0.1.0 is now on pub.dev, so drop the workspace override in this checkout: delete the `dependency_overrides` block from the root `pubspec.yaml`. Resolve, and commit the removal and updated lockfile in this throwaway clone so pub's dirty-tree check stays clean. Then publish `modem_host`:

```sh
dart pub get
git add pubspec.yaml pubspec.lock
git commit -m "Drop temporary ax25sdl override for first publish"
cd packages/modem_host
dart pub publish --dry-run
dart pub publish
```

Publish `ax25` (it needs `modem_host` and `ax25sdl` 0.1.0, both now on pub.dev):

```sh
cd ../ax25
dart pub publish --dry-run
dart pub publish
```

`modem_host` 0.1.0 is now on pub.dev, so remove the local override for `ax25_ble`, resolve, and commit that removal and the updated lockfile in this checkout too, then publish:

```sh
cd ../..
git rm packages/ax25_ble/pubspec_overrides.yaml
cd packages/ax25_ble
flutter pub get
git add pubspec.lock
git commit -m "Drop temporary modem_host override for first publish"
flutter pub publish --dry-run
flutter pub publish
```

These removals are local to the publish checkout. After the first publishes, land a follow-up commit on `main` that drops the overrides permanently: delete the root `dependency_overrides` block from `pubspec.yaml`, delete `packages/ax25_ble/pubspec_overrides.yaml`, and remove the `!packages/ax25_ble/pubspec_overrides.yaml` exception from `.gitignore`.

## Enable automated publishing

On pub.dev, as an uploader of each package, open its **Admin** tab (`https://pub.dev/packages/<package>/admin`), find **Automated publishing**, click **Enable publishing from GitHub Actions**, and set:

| Package | Repository | Tag pattern |
| --- | --- | --- |
| `ax25sdl` | `packet-net/ax25sdl` | `dart-v{{version}}` |
| `modem_host` | `packet-net/ax25-dart` | `modem_host-v{{version}}` |
| `ax25` | `packet-net/ax25-dart` | `ax25-v{{version}}` |
| `ax25_ble` | `packet-net/ax25-dart` | `ax25_ble-v{{version}}` |

Both repositories use `.github/workflows/publish-pub.yml`. It authenticates with GitHub OIDC (`id-token: write`), so no pub.dev token is stored in GitHub. pub.dev only accepts an OIDC token from a workflow triggered by a tag push.

## Later releases

1. Bump `version` in the package's `pubspec.yaml` and add the matching entry at the top of its `CHANGELOG.md`.
2. Commit and push to `main` through a PR. Publish dependencies first when a bump needs a new version of one: `ax25sdl` before `ax25`; `modem_host` before `ax25` and `ax25_ble`.
3. Tag that commit and push the tag, for example:

```sh
git tag dart-v0.2.0          # ax25sdl
git tag modem_host-v0.1.1    # or ax25-v0.2.0, ax25_ble-v0.1.1
git push origin <tag>
```

The workflow checks the tag version against that package's `pubspec.yaml` and fails on a mismatch. `workflow_dispatch` runs dry runs only and never publishes.
