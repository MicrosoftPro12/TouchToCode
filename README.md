# TouchToCode

**English** | [简体中文](README.zh-CN.md)

> **Unpolished and experimental.** A side project, built quickly and tested lightly. Expect rough
> edges, missing pieces, and changes without notice. It uses a private macOS API for the Touch Bar
> and reads undocumented data from Claude Code and Codex, so an update to either can break it.
> Use it at your own risk, and keep your tools' own permission prompts as the safety net.

Claude Code and Codex usage on the MacBook Pro Touch Bar: context %, and the 5-hour and weekly
limits with reset countdowns, for every place the tools run (this Mac, Docker, SSH hosts).
It can also answer permission prompts from the bar.

Status: works with real Claude Code and Codex sessions, on a physical Touch Bar (an Intel MacBook
Pro on Ventura) and in Xcode's Touch Bar simulator. Remote machines are tested with Docker Desktop.

Not affiliated with or endorsed by Anthropic or OpenAI. Claude Code and Codex are their products.

## Requirements

- Runs on macOS 12 Monterey or later (Intel or Apple Silicon). The Touch Bar needs a 2016–2020
  MacBook Pro; elsewhere, use Xcode's Touch Bar simulator.
- Building needs Xcode 15 or later (Swift 5.9), which covers Ventura.
- A build copied from another Mac is ad-hoc signed, so macOS blocks it the first time: right-click
  the app ▸ Open, or run `xattr -dr com.apple.quarantine TouchToCode.app`. Accessibility (for the
  permission switch) has to be granted again on each Mac and after each rebuild.

## Build and run

```sh
make            # universal (arm64 + x86_64) build/TouchToCode.app
make test       # unit tests
make run        # build and open
```

The app has no Dock icon. It adds a menu bar item and a Control Strip item: Claude's starburst
`✻`, gray when idle, amber when a session needs you, and while any session works it animates and
breathes gray → white → gray (Codex's 2-second rhythm). Tap it for the full bar:

- **Overview:** one button per source; slide it when there are more than fit. Tap one to open
  its page.
- **Source page:** swipe or tap › to move between sources. ✕ goes back to the Overview; ✕ on the
  Overview closes the bar.

How numbers are shown is set in Settings ▸ General (`usageDisplay` in `~/.touchtocode/config.json`):

| Value | Shows |
|---|---|
| `"agent"` (default) | each tool's own way: Claude pages **used**, Codex pages **left** (`80% left`) |
| `"remaining"` | everything as what's left |
| `"used"` | everything as what's used |

It also picks when values turn yellow or red:

| Rule | Yellow | Red | Used by |
|---|---|---|---|
| Claude's own | 75% used | 90% used | Claude pages with `"agent"`; everything with `"used"` |
| Codex's own | 15% left | below 15% left | Codex pages with `"agent"` |
| Remaining | 20% left | 10% left | everything with `"remaining"` |

Changes apply at once.

No Touch Bar on this Mac? Use Xcode's simulator: **Xcode ▸ Window ▸ Touch Bar ▸ Show Touch Bar**.

## Desktop window

No Touch Bar, or want it on screen too? The desktop window mirrors the Touch Bar in a floating,
translucent panel (Liquid Glass on macOS 26+), top-right by default:

- Open it by clicking the menu bar icon (right-click opens the menu), with **⌃⌥Space**, or from the
  Touch Bar Overview. Close it yourself: ☰ goes to the Overview, ✕ there closes it.
- › (or ← → after clicking it) moves between sources. Drag it anywhere; it remembers the spot.
- A permission ask grows the window to show the request with Deny / Terminal / Allow, and jumps to
  the asking session. If the window was closed, it appears from a small ✻ bubble and goes away
  again after you answer.
- Keys (set your own, with combinations, in Settings ▸ Desktop): hold **Return** 5 s to approve,
  hold **Esc** 2 s to deny, or press Esc to hide the window when nothing is asking. While an ask is
  showing these work from **any app**, and other apps don't get those keys until it's answered.
  The hold is what keeps typing elsewhere from answering: a quick Return, or vim's Esc before `:wq`,
  does nothing. Each has its own hold time (approve: instant / 3 / 5 s, deny: instant / 1 / 2 / 3 s);
  an action set to instant is a single press and only works with the window focused.
- **Pop-up style** for asks while the window is closed: Bubble (✻ grows into the window), Fluent
  (✻, then an "Asking…" banner, then the window), Notification and Drop down (slide in from the
  nearest screen edge), Fade, Instant. The window grows away from the screen corner you drag it
  to (top-right: left, then down). Reduce Motion makes every style a fade.
- Settings ▸ Desktop: background (how dark the glass is), pop-up style, how long the bubble
  stays, shortcuts, hold times, reset position.

## Releases

GitHub Actions (`.github/workflows/build.yml`) tests and builds the universal app for version tags,
pull requests, and on demand (Actions ▸ Build ▸ Run workflow); the zipped app is attached to each run. Pushing a version tag
publishes a GitHub Release with `TouchToCode-<version>.zip` and its SHA-256:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

Locally, `make zip VERSION=0.2.0` builds the same zip in `build/`.

## Settings

Menu bar item ▸ **Settings…** (⌘,), so nothing needs editing by hand:

- **General:** usage numbers, language, [enhanced display](#enhanced-display-experimental),
  Claude's cache countdown, Claude verbs.
- **Desktop:** the [desktop window](#desktop-window): opacity, shortcuts, hold times.
- **Permissions:** the experimental permission switch, with Accessibility status.
- **Hooks:** install or remove the hooks for Claude Code and/or Codex, **everywhere** or in **one
  project** (pick its folder). Project installs are personal: Claude's `.claude/settings.local.json`
  and Codex's `.codex/hooks.json`, both added to the repo's `.git/info/exclude`. Your own hooks
  stay, an existing Claude status line keeps working (chained), and each file is backed up once
  (`.ttc-backup`). Also: install `ttc` (the app carries its own copy) and copy setup snippets.
- **Devices:** every place the app has seen reports from: give it a display name, change the page
  order, hide it, or forget it.
- **Remote:** [SSH machines and Docker containers](#remote-machines-and-docker), with Edit for a
  machine's name, port or container address.
- **Connection:** port and token (restart to apply).
- **Clean Up:** remove what TouchToCode added: hooks (everywhere and in projects), remote machines,
  `ttc`, backups and its own data, one at a time or everything at once. Files go to the Trash.

Changes are saved to `~/.touchtocode/config.json` and apply at once.

## Try it without Claude Code or Codex

```sh
scripts/mock-feed.sh demo    # 4 fake sources
scripts/mock-feed.sh grow    # Claude context climbs into amber and red
scripts/mock-feed.sh idle    # stop the animations
scripts/mock-feed.sh state   # what the app would show, as JSON
scripts/mock-feed.sh end     # end the mock sessions
```

These go through the real collector (`collectors/ttc`), like hooks do; run `demo` first:

```sh
scripts/mock-feed.sh tool claude Bash "npm test"   # a tool starts (enhanced display)
scripts/mock-feed.sh tasks codex 2 5               # a task list, 2 of 5 done
scripts/mock-feed.sh agents claude 2               # two subagents start (0 stops them)
scripts/mock-feed.sh compact claude                # compaction starts
scripts/mock-feed.sh ask long                      # a permission ask (bash, long, edit, plan, codex)
scripts/mock-feed.sh answer allow                  # answer it (app started with TTC_DEBUG=1)
scripts/mock-feed.sh story codex                   # a whole turn in ~30 s
```

## Connect Claude Code and Codex

Easiest: Settings ▸ **Hooks** ▸ Install Hooks (everywhere or one project). By hand:

1. Settings ▸ **Install ttc** (or `make collectors`) installs `~/.touchtocode/bin/ttc`.
2. Menu bar item ▸ **Copy Claude Code Setup**, and merge it into `~/.claude/settings.json`.
   If you already have a `statusLine`, keep it by setting `TTC_CHAIN_STATUSLINE` to its command.
3. Menu bar item ▸ **Copy Codex Setup**, and put it in `~/.codex/hooks.json`. Approve the new
   hooks once in Codex.

Docker or SSH: see [Remote machines and Docker](#remote-machines-and-docker), which sets it up
for you.

## Remote machines and Docker

Settings ▸ **Remote** keeps a list of places where Claude Code or Codex run, besides this Mac:

- **SSH:** a host from `~/.ssh/config` or `user@host`. It uses your own SSH keys and config
  (`BatchMode`), never asks for or stores a password. **Set Up** copies `ttc` over and installs the
  hooks there (same merge and one-time backup as at home). **Connect** keeps a reverse tunnel open
  so the hooks reach this Mac, and reconnects if it drops.
- **Docker:** a running container on this Mac (pick it from the list, or type `user@container` to
  run as that user). Set Up and Remove run the same steps through `docker exec`; no tunnel is
  needed, since containers reach the Mac at `host.docker.internal` (Docker Desktop). **Check** tests
  it from inside the container and says if it isn't set up (a recreated container starts fresh),
  has no `curl` (which `ttc` needs), or can't reach the app.
- If a container's `~/.claude` or `~/.codex` is this Mac's folder mounted in, Set Up skips it:
  set that tool up here instead.
- **Remove** takes the hooks and `ttc` off again. Pages are named after the machine.
- Not yet: a per-machine token (the app's own token isn't passed on, so leave it unset for
  remotes), and Colima/Lima, which can't reach the app's `127.0.0.1` listener.

By hand instead: copy `collectors/ttc` there and set `TTC_URL` (`http://host.docker.internal:47800`,
or use `ssh -R 47800:127.0.0.1:47800`) and `TTC_ORIGIN`.

## Enhanced display (experimental)

Settings ▸ General ▸ **Enhanced display** shows more of what's going on:

- The running tool: the Touch Bar shows the action ("✻ Editing…", "Running"); tap it to see just
  its subject ("TouchBarController.swift", "npm test") for a few seconds. The desktop window shows
  both ("Editing Store.swift").
- Subagents ("+2 agents"), task progress from Claude's to-do list or Codex's plan ("3/7 tasks"),
  "Compacting…", and how long the last turn took ("Cooked for 2m 10s").
- When the Touch Bar runs out of room, reset times are dropped first.

It needs more hooks (tool calls, subagents, compaction), so **install the hooks again** after turning
it on (and Set Up again for remotes), and approve them once more in Codex. Only a tool's name and a
short subject are sent: a file name without its path, a command's first word or two, a web host;
task lists send only their counts.

## Permission asks

When Claude Code or Codex asks for permission (a Bash command, a file edit, Claude's plan approval),
the bar opens with the request:

```
[Deny]  ⚠ 💻 Claude · local  Run: git push --force origin main        [Terminal] [Allow]
[Keep planning]  ⚠ 💻 Claude · local  Plan: Add OAuth login         [Terminal] [Approve]
```

- Buttons ignore taps for 0.7 s after appearing, so a keystroke near the bar can't answer.
- A long command scrolls by itself (to the end and back) or with a swipe; who's asking and the
  buttons stay put.
- **Terminal**, no tap within 20 s (`TTC_ASK_TIMEOUT`), or the app not running: the tool shows
  its own prompt as usual. Several asks queue one at a time.
- It uses the `PermissionRequest` hook in both tools (in the Copy Setup snippets), which runs
  before their prompt. While it waits, the terminal shows "Waiting for Touch Bar…".
- An ask carries the command or file path being approved, so the bar can show it. Nothing is kept.

## Permission mode

Each page shows the session's permission mode after its name (`default`, `edits`, `plan`, `auto`;
`bypass` and `don't ask` in red), as reported by the latest hook, so it updates at the next prompt
or tool call. It's display-only.

**Permission switch (experimental, off by default).** Turned on in Settings ▸ Permissions
(`"permissionSwitch": true` in `~/.touchtocode/config.json`), the chip becomes a `⇧⇥ plan` button that sends Shift+Tab to the
session's terminal, the same as pressing it yourself:

- Claude Code cycles its permission modes; Codex only toggles Default ↔ Plan. Codex's permission
  level (Read Only / Default / Full Access) stays in its `/permissions` menu.
- It's only a button when the session runs on this Mac (not Docker or SSH), its terminal is the
  frontmost app, and it's the only session of that tool on this Mac. Otherwise it stays display-only.
- The first tap asks for macOS's Accessibility permission (needed to send keys).
- The chip shows `…` until a hook reports the new mode (up to 10 s).

Claude's cycle can include `bypass` if you started Claude with it allowed; watch the chip.

## Claude cache countdown

After a Claude turn ends, its page shows how long Claude's prompt cache stays warm: `cache 58m`,
amber in the last 5 minutes, `cache cold` once expired. Resuming while it's warm is cheaper and
faster. It resets when Claude starts working again. Set the length in Settings ▸ General
(`claudeCacheMinutes`): 60 min (default, Claude account), 5 min (API key), custom, or off.

## Claude verbs

Claude pages show a verb while working (`✻ Clauding…`), `✻ Asking…` when Claude needs you, and
the verb in past tense when idle (`✻ Clauded`). The verbs come from, in order:

1. Claude Code's own `spinnerVerbs` in `~/.claude/settings.json`, if set.
2. Otherwise TouchToCode's own verbs, set in Settings ▸ General (added to the bundled ones, or
   replacing them).
3. Otherwise the bundled verbs: Clauding, Working, Cooking.

Verbs set in Settings apply at once; a change to `~/.claude/settings.json` needs an app restart.

## Language

The app follows the macOS language: English and Simplified Chinese (简体中文) so far. Settings ▸
General ▸ Language picks one regardless of macOS, after a restart. Words that mirror the tools'
own terminals stay as the tools write them: Claude's verbs (`Clauding…`), Codex's `Working`, and
permission mode names. Translations live in `packaging/Localization/<lang>.lproj/Localizable.strings`;
a test checks that every string in the app has a Chinese translation.

## Privacy

The collector sends only allow-listed fields: harness names, hook event names, session id, cwd,
model, and the tools' own usage JSON (plus, with enhanced display, tool names, short subjects,
subagent ids and task counts). It never sends prompts, tool output, whole commands, or environment
variables such as account emails or tokens. A permission ask sends the tool's input (the command
or file being approved) to the app so it can be shown, and nothing is kept. The app listens on `127.0.0.1` only by default.
