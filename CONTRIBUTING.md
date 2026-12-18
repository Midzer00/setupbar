# Contributing to SetupBar

Thanks for taking the time to help. SetupBar is a small, single-maintainer project, so short, focused
changes are the easiest to review and merge.

## Before you start

- **Bugs:** open an issue with the bug report template. Include the diagnostics log; most display and
  KVM problems can't be reproduced without it.
- **Features:** open a feature request first and wait for a reply before writing a large change.
  SetupBar deliberately stays small; not every feature fits.
- **Security issues:** don't open a public issue. See [SECURITY.md](SECURITY.md).

## Building

Requirements:

- macOS 26 or later
- Xcode 26 or later (the Swift toolchain that ships with it)
- An Apple silicon Mac is recommended; release builds target `arm64`

```bash
swift build -c release   # compile everything (app, helper, C hardware layer)
./build.sh               # assemble build/SetupBar.app
./build.sh --install     # copy it to /Applications and relaunch
```

`./build.sh` falls back to an ad-hoc signature when no local signing identity is present, which is
fine for development. Two side effects to know about:

- macOS ties the **Accessibility** and **Audio Recording** permissions to the signature, so with an
  ad-hoc build you'll need to grant them again after each rebuild.
- The root helper (used for discharge, calibration and lid-closed awake mode) only accepts an app
  signed with the same identity it was installed by. Reinstall the helper from the app after
  switching between your own builds and an official release.

Nothing in the repository needs secrets, and pull requests are never signed or published.

## Project layout

| Path | What's there |
|---|---|
| `Sources/KVMHub/` | The menu bar app (SwiftUI + AppKit). The target keeps its original name. |
| `Sources/KVMHubHelper/` | The privileged helper (power adapter, `pmset`), talked to over XPC |
| `Sources/KVMHubShared/` | The XPC protocol and constants shared by the app and the helper |
| `Sources/CHardware/` | C / Objective-C for IOKit, SMC, DDC and keyboard events |
| `Resources/` | Icons and `*.lproj` translations |
| `tools/` | Icon generator, localization script, DMG tooling |

## Localization

The UI ships in Turkish and English. **Turkish is the source language**: write user-facing strings in
Turkish directly in the code (`Text("…")`, `String(localized: "…")`). English translations live in
`tools/l10n/en.py`, keyed by the exact Turkish string.

After adding or changing a string:

1. Add the English translation to `tools/l10n/en.py`. Interpolations become `%lld` / `%@`, and a
   literal `%` becomes `%%` when the string also has interpolations. Copy the key exactly as the
   script reports it.
2. Regenerate the strings file:

   ```bash
   ./tools/l10n/generate.sh
   ```

   It builds the app with the compiler's string extraction turned on, then writes
   `Resources/en.lproj/Localizable.strings`. It fails and lists every missing translation or
   format-specifier mismatch.
3. Commit both `tools/l10n/en.py` and the regenerated `Localizable.strings`.

CI runs the same script and fails if the committed strings file is out of date.

Write the Turkish as natural Turkish, not translated English, and keep the English equally plain.
Corrections to either language are very welcome.

## Code style

There's no formatter config; follow what the surrounding code does:

- 4-space indentation, lines roughly within 120 columns.
- `///` doc comments on types and non-obvious members that explain **why**, not what. Comments and
  identifiers are in English; only user-facing strings are Turkish.
- `// MARK:` to group sections in longer files.
- One manager per area (`AudioManager`, `DisplayManager`, `BatteryManager`, …) owns its state and
  publishes it to SwiftUI views; keep views free of hardware calls.
- Hardware access goes through `CHardware` or the helper. Anything that needs root belongs in the
  helper, behind the XPC protocol in `KVMHubShared`. Bump `HelperConstants.version` when that
  protocol or the helper's behavior changes.
- No new third-party dependencies without discussing it in an issue first.
- Avoid force-unwraps around hardware and IOKit results; displays, KVMs and adapters disappear at
  any moment.

## Pull requests

- One topic per pull request. Unrelated cleanups go in their own PR.
- Make sure `swift build -c release` succeeds and, if you touched strings, that
  `./tools/l10n/generate.sh` passes.
- Test on real hardware where it matters, and say what you tested on (macOS version, Mac model,
  monitors / KVM). Changes to battery, power or the helper need extra care: describe how you
  verified that charging is always restored.
- Include screenshots or a short recording for UI changes, in light and dark mode.
- Don't commit build output (`.build/`, `build/`), signing material or personal paths.
- Don't change the version (`VERSION`, `BUILD_NUMBER`), the update feed or signing settings; the
  maintainer handles releases.

By submitting a pull request you agree that your contribution is licensed under the project's
license (see [LICENSE.txt](LICENSE.txt)).
