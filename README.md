# android-mode

Android project workflow commands for Emacs. Shared metadata lives in
[android-project](https://github.com/cat-emacs/android-project), device
communication in [adb](https://github.com/cat-emacs/adb), and
screen mirroring in [scrcpy](https://github.com/cat-emacs/scrcpy).

`android-mode` provides commands for common Android development tasks:

- selecting Gradle modules and variants from project flavor data
- building, installing, uninstalling, testing, and running Android apps
- launching an emulator
- creating and managing Android Virtual Devices with a Transient menu
- mirroring and controlling Android devices with a scrcpy Transient menu
- starting the currently built application on a connected device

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

- `M-x android-gradle-build`
- `M-x android-gradle-clean`
- `M-x android-gradle-install`
- `M-x android-gradle-uninstall`
- `M-x android-gradle-test`
- `M-x android-run`
- `M-x android-start-app`
- `M-x android-avd-start`
- `M-x android-avd-install-system-image`
- `M-x android-avd-select-backend`
- `M-x android-avd`
- `M-x scrcpy`
- `M-x scrcpy-start`
- `M-x android-print-flavor`
- `M-x android-refresh-flavors`

`android-avd` opens a Transient menu with actions for listing, creating,
deleting, starting, stopping, and wiping data for Android Virtual Devices. It
also exposes `--cold` and `--headless` start flags and a `b` toggle to switch
between AVD backends (`auto`, `android-cli`, and `avdmanager`).

By default (`android-avd-backend` set to `auto`), AVD and system image
management prefer the `android` CLI (`android-cli`, resolved from `exec-path`
via `android-avd-cli-program` or the SDK `cmdline-tools` path) and fall back
to `avdmanager`, `sdkmanager`, and `emulator`. Under `android-cli`:

- listing AVDs uses `android emulator list` / `android emulator list --long`;
- creating an AVD queries `android emulator create --list-profiles` and runs
  `android emulator create` asynchronously in `*android-avd-create*`;
- deleting, starting, and stopping use `android emulator remove`, `start`, and
  `stop`;
- system image discovery and installation use `android sdk list` and
  `android sdk install` in `*android-system-image-install*`;
- wiping data still invokes `emulator -wipe-data` directly.

Under `avdmanager`, creating an AVD lists both installed and downloadable
system images, installs a missing image asynchronously in
`*android-system-image-install*`, discovers device profiles with `avdmanager`,
and runs `avdmanager create avd`. The Android command-line tools can be
installed under either `cmdline-tools/latest/bin` or a versioned
`cmdline-tools/<version>/bin` directory.

AVD support lives in `android-mode-avd.el` and is loaded on demand, while
`android-mode.el` remains focused on project, Gradle, application, and device
workflows.

The optional standalone `scrcpy` package opens a Transient menu for selecting a device and configuring
video, window, control, input, audio, and recording options. Press `RET` to
start scrcpy. The same menu can stop or restart sessions, show their process
output, copy the generated shell command, and inspect displays, encoders, and
cameras.

scrcpy is resolved from `exec-path` by default. To use a specific executable or
pass options that are not exposed in the menu:

```elisp
(setq scrcpy-program "/path/to/scrcpy"
      scrcpy-extra-arguments '("--verbosity=debug"))
```

Multiple sessions may run concurrently when they target different devices.

`android-project` exposes the shared Android Studio-aligned project model:

- `android-project-variants` returns every available Gradle variant;
- `android-project-targets` returns one selected target per Android module;
- `android-project-target` returns a module's selected target, or an exact
  variant when one is supplied;
- `android-target-for-source-file` resolves a file to its module and then that
  module's selected variant; when the file belongs to an active source
  component, the returned target includes `:component`;
- `android-current-target` uses the source module, the last selected module, or
  the sole Android module;
- `android-current-application-id` reads only the current selected target's
  application ID;
- `android-project-application-ids` mirrors Android Studio's project set by
  returning distinct main IDs for application, dynamic-feature, and standalone
  test modules together with instrumentation test IDs from every variant;
- `android-project-model-status` reports `not-loaded`, `needs-sync`, `syncing`,
  `ready`, or `failed`, including the latest diagnostic and whether a last-known
  model remains available;
- `android-refresh-project-model` refreshes metadata asynchronously and invokes
  an optional completion callback.

Project-model reads never wait for Gradle. A missing or stale cache starts one
shared background refresh per project; callers continue to receive the
last-known in-memory model when one exists. State changes run
`android-project-model-state-changed-hook`; successful refreshes also run
`android-project-model-updated-hook`. Disk caches are invalidated when tracked
settings, Gradle build files, wrapper properties, version catalogs, or buildSrc
and convention-build source files change.

Target metadata includes a composite-build-safe `:module-id`, `:build-root`,
Gradle module path, module root, plugin ID, project type, variant, namespace,
debuggable state, main and instrumentation-test application IDs,
variant-specific source components and source roots, build type,
product flavors, and `:selected-p`. Source components distinguish main, Android
device-test, unit-test, screenshot-test, and test-fixtures ownership. Their
static Java/Kotlin directories come from AGP's public Variant API; task-produced
generated directories are not forced during Gradle
configuration. The default selected
variant follows Android Studio's ordering: DSL-default build types and flavors,
then `debug`, then flavor and build-type names. User-selected modules and
variants are persisted under `android-project-cache-directory` and remain selected while
they are still available.

These public functions let Logcat and Compose Preview integrations avoid
relying on `android-mode` internals.

## Configuration

```elisp
(setq android-project-cache-directory (expand-file-name "android/" user-emacs-directory)
      android-mode-sdk-dir "/path/to/android-sdk"
      android-avd-backend 'auto
      android-avd-cli-program "android")
```

`ANDROID_HOME` and a project `local.properties` `sdk.dir` value take precedence
over `android-mode-sdk-dir`.

Device commands resolve adb through `adb-program`, exec-path, or SDK fallback, separately
from SDK tools used by AVD and APK inspection.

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
