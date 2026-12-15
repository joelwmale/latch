# Latch

A keyboard launcher for macOS that learns which apps you actually open. Type `pri` often enough to mean Pritunl and it ranks Pritunl first, above Print Centre, so you can press Return without checking.

<img src="docs/apps.png" width="560" alt="Latch showing Pritunl first for the query pri">

It also opens System Settings panes, pastes emoji, calculates, and converts currency, units and time zones, all from the same field.

<img src="docs/emoji.png" width="400" alt="Emoji results for :heart"> <img src="docs/currency.png" width="400" alt="100 USD converted to AUD">

## Install

Download the DMG from [Releases](https://github.com/joelwmale/latch/releases/latest), open it and drag Latch to Applications. Requires macOS 14 or later.

The panel opens on the screen with the mouse, or on the screen with the active window if you choose that in Settings. Latch runs in the menu bar and checks for updates once a day. The first launch walks through the shortcut, Accessibility access and launch at login.

The default shortcut is ⌘Space, which Spotlight also uses. Turn off "Show Spotlight search" in System Settings > Keyboard > Keyboard Shortcuts > Spotlight, or pick another shortcut in Latch's Settings.

## Use

| Key | Action |
|---|---|
| ⌘Space | Open or close the panel |
| ↑ ↓ | Move the selection |
| ↩ | Open the app or pane, paste the emoji, or copy the answer |
| ⌘1-⌘9 | Open that row |
| ⎋ | Close and return to the previous app |
| → | Actions: Reveal in Finder, Copy Path, Quit, Large Type (← to go back) |
| ⌘↩ | Reveal in Finder |
| ⌘L | Large Type |
| ⌘Y | Quick Look |
| ⌘C | Copy the path, answer, emoji or URL |
| ⌘, | Settings |

| Type | Gets |
|---|---|
| `prit`, `vsc`, `pirtunl` | Apps and System Settings panes, by prefix, initials, or with one typo |
| `:heart` | Emoji, pasted into the app you were in |
| `1+4`, `200 + 10%`, `sqrt(2)` | Calculator |
| `100 usd to aud`, `€20` | Currency, to your local currency if no target is given |
| `5 km to mi`, `70f`, `1.5 gb in mb` | Units |
| `time in london`, `3pm sydney in nyc` | Time zones |
| `g`, `gh`, `yt`, `wiki`, `maps` + terms | Web search. Edit or add searches in Settings |
| `sleep`, `lock`, `restart`, `empty trash`, `quit slack`, `dark mode` | System commands |
| `sound`, or an output's name | Switch sound output. The current one is listed last; hide outputs you never use in Settings > Search |
| 3+ letters | Files from Spotlight's index of your home folder, below apps |

Restart, shut down, log out, empty trash, quit all and force quit need a second ↩.

Emoji paste and Lock need Accessibility access (System Settings > Privacy & Security > Accessibility). Without it, emoji are copied instead and Lock sleeps the displays. Empty Trash and Dark Mode ask once to control Finder and System Events.

## Widgets

Up to three tiles above the suggestions while the search is empty, added in Settings > Widgets. They show cached values and refresh in the background, so opening the panel never waits on them.

- **Weather** from [Open-Meteo](https://open-meteo.com) for a city you set. Only the city and its coordinates are sent.
- **GitHub** activity: your latest push, pull request or release, using your `gh` login or a token.
- **Custom**: any HTTPS JSON endpoint, with an optional key sent in a header you choose and stored in your Keychain. Templates pick what to show: `{data.status}` reads a value, `{count:data.sites[online=true]}` counts matching items, and a list path shows up to three items with their own status dots.
- **[Pulsewise](https://pulsewise.app)**: a custom widget preset. Paste your API key.

## Workflows

Workflows add your own keywords to Latch, in the spirit of Alfred's: an input you type, scripts in any language, and outputs that open, copy, paste or show the result. Each is a folder in `~/Library/Application Support/Latch/Workflows` with a `workflow.json`, so you can keep it in git and share it. Settings > Workflows imports and exports them as `.latchworkflow` files. An imported workflow stays off until you turn it on, because its scripts run with your permissions.

The format is in [docs/workflows.md](docs/workflows.md).

## Privacy

Search, ranking and history stay on your Mac, in `~/Library/Application Support/Latch`. Latch only goes online for:

- exchange rates, when you type a conversion and the cached rates are over 12 hours old, from the public-domain [currency API](https://github.com/fawazahmed0/exchange-api);
- the widgets you add;
- the workflows you add, which run their own scripts;
- the daily update check.

## How ranking works

- **Text match** comes in tiers: exact name or alias, prefix, word prefix ("code" in Visual Studio Code), initials ("vsc"), substring, one typo for 4+ letters, then fuzzy. Case, diacritics and localized names ("Print Centre" in en-AU) are handled.
- **Usage** is a count per app that halves every 7 days. A launch from Latch counts 1, switching to an app any other way counts 0.5, and a launch is never counted twice.
- **Query memory** remembers what you picked for each query and its prefixes, halving every 14 days, so `p` can come to mean Pritunl.
- **Both boosts are capped**, so they reorder close matches but never lift a fuzzy match over a prefix match, or anything over an exact name. See `Ranking.maxUsageBoost` and the tiers in `Matcher`.

Reset usage history in Settings > Search.

## Indexing

Latch indexes `/Applications`, `/System/Applications`, `~/Applications` and `/System/Library/CoreServices/Applications`, up to 4 folders deep, plus System Settings panes.

- Apps are keyed by bundle ID, so moves, renames and updates keep their history.
- The saved index loads at startup, then is checked against disk.
- FSEvents updates changed apps as they happen. Dropped events and waking from sleep trigger a full check.
- Apps still being copied are retried until they are complete.

## Building from source

Requires Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The only dependency is [Sparkle](https://sparkle-project.org), fetched by Swift Package Manager.

```sh
xcodegen generate
make install    # build Release, sign, copy to /Applications and launch
make test       # unit tests; `make test-release` also runs the latency tests
make fresh      # first launch as if newly downloaded; history is moved aside
make restore    # bring back the history `make fresh` moved aside
```

`project.yml` signs with team `FJBJWD9MD8`. To build your own copy, change `DEVELOPMENT_TEAM` to your team. A stable signature keeps Accessibility access across rebuilds.

`project.yml` is the source of truth for the Xcode project: run `xcodegen generate` after adding or removing files.

## Performance

Apple M3 Pro, Release build, p95.

| Path | Target | Measured |
|---|---|---|
| Shortcut to focused panel | < 100 ms | 25.7 ms |
| Keystroke to updated results | < 20 ms | 2.3 ms |
| New app installed to visible, panel already open | < 100 ms | 18.7 ms |
| New app installed to visible, panel opened right after | < 100 ms | 43.3 ms |

File results depend on Spotlight, which takes about 0.5-0.7 s, so they arrive after the app rows and never change what ↩ opens.

Benchmarks run the real panel from launch arguments. Set `LATCH_STORAGE_DIR` so they never touch your history:

```sh
BIN=build/dd/Build/Products/Release/Latch.app/Contents/MacOS/Latch
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench open 60
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench typing
LATCH_STORAGE_DIR=/tmp/latch-bench LATCH_ROOTS=/tmp/apps $BIN --bench install /tmp/staging 30
LATCH_STORAGE_DIR=/tmp/latch-bench $BIN --bench query prit "Print Centre" ":heart"
LATCH_LATENCY_LOG=1 $BIN    # logs real open and keystroke timings to latency.log
```

## Releasing

```sh
make release VERSION=0.3.0            # signed, notarized DMG, appcast and cask in build/release/0.3.0
make release VERSION=0.3.0 PUBLISH=1  # also creates the GitHub release
```

A release needs:

- the Developer ID Application certificate;
- notarization credentials stored as `latch-notary` (`xcrun notarytool store-credentials latch-notary --apple-id <id> --team-id FJBJWD9MD8`);
- the Sparkle signing key in the login keychain (`generate_keys --account latch`). Its public half is `SPARKLE_PUBLIC_KEY` in `project.yml`. Losing the private half means existing installs can no longer verify updates.
