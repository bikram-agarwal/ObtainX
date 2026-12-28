# ObtainX

<img alt="ObtainX — get Android app updates straight from the source" src="fastlane/metadata/android/en-US/images/featureGraphic.png" />

ObtainX is a modern and supercharged fork of Obtainium. Re-engineered with a stunning Material 3 Expressive UI and an optional **Liquid Glass** theme, it delivers an ultra-smooth interface packed with power-user utilities that make managing your Android apps effortless. 

> [!TIP]
> Curious how ObtainX stacks up against Obtainium? Check out my side-by-side [ObtainX vs Obtainium comparison](docs/Difference_with_Obtainium.md) featuring full interface screenshots.

## 🏆 Featured & Recognized

<p align="center">
  <strong>Featured in "Best Android Apps — May 2026!"</strong><br/>
  By <b>HowToMen</b>
</p>

<p align="center">
    <a href="https://youtu.be/B59glf2bweo?t=468"><img width="50%" alt="ObtainX: Best Android Apps - May 2026!" src="docs/assets/feature_htm.webp" /></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/38553" target="_blank" rel="noopener noreferrer"><img src="docs/assets/badge_trendshift.svg" alt="bikram-agarwal%2FObtainX | Trendshift" width="250" height="55"/></a>
</p>

## 📦 Downloads
[<img src="docs/assets/badge_fdroid.png" alt="Get it on F-Droid" height="80">](https://f-droid.org/packages/dev.bikram.obtainx)
[<img src="docs/assets/badge_github.png" alt="Get it on GitHub" height="80">](https://github.com/bikram-agarwal/ObtainX/releases/latest)

<details><summary>Verification info</summary>

- Package ID: `dev.bikram.obtainx`
- SHA-256 hash of signing certificate:
  ```text
  64:37:E8:BE:94:51:BD:7D:02:21:55:11:D3:E5:04:A8:8C:50:BE:72:B6:DD:05:AC:4B:5B:87:F5:A2:05:B6:87
  ```
- Note: The above signature is also valid for the F-Droid flavour of ObtainX, thanks to [reproducible builds](https://f-droid.org/docs/Reproducible_Builds/).
</details>

## 🔄 Seamlessly bring your data from Obtainium

If you want to try out **ObtainX** without losing your current setup, you can bring your existing app list over in seconds:

- In Obtainium: Open **Settings** and find the **Obtainium export** section, tap Export, and save the resulting .json file. (Older Obtainium versions kept this on a dedicated *Import/Export* tab.)
- In ObtainX: Go to the `Backup` tab, select Import (or Restore), and choose that exact .json file.
- Continue where you left off: All your tracked apps and settings will be instantly populated.

## ✨ Exclusive features in ObtainX

These are built from the ground up and are exclusive in ObtainX.

### 🏪 One app, many sources

The same apps can be tracked from multiple stores — independently, simultaneously, and interchangeably.

- **🔄 Swap tracked source** — Tracking an app on GitHub, but want to switch to F-Droid or APKPure? Change sources in-place in two taps. The app keeps its folders, categories, and history — only where the updates come from changes.

- **📚 Track multiple stores at once** — Track the same app across different stores simultaneously. Follow GitHub for nightlies, F-Droid for reproducible builds, and APKPure as a fallback — all simultaneously. Each listing with its own independent version tracking and settings.

### 🛡️ Security & Integrity

- **🛡️ Build verification checks** — Runs automated cryptographic checks (F-Droid/Izzy reproducible builds, GitHub Release Attestations) on apps you add to flag tampered binaries before install. For total integrity, ObtainX's own updates are reproducible (F-Droid) and attested (GitHub). Learn more in the [Build Verification Guide](docs/build-verification-guide.md).

- **🦠 VirusTotal APK scanning** — Optionally scan downloaded APKs with VirusTotal before installation. Flagged or failed scans ask you what to do (including Retry). You can turn scanning off for individual apps while leaving it on globally.

### 🗂️ Smart Organization

- **📥 Bulk import from device** — Select any apps already on your phone and ObtainX automatically finds their sources on stores you choose. No URL hunting one by one.
- **✅ Selective import or restore** — Instead of blindly importing entire backup (all or nothing), pick which apps and settings to import (add to existing content), or Restore (reset ObtainX, then add from backup).
- **🗂️ Dynamic folders** — Group apps into folders manually or via automatic routing rules (by name, author, category, source etc.), and optionally keep specific foldered apps visible on Home too. Each folder retains its own layouts.
- **🕐 On-Demand Only mode** — Mark rarely updated apps so they're hidden from the main list and aren't checked during global update scans. Query them only on-demand.
- **👆 Configurable two-way swipe gestures** — Left and right swipe actions are independently configurable per row. Choose from Update, Install, Pin, Edit, Delete, Open, App Info, or None.
- **↩️ Undo after delete** — Revert accidental app removals instantly via a 5-second toast notification.
- **🖼️ Custom app icons** — If the app source publishes no icon, ObtainX smartly finds one: it pulls it from a downloaded APK, or from another store listing (APKMirror, F-Droid, APKPure, Play Store). Or you can set your own icon from the gallery or the web.
- **🖼️ Backup app icons** — Backup those custom and auto-detected app icons into a folder you pick, so they can be restored after a reinstall or a move to a new device.
- **🔍 Verified "also available on" store links** — Each app detail page shows other stores where the app is available. Long-press a store icon to swap tracking there, add it as a second listing, jump to an existing listing, or copy the link. 
- **📜 Update history** — See which apps were installed, updated, or downgraded, when it happened, and whether it was manual or automatic — with each version's release notes saved so you can trace back what changed if an update breaks something. Filter by app, type, or a date range.

### 🚀 Advanced Update Controls

- **🧩 Advanced filter / RegEx assist** — A built-in helper walks you through building regex filters on any field that supports them. No regex knowledge required. Full details in the [Additional options guide](docs/additional-options-guide.md).
- **⏭️ Skip version** — Skip a specific release you don't want without marking the app as "updated." The next release will still show up normally.
- **🚩 Needs attention** — Never lose broken apps in a long list again. Apps with issues — like signature mismatches, broken filters, or renamed repos — automatically float to the top of list with clear, plain-English fixes. Once resolved, they drop right back into place.

- **🔁 Rebuilt assets & one-tap Reinstall** — Catch silent hotfixes when a developer re-uploads a rebuilt APK under the same version number. You can also enable a **Reinstall** button on up-to-date apps to quickly repair a broken install or switch APK variants without starting over.

- **⬇️ Deliberate downgrades** — Need to jump off a buggy pre-release back to stable, or deal with a developer rolling back a release? When an app's source build is older than what you have installed, ObtainX provides an explicit Downgrade button with data-safety warnings. It keeps downgrades out of your update badges and background syncs, and adds support for CorePatch alongside Let Me Downgrade.

- **💾 Save assets** — Option to automatically save update assets (e.g. APKs) to your chosen folder, during update process itself.

### 🎨 Interface & Experience

- **🫧 Optional Liquid Glass theme** — Translucent, refractive frosted glass theme throughout the app — letting underlying colors and content glow softly through while keeping text crisp and readable. Toggle it anytime in Appearance settings.
- **🌈 Per-app color theming** — Each app's detail page derives its color scheme from the app's own icon. Deep, accurate, and dark-mode safe. Toggle *Match app page to icon colors* in Settings.
- **🪄 Hero icon transition** — Tapping an app row animates its icon smoothly into the detail page. Swipe back and it returns the same way.
- **🎫 Rich, customizable app rows** - See app type, tracking source, author, version, and category tags at a glance. Choose between full text badges or minimal stacked color strips to keep your list clean and uncluttered. Direct / HTML sources show the site they came from.
- **✏️ Inline edit on detail page** — Edit any app's metadata directly from its detail page. An unsaved-changes guard prevents accidental data loss.
- **⚙️ View options on Apps tab** — Grouping, sort order, and other organization controls live on the Apps tab itself (instead of separate settings page) so you can tune the list and see the result immediately.


## 🧭 Pioneered by ObtainX — now in Obtainium too

These features were also built from ground up and first released in ObtainX; and are now available in Obtainium too.

- **📦 Third-Party Installer Support** — Hand off updates to third-party installers like InstallerX or App Manager to review APK metadata (trackers, permissions, target SDK etc.) before installing (data hidden by stock installers). Essential for devices running under Google _Advanced Protection_. ObtainX also notices when the other installer has actually installed the update (from Android's own package-installed signal), so the new version shows up as soon as it lands, even when the installer finishes in the background. Obtainium adopted this completion tracking in v1.6.16, crediting ObtainX.
- **🏪 APKMirror tracking** — APKMirror apps are track-only, yet the update action still takes you somewhere useful: the exact release page of the new version, with that release's changelog and download size, and the package ID picked up from the listing. Obtainium adopted this in v1.6.16, crediting ObtainX.
  - Feature still exclusive to ObtainX: Bulk import from device finds your apps on APKMirror too.
- **⚖️ Know the update size beforehand** — See the exact download size for every update - across supported stores - before you even hit the update button.
- **🛑 Stop download** — You can stop any ongoing download from the app, the notification, or the update queue.
- **🏷️ Category customization** — Pick an exact color (hex or hue slider) and rename a category so every app carrying it updates automatically.
  - Feature still exclusive to ObtainX: automatic black/white label text for readability at any color, and bulk edits that **merge** (add/remove) instead of overwriting each app's existing categories.
- **📐 Adaptive tablet, foldable & landscape layout** — On large screens the app list sits **side-by-side with the app's detail page**, so tapping or editing a row opens it in place rather than pushing a full screen. Obtainium adopted this two-pane app list later — but that one screen is as far as its tablet support goes.
  - Feature still exclusive to ObtainX: a genuinely complete tablet UI. A **navigation rail pinned on the left** (styled as a floating vertical glass pill in Liquid Glass mode) lets you jump between tabs from anywhere, and the **Apps, Settings, Add App, and Bulk Import** screens all reshape into **resizable two-pane** layouts — drag the divider handle between panes to adjust their width. In Obtainium, every screen except the apps list currently retains its single-pane phone layout.
- **💫 Material 3 Expressive throughout** — Full M3 Expressive treatment across every screen: cards, fluid animations, expressive sliders, FAB and controls that feel like one product.
- **🔎 Live search bar** — An on-page search bar with the list filtering live as you type (Obtainium originally offered only the filter sheet).
  - Feature still exclusive to ObtainX: Obtainium's search bar scrolls away with the apps list, so after scrolling down you must scroll to the top to reach it. ObtainX keeps a small search button pinned at the top (without wasting space), so you can jump into search from anywhere.
- **🗃️ Settings and form options in cards** — Settings are visibly grouped into labeled cards instead of one long wall of options.
  - Feature still exclusive to ObtainX: each section card is **collapsible** -  independently or collapse-all. And the per-app **Additional options** screen is sorted into categorized section cards, where Obtainium still shows one long, undifferentiated list.


## 🔧 Enhanced Features

Optimizations made to legacy Obtainium features.

- **🧠 Smarter version status** — ObtainX handles harmless version label differences more intelligently, so you're only notified when there's genuinely something new. Six distinct states instead of a binary "update / up to date" pair: *up to date*, *update available*, *device is ahead*, *same version shown differently*, *genuinely unclear* and *Not installed*.

- **🎯 Add App — three paths, one screen** — URL, Search, and From Device are all on one screen under a segmented control. Search results load inline alongside store chips — no floating sheets, no separate screens. New searches can be started without needing to go back-n-forth. 

- **🔭 Track-only source improvements** — Shows installed version from the device when the package ID is known. The Update button opens the concrete release page, not just the app listing. In Obtainium, if the wrong package ID is fetched (or none at all), the app shows as "not installed" forever and update notifications never work right — with no way to fix it. ObtainX surfaces this clearly and lets you **edit the package ID directly from the app page**, instantly restoring correct install detection and update tracking.

- **🔖 Powerful, live filtering** — ObtainX rebuilds Obtainium's basic filter into a powerful tool. Filters like up-to-date, installed and track-only become **three-state** (include / exclude / off) instead of simple on/off toggles, and categories can be **included or excluded** and matched by **Any or All** — where Obtainium only lets you *include* categories, matched as "any." The apps list **updates live** as you change options, with no apply step required. Active filters also appear as dismissible **chips** at the top: tap one to clear just that filter.

- **🎛️ Total theme customization** — You control the theme (system, light, dark, AMOLED), color (Material You, presets or any HEX), palette, color shading intensity, gradient, progressive blur, optional Liquid Glass effects, roundness of UI corners, UI scale, and more. It's not just an afterthought - it's a full blown theme engine. Make it yours. 

- **📝 Richer Markdown changelogs** — Release notes render inline screenshots, styled GitHub alert callouts (*Note*, *Tip*, *Important*, *Warning*, *Caution*), subscripts, and clean code text selection — including historical changelogs saved in Update History.

- **🗄️ Richer app list grouping** — Group by source (Obtainium adopted in July 2026), app type (user/system/privileged), or **update status** (update available, newer on device, same version, not installed  etc.) A separate level of intelligent grouping for "Updates", "non-installed" and "track-only" apps.

---

## 🖼️ Screenshots

<table>
<tr>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/01_apps.jpg" alt="All Apps Page" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/02_view_opts.jpg" alt="View Options: Sorting & grouping" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/03_filters.jpg" alt="Live Filters" width="300" /><br />
</td>
</tr>
<tr>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/04_app.jpg" alt="Individual App Page" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/05_edit.jpg" alt="Editing App Details" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/06_import_export.jpg" alt="Backup apks, icons, and settings" width="300" /><br />
</td>
</tr>
<tr>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/07_add_apps.jpg" alt="Several ways to add new apps" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/08_bulk_add.jpg" alt="Bulk Import from Device" width="300" /><br />
</td>
<td width="33%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/09_settings.jpg" alt="Modern Settings Page, custom category colors" width="300" /><br />
</td>
</tr>
</table>

<table>
<tr>
<td width="50%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/tablet_01_apps.jpg" alt="All Apps Page" width="450" /><br />
</td>
<td width="50%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/tablet_02_view_opts.jpg" alt="View Options: Sorting & grouping" width="450" /><br />
</td>
</tr>
<tr>
<td width="50%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/tablet_03_add.jpg" alt="Bulk Import from Device" width="450" /><br />
</td>
<td width="50%" align="center" valign="top">
<img src="./fastlane/metadata/android/en-US/images/phoneScreenshots/tablet_04_settings.jpg" alt="Modern Settings Page, custom category colors" width="450" /><br />
</td>
</tr>
</table>


## 🎥 Screenrecords

<table>
<tr>
<td width="33%" align="center" valign="top">
<video src="https://github.com/user-attachments/assets/e34820a8-6d25-4f9b-831c-9446d69fc459" width="300" controls muted></video>
</td>
<td width="33%" align="center" valign="top">
<video src="https://github.com/user-attachments/assets/24399a36-afb9-4955-944f-c0f3e3f093ac" width="300" controls muted></video>
</td>
<td width="33%" align="center" valign="top">
<video src="https://github.com/user-attachments/assets/72c4d23e-7371-4fbd-9bc5-84a51ce54a78" width="300" controls muted></video>
</td>
</tr>
</table>

## 🤝 Contributing

Contributions are welcome — bug reports, feature suggestions, translations, and pull requests. Before opening an issue or PR, please read [CONTRIBUTING.md](docs/CONTRIBUTING.md) for setup instructions, branch rules, code conventions, and project governance.

## Original Obtainium

ObtainX is a fork of Obtainium, licensed under [GPL-v3](LICENSE.txt). 

Read the original Obtainium [README here](https://github.com/ImranR98/Obtainium/blob/main/README.md).

## ➕ More Apps

<table>
  <tr>
    <td width="33%" align="center">
      <a href="https://github.com/bikram-agarwal/Remember">
        <img src="docs/assets/feature_remember.jpg" alt="Remember feature graphic" width="100%">
      <b>Remember</b></a><br/>
      <sub>Notes, tasks, and reminders that keep coming back until they are done.</sub>
    </td>
    <td width="33%" align="center">
      <a href="https://github.com/bikram-agarwal/FilePipe">
        <img src="docs/assets/feature_filepipe.jpg" alt="FilePipe feature graphic" width="100%">
      <b>FilePipe</b></a><br/>
      <sub>Your files, your rules. Automatically sort and move media with smart rules.</sub>
    </td>
    <td width="33%" align="center">
      <a href="https://github.com/bikram-agarwal/TagShelf">
        <img src="docs/assets/feature_tagshelf.jpg" alt="TagShelf feature graphic" width="100%">
      <b>TagShelf</b></a><br/>
      <sub>Tag-first local media organizer for Windows. Batch-edit native tags and ratings.</sub>
    </td>
  </tr>
</table>

---

<p align="center">
  <!-- Stack / Technical Chips -->
  <img alt="Android API" src="docs/assets/badge_android_api_21.svg"/>
  <img alt="Flutter" src="docs/assets/badge_flutter.svg"/>
  <img alt="Dart" src="docs/assets/badge_dart.svg"/>
  <img alt="Material You" src="docs/assets/badge_material_you.svg"/>
  <br/>
  <!-- Dynamic Lines of Code Badge -->
  <img alt="Lines of Code" src="https://img.shields.io/endpoint?url=https%3A%2F%2Ftokei.kojix2.net%2Fbadge%2Fgithub%2Fbikram-agarwal%2FObtainX%2Flines&style=for-the-badge&color=aeff4d&labelColor=4b731a&label=Lines%20of%20code"/>
  <!-- Forks -->
  <a href="https://github.com/bikram-agarwal/ObtainX/network/members"><img alt="Forks" src="https://img.shields.io/github/forks/bikram-agarwal/ObtainX?color=DAA520&style=for-the-badge&labelColor=664D0F"/></a>
  <!-- Stars -->
  <a href="https://github.com/bikram-agarwal/ObtainX/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/bikram-agarwal/ObtainX?color=ffff00&style=for-the-badge&labelColor=a1a116"/></a>
  <a href="https://github.com/bikram-agarwal/ObtainX/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/bikram-agarwal/ObtainX/total?color=00bcd4&style=for-the-badge&labelColor=006064"/></a>
  <br/>
  <!-- Distribution Badges -->
  <a href="https://github.com/bikram-agarwal/ObtainX/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/bikram-agarwal/ObtainX?color=57606A&include_prereleases&logo=github&style=for-the-badge&labelColor=24292F"/></a>
  <a href="https://f-droid.org/packages/dev.bikram.obtainx"><img alt="F-Droid" src="https://img.shields.io/f-droid/v/dev.bikram.obtainx?color=42A5F5&logo=FDROID&style=for-the-badge&labelColor=1976D2"/></a>
  <br/>
  Made with ❤️ by Bikram Agarwal
</p>

