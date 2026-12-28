# Contributing to ObtainX

Thanks for your interest in ObtainX. Before opening an issue or pull request, please read the governance expectations below so we're on the same page from the start.

For a deeper look at the codebase architecture, providers, and where to start for specific changes, see the [Developer Guide](../docs/DEVELOPER_GUIDE.md).

---

## Ways to contribute

### Reporting bugs
1. Search existing issues first to make sure the problem hasn't already been reported.
2. Confirm you are on the latest ObtainX release and check the [Obtainium Wiki](https://wiki.obtainium.imranr.dev/) for expected behavior (especially around version strings and HTML sources).
3. Open a new issue using the **Bug Report** template and fill in every required field.
4. **Attach ObtainX logs:** Open ObtainX → **Settings** → scroll to the **About** section → tap the 🐞 bug icon → **Share as file**, then attach that file to the issue. Bug reports without the required logs will be closed.

### Requesting features & new app sources
- Check existing issues first, then use the **Feature Request** template.
- If you are requesting a **new app source**:
  1. Check whether the existing **HTML Source** already handles it.
  2. Verify that the site reliably exposes a release version (or pseudo-version) and direct APK URL(s) **without requiring JavaScript execution**.
  - App-specific sources are rarely added when HTML Source can do the job.

### Asking questions
- Use the **Question / Discussion** issue template for general questions — please don't use it for bug reports or feature requests.

### Translations
- Translation files live in [`assets/translations/`](../assets/translations/), with [`en.json`](../assets/translations/en.json) as the source of truth.
- Edit the JSON file for your language (or add a new locale file matching `easy_localization` naming) and make sure it is valid JSON (validated automatically in CI by [`translation-validate.yaml`](../.github/workflows/translation-validate.yaml)).
- Keep placeholder tokens (e.g., `{}`, `{name}`) intact.
- If adding new keys to `en.json`, you can synchronize key structure across all locale files with:
  ```bash
  node assets/translations/standardize.mjs
  ```

---

## Target branch & pull requests

ObtainX keeps `main` plus **at most one feature branch** at a time:

- If a feature branch other than `main` exists, **branch off it and target it** in your PR.
- Target `main` **only** when it is the only branch in the repository.
- If a PR is accidentally opened against the wrong base branch, the `PR base guard` bot will automatically retarget it for you.

General PR guidelines:
- Fork the repository and create a focused branch for each change (avoid bundling unrelated changes into one PR).
- For large features or architectural changes, open an issue first to align on the design before writing a lot of code.
- Fill out the [PR template](../.github/pull_request_template.md) clearly explaining **what changed**, **why**, and **how you tested it**.

---

## Development setup

### Prerequisites
- **Flutter:** `>= 3.50.0` (Dart `^3.14.0`; CI pins the exact version in [`build.yml`](../.github/workflows/build.yml) for F-Droid reproducibility)
- **Java:** JDK 21
- **Android SDK** (configured with `flutter doctor`)

### Running locally
```bash
flutter pub get

# Normal (GitHub) flavor
flutter run --flavor normal

# F-Droid flavor
flutter run --flavor fdroid -t lib/main_fdroid.dart
```

ObtainX has two Android product flavors (`normal` and `fdroid`), so always pass `--flavor` when running or building.

---

## Code conventions

ObtainX is maintained as an active fork of Obtainium that periodically pulls upstream changes. Keeping diffs clean and intentional matters a lot:

- **Format only what you touch:** Run `dart format` on new or modified code, but **do not reformat untouched files or unrelated blocks** — mechanical churn creates unnecessary merge conflicts with upstream.
- **Keep internal `obtainium` names:** Do not rename `package:obtainium/...`, `ObtainiumError`, `obtainium://`, or `dev.imranr.obtainium/*` channels. They preserve Obtainium backup/deep-link compatibility and keep upstream merges manageable.
- **Use `material_ui` & the app theme:** Import `package:material_ui/material_ui.dart` (not deprecated `package:flutter/material.dart`). Follow ObtainX's Material 3 Expressive design and extend `lib/theme.dart` / `lib/theme/` rather than hardcoding one-off styles.
- **No hardcoded UI strings:** Put all user-facing text in [`assets/translations/en.json`](../assets/translations/en.json) and reference it with `tr()` / `plural()`.
- **Preserve dependency pins:** Several dependencies in [`pubspec.yaml`](../pubspec.yaml) are intentionally pinned to commit SHAs — do not switch them to floating branches.
- **Keep the F-Droid flavor FOSS & reproducible:** Avoid introducing proprietary dependencies or non-deterministic build changes that break the `fdroid` flavor.

---

## Before submitting a PR

Run these checks locally and make sure everything passes:

```bash
# Static analysis (must report zero issues, including infos)
flutter analyze

# Unit and widget tests
flutter test

# Verify both Android flavors build
cd android
./gradlew assembleNormalDebug
./gradlew assembleFdroidDebug -Ptarget=lib/main_fdroid.dart
```

*(On Windows, use `.\gradlew.bat` instead of `./gradlew`.)*

- Add or update tests in [`test/`](../test/) for bug fixes and new behavior where practical.
- If you edited any files in `assets/translations/`, verify the JSON parses cleanly.

---

## Project governance & maintainer authority

ObtainX is a personally maintained open-source project. Contributions are welcome and appreciated, but the project's direction, development, and final decisions remain under the maintainer's authority.

By participating in this repository, including opening issues or submitting pull requests, you acknowledge and agree to the following:

- **Maintainer authority:** The maintainer retains sole and final decision-making authority over the project's direction, features, design, UX, architecture, implementation, and maintenance. Contributions do not grant ownership, co-maintainer status, or special decision-making privileges.
- **Contributor recognition:** Contributors whose pull requests are accepted and merged will be generally credited by their GitHub username in the relevant release notes or changelog. Recognition for feature suggestions, discussions, reviews, and unmerged PRs is at the maintainer's discretion, except where attribution is required by the applicable license.
- **Independent implementations:** Proposing a feature or submitting a PR does not grant exclusive rights over the underlying idea, functionality, or design direction. The maintainer may decline a proposed implementation and independently develop the same or similar functionality using a different approach. This does not constitute acceptance of the rejected PR or automatically entitle the proposer to implementation credit, compensation, or approval rights. Any use of contributor-authored code remains subject to applicable copyright and licensing obligations.
- **Voluntary contributions:** Contributions are voluntary and unpaid. Submitting an issue, pull request, translation, or other contribution does not create an entitlement to compensation or reimbursement.
- **Contribution acceptance:** Submitting a PR, addressing review feedback, or implementing requested changes does not guarantee acceptance. The maintainer may decline or close contributions based on project direction, scope, design, implementation, maintenance costs, or other priorities.
- **Ongoing maintenance of merged contributions:** Review approval and acceptance do not constitute permanent design or architectural commitments. The maintainer may subsequently modify, refactor, redesign, replace, or remove any merged contribution without requiring the original contributor's approval. Contributors cannot demand the removal or reversal of merged contributions due to later disagreements, subject to applicable licensing obligations.
- **Constructive collaboration:** Technical discussions, alternative proposals, and respectful disagreements are welcome. Contributors are expected to respect final maintainer decisions. Hostile behavior, personal accusations, and repeated demands to revisit settled decisions are not acceptable.
- **Discuss significant changes first:** Before investing significant effort in new features, redesigns, or architectural changes, contributors are encouraged to open an issue and discuss the proposal. Prior discussion does not guarantee acceptance or prevent future changes.
- **Forking:** ObtainX is licensed under GPL-3.0. Anyone who prefers a different direction, design, or implementation is welcome to fork the project and develop it independently, subject to the terms of the license.

---

## License

ObtainX is licensed under the [GNU General Public License v3.0](../LICENSE.txt). By contributing, you agree that your contributions will be licensed under the same license.
