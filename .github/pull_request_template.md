## What does this change?

<!-- A short description, and the issue it closes if there is one (Closes #…). -->

## How was it tested?

<!-- macOS version, Mac model, monitors / KVM. For battery, power or helper changes, describe how you
checked that charging is always restored. -->

## Screenshots

<!-- For UI changes: before / after, light and dark mode. Delete if not relevant. -->

## Checklist

- [ ] `swift build -c release` succeeds
- [ ] New or changed UI strings have an English translation in `tools/l10n/en.py`, and
      `./tools/l10n/generate.sh` passes (regenerated `Localizable.strings` is committed)
- [ ] `HelperConstants.version` is bumped if the helper or its XPC protocol changed
- [ ] No changes to `VERSION`, `BUILD_NUMBER`, signing or the update feed
- [ ] One topic per pull request
