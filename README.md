# Latch

A keyboard launcher for macOS. It ranks apps by text relevance plus a bounded boost from the apps you actually use and what you picked for each query. It also opens System Settings panes, pastes emoji (`:heart`), calculates (`1+4`) and converts currency (`100 usd to aud`), units (`5 km to mi`) and time zones (`3pm sydney in london`).

## Build and run

Requires Xcode 16 or later and macOS 14 or later. No third-party dependencies.

```sh
make install    # build Release, sign, copy to /Applications and launch
make test       # unit tests; `make test-release` also runs the latency targets
make fresh      # first launch as if newly downloaded; history is moved aside
make restore    # bring the history from the last `make fresh` back
```

Signing uses the "Apple Development" identity of team FJBJWD9MD8 (`project.yml`). A stable signature keeps Accessibility access across rebuilds.

`project.yml` is the source of truth for the project file. After adding or removing files, run `xcodegen generate`.

Tests:

```sh
xcodebuild -project Latch.xcodeproj -scheme Latch -derivedDataPath build/dd test
# latency targets only run optimized:
xcodebuild -project Latch.xcodeproj -scheme Latch -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath build/dd test
```

The first launch shows a short welcome tour. It is in the menu bar menu afterwards.

Latch runs as a menu bar agent; it shows a Dock icon only while the welcome tour or Settings is open. The default shortcut is ⌘Space, which Spotlight also uses: turn off "Show Spotlight search" in System Settings > Keyboard > Keyboard Shortcuts > Spotlight, or pick another shortcut. Settings and the tour both warn while the two clash. Settings are under the menu bar icon or ⌘, while the panel is open, and include a compact panel width.

## Use

| Key | Action |
|---|---|
| ⌘Space (default) | Open or close the panel |
| ↑ ↓ | Move the selection |
| ↩ | Open the selected app or pane, paste the selected emoji, or copy the answer |
| ⌘1-⌘9 | Open that row |
| ⎋ | Close and return focus to the previous app |
| → | Actions for the selected result: Reveal in Finder, Copy Path, Quit, Large Type… (← or ⎋ to go back) |
| ⌘↩ | Reveal the selected app or file in Finder |
| ⌘L | Show the selected result in Large Type |
| ⌘Y | Quick Look the selected app or file (⎋ or ⌘Y closes it) |
| ⌘C | Copy the selected result's path, answer, emoji or URL |
| `:` + text | Search emoji |
| `g`, `ddg`, `gh`, `yt`, `wiki`, `maps` + terms | Web search. Edit or add searches in Settings; Google is offered when nothing else matches |
| `sleep`, `lock`, `restart`, `shut down`, `log out`, `empty trash`, `eject`, `quit all`, `quit <app>`, `force quit <app>`, `dark mode`, `hide others`, `show desktop`, `mute` | System commands. Restart, shut down, log out, empty trash, quit all and force quit need a second ↩ |
| `1+4`, `200 + 10%`, `sqrt(2)` | Calculate |
| `100 usd to aud`, `€20`, `50 gbp` | Convert currency (to your local currency if no target) |
| `5 km to mi`, `70f`, `1.5 gb in mb`, `6 ft in m` | Convert units. A unit alone converts to its usual counterpart (km and mi, kg and lb, °C and °F) |
| `time in london`, `3pm london`, `3pm sydney in nyc`, `5pm to tokyo` | Time zones. `3pm london` is London's 3pm in your time; `5pm to tokyo` is your 5pm in Tokyo |

Pasting emoji into other apps needs Accessibility access (System Settings > Privacy & Security > Accessibility). Without it the emoji is copied to the clipboard. A debug build is re-signed on every build, so macOS may ask again after rebuilding.

## How ranking works

- **Text relevance** comes in tiers: exact name or alias, prefix, word prefix ("code" in Visual Studio Code), acronym ("vsc"), substring, one typo for queries of 4+ letters ("pirtunl"), then fuzzy. Matching ignores case, diacritics and width, and covers localized names (for example "Print Centre" in en-AU), bundle names, file names and your aliases.
- **Usage** is a decayed count per app with a 7-day half-life. A launch from Latch counts 1, and switching to an app any other way counts 0.5. A launch and the activation it causes count once, and repeated switching within 10 minutes counts once.
- **The usage boost is capped at 180 points.** That is enough to reorder matches in the same or a neighbouring tier ("pri" across Pritunl and Print Centre, "code" across Codeshot and Visual Studio Code). It cannot lift a fuzzy match over a prefix match, or anything over an exact name. See `Ranking.maxUsageBoost` and the tier constants in `Matcher`.
- **Query memory** remembers which result you picked for each query and its prefixes (14-day half-life), so after picking Pritunl from `p` a couple of times, `p` opens it. This boost is capped at 150 points, with the same tier limits.
- Usage, query memory, the index, aliases and icons are stored in `~/Library/Application Support/Latch`. Reset usage in Settings clears both.
- Search and ranking never use the network. Besides the widgets you add (below), the only request Latch makes is for exchange rates, when you type a conversion and the cached rates are over 12 hours old: one GET of a public file from the [fawazahmed0 currency API](https://github.com/fawazahmed0/exchange-api) (public domain), with no data about you. Offline, it uses the cached rates.

## Widgets

Up to three tiles above the suggestions while the search is empty (Settings > Widgets). They show cached values and refresh in the background, so they never slow opening the panel. Nothing is fetched until you add one.

- **Weather**: [Open-Meteo](https://open-meteo.com) for the city you set, every 30 minutes. Only the city name and its coordinates are sent.
- **GitHub activity**: your latest push, opened or merged pull request, or release, every 5 minutes, using a token you paste or your `gh auth login`.
- **Custom**: any HTTPS JSON endpoint, with an optional key sent in a header you choose. The key is stored in your Keychain. Templates pick what to show: `{data.status}` reads a value, `{count:data.sites}` counts a list, `{count:data.sites[online=true]}` counts matching items. A status template turns the tile's dot green or amber when it renders to the values you give, red otherwise. Clicking a tile opens its link.
- **Pulsewise**: a custom widget preset for `https://pulsewise.app/api/v1/summary`. Paste your Pulsewise API key.

## Files

Typing 3 or more letters also searches Spotlight's index of your home folder by name, so your Spotlight privacy exclusions apply. Up to 3 files are shown, below apps and commands: Spotlight answers in about 0.5-0.7 s on the development Mac (`mdfind` takes as long), so file rows arrive after the app rows and never move what Return opens. `~/Library` (except Google Drive and iCloud Drive), hidden folders, `node_modules`, `vendor`, Go module caches and the insides of bundles are left out.

Lock Screen has no public API: with Accessibility access Latch sends the system's ⌃⌘Q shortcut, otherwise it sleeps the displays. Restart, shut down and log out are Apple events to loginwindow, so apps can still cancel them. Empty Trash asks Finder and Toggle Dark Mode asks System Events; macOS asks you to allow each the first time.

Settings also has the shortcut, a compact panel width and an accent colour.

## Indexing

The index covers `/Applications`, `/System/Applications`, `~/Applications` and `/System/Library/CoreServices/Applications`, including nested folders up to 4 levels deep, plus System Settings panes from `/System/Library/ExtensionKit/Extensions`.

- Apps are keyed by bundle ID, so moves, renames and updates keep their history.
- Duplicate installs are all listed with their path, and the copy used last ranks first.
- At startup the persisted index is shown first, then reconciled against disk (one `stat` per bundle).
- FSEvents updates affected bundles incrementally. Dropped-event flags and waking from sleep trigger a full reconcile.
- Bundles still being copied (no executable yet, or Finder's 1984 copy marker) are retried with backoff.

## Measured latency

Apple M3 Pro, 36 GB RAM, macOS 27.2, Release build, single built-in display, other apps running. All figures are p95 unless noted.

| Path | Target | Measured | Method |
|---|---|---|---|
| Shortcut to focused, interactive panel | < 100 ms | **25.7 ms** (n=40, real ⌘E) / 16.9 ms (n=60, scripted) | Key event timestamp to panel key, field focused, first frame flushed |
| Keystroke to updated results (Latch's own handling) | < 20 ms | **2.3 ms** (n=6) / 2.0 ms (n=225, scripted) | Text change received to rows drawn |
| Ranking only, 156 real + 1,500 synthetic apps | < 20 ms | 13.7 ms (Debug, unoptimized) | `SearchLatencyTests` |
| Emoji ranking, 1,923 emoji | < 20 ms | 10.5 ms (Debug) | `SearchLatencyTests` |
| Install to visible, panel open with query typed | < 100 ms | **18.7 ms** (n=30) | Atomic rename into watched folder, in the running app |
| Install to visible, panel opened and query typed right after | < 100 ms | **43.3 ms** (n=30, max 91.9) | Same |
| Install to FSEvents callback | - | 11.2 ms (n=30) | Watcher delay on its own |
| Install to indexed (unit test) | - | 9.5 ms (n=40) | `IndexingTests.testInstallLatency` |

Keystroke latency measured from the key event's own timestamp was p95 48-67 ms with System Events keystrokes. Latch spends about 2 ms of that, and the rest is how System Events delivers synthetic keys. It has not been measured with a physical keyboard.

Benchmarks run the real panel code from launch arguments. Set `LATCH_STORAGE_DIR` so they never touch real history:

```sh
BIN=build/dd/Build/Products/Release/Latch.app/Contents/MacOS/Latch
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench open 60
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench typing
LATCH_STORAGE_DIR=/tmp/latch-bench LATCH_ROOTS=/tmp/apps $BIN --bench install /tmp/staging 30
LATCH_STORAGE_DIR=/tmp/latch-bench LATCH_ROOTS=/tmp/apps $BIN --bench select prit 5
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench query prit "Print Centre" ":heart"
LATCH_LATENCY_LOG=1 $BIN          # appends real open and keystroke timings to latency.log
```

`Tools/make_fixture_app.sh` builds launchable fixture apps for `select`. `swift Tools/make_icon.swift Latch/Assets.xcassets/AppIcon.appiconset` regenerates the app icon.

## Verified

- `prit` puts Pritunl first after 5 real launches through the panel, after an established Print Centre habit, and after a restart. `pri` flips from Print Centre to Pritunl as the habit changes. `Print Centre` and `print c` still put Print Centre first. Checked end to end with fixture apps, and in `RankingTests`.
- Launches through Latch count once (5 launches, 0 extra activations). Opening an app another way counts as an activation.
- A new app appears on an already active query without retyping. Rename, move, update, folder rename, delete, copy-in-progress and changes made while Latch was not running all leave the index correct (`IndexingTests`).
- Reduce Motion removes the slide and keeps a short fade. The field is key on the first frame either way. Increase Contrast and Reduce Transparency switch to an opaque surface with stronger borders and text.

## Not verified

- **Multiple displays.** Only one display was available. The panel opens on the screen holding the frontmost app's front window, falling back to the screen under the pointer (`ActiveScreen`).
- **Keyboard navigation and focus return with a physical keyboard.** Scripted HID tests showed the panel receiving arrows and Escape. A competing ⌘E hotkey (Tinycast) was taking focus during those runs, after which the panel was changed to activate Latch, Alfred-style. That change has not been re-run with real keys.
- **Emoji paste into another app,** which needs Accessibility access granted to the built app.

## Releasing

```sh
make release VERSION=0.2.0            # signed, notarized DMG, appcast and cask in build/release/0.2.0
make release VERSION=0.2.0 PUBLISH=1  # also creates the GitHub release
```

A release needs the Developer ID Application certificate, notarization credentials stored as
`latch-notary` (`xcrun notarytool store-credentials latch-notary --apple-id <id> --team-id FJBJWD9MD8`)
and the Sparkle signing key in the login keychain (`generate_keys --account latch`). The
public half of that key is `SPARKLE_PUBLIC_KEY` in `project.yml`; losing the private half means
existing installs can no longer verify updates.

Installed copies check `releases/latest/download/appcast.xml` once a day and offer the update.
`build/release/<version>/latch.rb` is the Homebrew cask for a tap repository.
