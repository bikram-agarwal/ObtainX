> Before submitting, please read [CONTRIBUTING.md](https://github.com/bikram-agarwal/ObtainX/blob/main/docs/CONTRIBUTING.md).

## Target branch

This repository keeps `main` plus at most one working branch at a time.

- If a working branch other than `main` exists, target it.
- Target `main` only when it is the only branch.

If you opened this against the wrong branch, a bot will retarget it automatically.

## What this changes

<!-- Describe what changed and why it is needed. Link any related issue(s). -->

## Testing

<!-- How did you verify it? (device/emulator, unit/widget tests, screenshots/recordings for UI changes) -->

## Checklist

- [ ] I have read and agree to [CONTRIBUTING.md](https://github.com/bikram-agarwal/ObtainX/blob/main/docs/CONTRIBUTING.md) (including the project governance section).
- [ ] Only touched code was formatted (`dart format` on modified code; no unrelated reformatting).
- [ ] All user-facing strings are in `assets/translations/en.json` (no hardcoded UI strings).
- [ ] `flutter analyze` and `flutter test` pass locally.
- [ ] Both Android flavors (`normal` and `fdroid`) build cleanly if native/build/flavor-sensitive code was changed.
