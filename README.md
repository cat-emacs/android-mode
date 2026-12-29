# android-mode

Android project workflow commands for Emacs. Shared metadata lives in
[android-project](https://github.com/cat-emacs/android-project), device
communication in [adb](https://github.com/cat-emacs/adb),
screen mirroring in [scrcpy](https://github.com/cat-emacs/scrcpy), and
AVD/SDK/Docs/Studio/Profiler/Signals tooling in
[android-cli](https://github.com/cat-emacs/android-cli).

`android-mode` provides commands for Android project build and run workflows:

- selecting Gradle modules and variants from project flavor data
- building, installing, uninstalling, testing, and running Android apps
- switching project build/install/run workflows between Google's `android` CLI
  (with fast delta install) and direct `./gradlew` + `adb`
- inspecting project target metadata with `android describe`
- starting the currently built application on a connected device

## Migration

AVD and system-image management (`android-mode-avd.el`) has moved to the
standalone [cat-emacs/android-cli](https://github.com/cat-emacs/android-cli)
package (`M-x android-cli-avd` and `M-x android-cli-avd-start`), where it lives
alongside `android sdk`, `docs`, `create`, `analyze`, `device`, `screen`,
`layout`, `input`, `profiler`, `signals`, and `studio`.

## Installation

With `use-package` and `package-vc`:

```elisp
(use-package adb
  :vc (:url "https://github.com/cat-emacs/adb"))
(use-package android-project
  :vc (:url "https://github.com/cat-emacs/android-project"))
(use-package android-mode
  :vc (:url "https://github.com/cat-emacs/android-mode")
  :commands android-mode)
;; Optional standalone Android CLI suite (AVD, SDK, Docs, Profiler, Studio...):
(use-package android-cli
  :vc (:url "https://github.com/cat-emacs/android-cli")
  :commands android-cli)
;; Optional screen mirroring:
(use-package scrcpy
  :vc (:url "https://github.com/cat-emacs/scrcpy")
  :commands scrcpy)
```

From a local checkout:

```elisp
(add-to-list 'load-path "/path/to/adb")
(add-to-list 'load-path "/path/to/android-project")
(add-to-list 'load-path "/path/to/android-mode")
(require 'android-mode)
```

## Commands

- `M-x android-build` (uses active workflow backend: `android build` or Gradle)
- `M-x android-install` (uses active workflow backend: `android install` with delta install or Gradle)
- `M-x android-run` (uses active workflow backend: `android run` or Gradle + adb chain)
- `M-x android-describe` (runs `android describe` for the current project)
- `M-x android-select-workflow-backend` (switch between `auto`, `android-cli`, and `gradle`)
- `M-x android-gradle-build`
- `M-x android-gradle-clean`
- `M-x android-gradle-install`
- `M-x android-gradle-uninstall`
- `M-x android-gradle-test`
- `M-x android-start-app`
- `M-x android-print-flavor`
- `M-x android-refresh-flavors`

## Configuration

```elisp
(setq android-project-cache-directory (expand-file-name "android/" user-emacs-directory)
      android-mode-sdk-dir "/path/to/android-sdk"
      android-mode-workflow-backend 'auto
      android-mode-cli-program "android")
```

`ANDROID_HOME` and a project `local.properties` `sdk.dir` value take precedence
over `android-mode-sdk-dir`.

Device commands resolve adb through `adb-program`, `exec-path`, or SDK fallback.
Gradle project-model discovery runs asynchronously. Build, install, uninstall,
test, clean, and run tasks use Emacs compilation buffers.

## Development

Run package checks from this directory:

```sh
make install-deps
make lint
make build
make test
```

Licensed under GPL-3.0-or-later.
