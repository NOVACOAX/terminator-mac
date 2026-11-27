# Terminator

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-lightgrey)

**See what's heating your Mac, holding your ports and keeping it awake, and terminate it.**

Activity Monitor tells you that "Google Chrome" is busy. Terminator tells you which tab. It tells you which program is holding port 3000, which `caffeinate` is stopping your Mac from sleeping and which Claude Code session started it, and it puts an "End" button on every row.

It lives in your menu bar, opens into a small window when you want the detail, and stays out of the way the rest of the time.

<p align="center">
  <img src="docs/screenshots/overview.png" alt="The Overview: heat, CPU and memory, then one card each for Chrome, VS Code, Claude, Sleep, Ports, Runs and everything else" width="760">
</p>

## What it does

- **Overview.** Heat, CPU and memory at a glance, with one card per area showing its total and its single worst item.
- **Chrome, per tab.** Every open tab with its title and address, and a Close button. A small companion extension makes this possible, and "Measure tabs" fills in memory and CPU per tab when you ask for it.
- **VS Code.** Extension hosts, language servers, terminals and helpers, named instead of lumped together as "Code Helper".
- **Claude.** The Claude desktop app's processes and every Claude Code session (desktop app, VS Code or terminal) by folder, with the commands each one is running.
- **Ports.** Every listening port with its owner, folder, who launched it, uptime, CPU, memory and connections, and a Kill button. Shows which ports other devices on your network can reach.
- **Sleep.** Every power assertion that keeps the Mac awake. A `caffeinate` is traced to the Claude Code session that started it, and whether that session is still alive.
- **Runs.** Commands started with `term` (yours or Claude's), live, with their output. They disappear a few seconds after they finish.
- **Notifications** for a `caffeinate` nobody owns and for sustained heat, each with a button to deal with it. All switchable.

Nothing is ever killed automatically. Every action is a click of yours.

<p align="center">
  <img src="docs/screenshots/sleep.png" alt="The Sleep section listing what keeps the Mac awake" width="48%">
  <img src="docs/screenshots/runs.png" alt="The Runs section listing live commands started with term" width="48%">
</p>

<p align="center">
  <img src="docs/screenshots/menubar.png" alt="The menu bar popover: heat, the top three culprits with Kill buttons, and what keeps the Mac awake" width="340">
</p>

## Install

1. Download `Terminator-<version>.zip` from the [latest release](https://github.com/NOVACOAX/terminator-mac/releases/latest) and unzip it.
2. Drag `Terminator.app` into your Applications folder.
3. Open it. The first time, macOS will refuse, because the app is not signed with a paid Apple Developer certificate (see [Why is it unsigned?](#faq)). Do any one of these:
   - **Right-click** `Terminator.app` and choose **Open**, then **Open** again; or
   - open **System Settings, Privacy & Security**, scroll down and click **Open Anyway** next to Terminator; or
   - in Terminal: `xattr -dr com.apple.quarantine /Applications/Terminator.app`

You only have to do this once. Each release publishes a `.sha256` file next to the zip if you want to check your download (`shasum -a 256 -c Terminator-<version>.zip.sha256`).

Requires macOS 15 or later. The download is a universal build and runs on Apple silicon and Intel Macs.

## First-run setup

The first time it opens, Terminator shows a Setup screen. Every step is optional and you can come back to it from Settings.

<p align="center">
  <img src="docs/screenshots/setup.png" alt="The Setup screen with steps for notifications, the command-line tool and the Claude Code integration" width="420">
</p>

1. **Notifications.** Lets Terminator warn you about a stuck `caffeinate` or sustained heat.
2. **Command-line tool.** Copies `term` and `terminator-awake` into `~/Library/Application Support/Terminator/bin` and links them into `~/.local/bin` (see [`term`](#the-term-command)). Claude Code uses the copies, so moving or deleting the app cannot break Claude's commands; a newer app refreshes them when it starts. Make sure `~/.local/bin` is on your `PATH` for Terminal; Setup tells you if it is not.
3. **Claude Code** (only shown if you use it). See [the Claude Code integration](#claude-code-integration).
4. **Chrome extension.** See below.

## The Chrome companion extension

Without the extension Terminator still shows Chrome's processes, but it cannot tell you which tab is which. With it you get tab titles and addresses, a Close button, and on-demand memory and CPU per tab. It works in any Chromium browser (Chrome, Brave, Edge, Arc), and several can be connected at once: their tabs show up together and **Close** goes to the right browser.

1. In Setup (or Settings) click **Copy folder path** (or **Show in Finder**). Terminator keeps the extension in `~/Library/Application Support/Terminator/Chrome Extension` and updates it when the app updates; reload it in `chrome://extensions` afterwards.
2. Open `chrome://extensions` (or `brave://extensions`, `edge://extensions`) and turn on **Developer mode**.
3. Click **Load unpacked**, press **⌘⇧G**, paste the path and press Return. Its ID should end in `…dapi`, the same for everyone.
4. Repeat in each browser profile you use. Terminator's Settings shows when the extension is connected.

The extension only asks for `tabs`, `debugger` and `alarms` (to reconnect after Terminator restarts), has no access to page contents, and talks only to Terminator on your own Mac (`127.0.0.1`). Measuring briefly attaches the browser's debugger to each tab to read its numbers, so your browser shows its "is debugging this browser" bar for a few seconds. That is expected, and only happens while the Chrome section is open (once a minute) or when you click **Measure tabs**. Details are in [`extension/README.md`](extension/README.md).

## The `term` command

`term` runs a command and shows its output in your terminal exactly as usual, while also streaming it to Terminator's Runs section so you can watch it, see what it uses and kill it.

```sh
term npm run dev              # a dev server: output in your terminal and in Terminator
term make -j8 && echo built   # exit codes pass through, so && and || still work
term python3 -m http.server   # now Ports can show this server's full output too
```

It is transparent: with a terminal attached you get the real colours and interactivity, with a pipe you get byte-for-byte the same output as without it, Ctrl-C and exit codes pass through, and it works fine when Terminator is not running. Finished runs clear themselves a few seconds after they end, and their log files are deleted automatically.

## Claude Code integration

This is optional and off until you turn it on from Setup or Settings. It first shows you exactly what will change.

**What it changes.** It edits `~/.claude/settings.json` (and nothing else of Claude's):

- *Run Claude's commands through `term`* sets `CLAUDE_CODE_SHELL_PREFIX` under `env` to `~/Library/Application Support/Terminator/bin/term-claude` (a link to `term`; Claude Code needs a prefix without arguments, or its MCP servers cannot start). Every command Claude runs in the desktop app, the VS Code extension or the CLI then shows up live in Runs, grouped by session. Claude gets the same output and exit codes. If you already have your own `CLAUDE_CODE_SHELL_PREFIX`, Terminator leaves it alone and tells you.
- *Keep my Mac awake while Claude works* adds small hooks (`UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Stop`, `SessionEnd`) that call `terminator-awake`. Each session gets its own `caffeinate`, tied to that session, which ends when the session ends, when the turn finishes, or after an idle limit (15 minutes by default, adjustable) so an interrupted turn cannot keep your Mac awake forever. Finite background commands (builds, tests) keep it awake until they finish (for at most 4 hours each); servers listening on a port, hooks and MCP servers do not. If you already have `caffeinate` hooks, Terminator offers to replace them and keeps a backup. Your other hooks are never reordered or changed.

**Safety.** The file is backed up next to itself (`settings.json.terminator-backup-<timestamp>`) before every change, your existing content and key order are kept, and Terminator records exactly what it added (if that record cannot be saved, the settings are left untouched). Terminator will not turn an option on unless the command-line tool is installed, and if the tools your settings point at go missing it says so and offers **Repair**.

**How to undo.** Untick the options in Setup or Settings. That removes exactly what was added and puts back any hooks it replaced. You can also restore a backup by hand. Do this before uninstalling the app.

## Privacy

Everything stays on your Mac. Terminator makes no network connections of its own: no analytics, no crash reporting, no update check. The Chrome extension talks only to the app over `127.0.0.1`, and the app only accepts that connection from the extension itself. Run output and state live in `~/Library/Application Support/Terminator` and clear themselves.

## Footprint

Terminator is meant to be light, since an app that diagnoses heat should not cause any. Measured on an Apple silicon Mac with the window open and the machine otherwise busy: about **1.8% CPU** on average and **40 to 90 MB** of memory (less with only the menu bar). The release build is about 7 MB on disk and the download is about 3.5 MB.

## Uninstall

1. Turn the Claude Code integration **off** first (Setup or Settings), so your Claude settings are restored.
2. Quit Terminator from its menu bar item and delete `Terminator.app`.
3. Remove the links: `rm ~/.local/bin/term ~/.local/bin/terminator-awake` (Setup's **Remove** button does this too, and also deletes the copies once the Claude Code integration is off).
4. Delete its data: `rm -r ~/Library/Application\ Support/Terminator`.
5. Remove the companion extension from your browser's extensions page.

## Build from source

You need macOS 15 or later and Xcode (or the Swift 6 toolchain).

```sh
git clone https://github.com/NOVACOAX/terminator-mac.git
cd terminator-mac
swift build            # debug build of everything
swift test             # run the tests
scripts/build-app.sh   # assembles build/Terminator.app
```

`scripts/build-app.sh --release` builds the universal, stripped, ad-hoc signed app that releases ship. Set `TERMINATOR_ARCHS=arm64` for an Apple-silicon-only build.

## Contributing

Issues and pull requests are welcome. After cloning, run `scripts/setup-dev.sh` once. It turns on the repo's git hooks and prints how to sign your own dev builds with a local certificate (`TERMINATOR_SIGN_IDENTITY`) so macOS permissions survive rebuilds. Please run `swift test` before sending a change.

### Release process

Releases are built by GitHub Actions ([`.github/workflows/release.yml`](.github/workflows/release.yml)). Every push to `main` runs the tests and then `scripts/release.sh`, which, if `v<VERSION>` is not yet on GitHub, builds the universal ad-hoc signed app, zips it, writes the SHA-256 and runs `gh release create` with the matching section of [`CHANGELOG.md`](CHANGELOG.md) as the notes. To cut a release, bump `VERSION`, add a `## <version>` section to the changelog and push to `main`. To rebuild the current release, run the workflow by hand with **replace** ticked. `scripts/release.sh --dry-run` shows locally what it would publish. With the hooks enabled, the `pre-push` hook also builds the release app before `main` is pushed, so a broken build never reaches GitHub.

Only `main` is pushed to this repo; work happens in forks and pull requests.

## FAQ

**Why is it unsigned?** Signing and notarising a Mac app needs a paid Apple Developer account. This is a free hobby project, so releases are ad-hoc signed only, which is why macOS asks you to approve it on first open. The source is all here and you can build it yourself.

**Why does Chrome show a "debugging" bar when I click Measure tabs?** Chrome does not offer extensions a way to read per-tab memory and CPU. The only route is its debugger interface, and Chrome flags that with a bar. It appears only while a measurement runs (a few seconds): once a minute while Terminator's Chrome section is open, or when you click the button.

**Does it run on Intel Macs?** Yes. Releases are universal (Apple silicon and Intel). It needs macOS 15 or later.

**Will it slow my Mac down or kill things on its own?** No. It samples lightly (every couple of seconds with the window open, slower otherwise) and never ends anything without your click.

**Does it work without Claude Code or Chrome?** Yes. The heat, ports, sleep, VS Code and Runs parts work on their own, and the Claude and Chrome parts simply stay empty.

**Is it related to the Terminator films?** No. It is not affiliated with or endorsed by the Terminator film franchise or its rights holders. The name is just the verb.

## License

[MIT](LICENSE).
