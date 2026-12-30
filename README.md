# Dotfiles

Cross-platform dotfiles for macOS and headless Ubuntu servers — managed with
[GNU Stow](https://www.gnu.org/software/stow/), secured with [git-crypt](https://github.com/AGWA/git-crypt).

## Quick Start

```bash
# 1. Install Homebrew (skip if already installed)
#    macOS
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"
#    Linux
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"

# 2. Install core tools
brew install stow git-crypt

# 3. Clone and unlock
git clone git@github.com:brettdavies/dotfiles.git ~/dotfiles
cd ~/dotfiles
git-crypt unlock ~/.config/git-crypt/key

# 4. Deploy
scripts/stow-deploy --all              # macOS: shared + desktop packages
scripts/stow-deploy --headless --all   # Linux: shared packages only
```

> **Stow >= 2.4.0 required.** Ubuntu 24.04 apt only has 2.3.1, which has a
> [bug with nested `dot-` directories][stow-bug]. Use Homebrew/Linuxbrew.

For detailed platform-specific setup (oh-my-zsh, Ghostty, Cursor extensions, iCloud sync), see
[BOOTSTRAP.md](BOOTSTRAP.md).

[stow-bug]: https://github.com/aspiers/stow/issues/33

## Repository Layout

```text
dotfiles/
├── stow/                  Stow packages (symlinked into $HOME; ollama targets /etc)
├── config/
│   ├── shell/             Shell fragments auto-sourced by .profile
│   ├── git/               Per-platform git config templates
│   ├── qmd/               Per-platform qmd collections templates
│   ├── apt/preferences.d/ apt pins copied to /etc/apt/preferences.d: the NVIDIA -server guard (via nvidia-deploy.sh)
│   ├── apparmor.d/        System-level AppArmor profiles (deployed via apparmor-deploy.sh)
│   ├── launchd/           macOS launchd user PATH for GUI apps and LaunchAgents (via launchd-user-path.sh)
│   ├── playwright/        The system browser set's pin: versions, revisions, aliases, archive hashes (via playwright-browsers-deploy.sh)
│   ├── openseo/           OpenSEO standalone compose file (upstream, byte for byte; via openseo-deploy.sh)
│   ├── rex/               Rex login server accounts template (via rex-login-server-deploy.sh)
│   ├── sysctl.d/          Kernel settings copied to /etc/sysctl.d (via sysctl-deploy.sh)
│   ├── tmpfiles.d/        The rule that cleans /tmp, copied to /etc/tmpfiles.d (via tmp-on-disk-deploy.sh)
│   └── systemd/system/    System-level units (NAS mounts via nas-deploy.sh, apparmor-playwright via apparmor-deploy.sh)
├── scripts/
│   ├── stow-deploy        Stow wrapper with conflict resolution
│   ├── nas-deploy.sh      System-level NAS mount/automount deploy
│   ├── apparmor-deploy.sh System-level AppArmor profile deploy + boot unit (Playwright/Chromium)
│   ├── sshd-locale-deploy.sh  Strip LANG/LC_* from sshd AcceptEnv so sessions use the server locale
│   ├── sysctl-deploy.sh   Copy config/sysctl.d into /etc/sysctl.d, apply, and read each key back (--check: read only)
│   ├── nvidia-deploy.sh   Copy config/apt/preferences.d into /etc/apt/preferences.d (--check: read only)
│   ├── playwright-browsers-deploy.sh  The system browser set into the shared cache, from config/playwright/browsers.pin (curl + unzip; --check: read only)
│   ├── playwright-deps-deploy.sh  Playwright browser launch provisioning (the set, plus apparmor and opt-in browser deps on Linux)
│   ├── *-enable.sh        Service enablers (qmd-serve, qmd-launchd, host-jobs)
│   ├── tailscale-serve-setup.sh   Reproducible tailnet serve config (svc:ollama, svc:codex-proxy, svc:openseo)
│   ├── tailscale-serve-deploy.sh  System unit that re-runs the serve setup on every tailscaled start
│   ├── rex-login-server-deploy.sh Rex login server accounts + tailnet listener, then enable the service
│   ├── rexurrect-deploy.sh        The pinned rexurrect release and its zsh recorder, after its checksum and attestation
│   ├── rexurrect-save.sh          rexurrect's save of the operator's Rex tabs, once agent-slot's start-up step restored them
│   ├── openseo-deploy.sh  OpenSEO on the Linux server, or on the NAS with --host nas: render, up, down, serve, status, create-admin (libraries in openseo/lib)
│   ├── macos-gpu-monitor.sh       Metal GPU residency/power trace around any command (macOS)
│   ├── launchd-user-path.sh       Check (or --apply) the launchd user PATH against config/launchd/ (macOS)
│   ├── fseventsd-check.sh         Warn when fseventsd outgrows its launchd memory budget (macOS, run at Claude Code session start)
│   ├── lint-shell, lint-workflows, lint-markdown, run-tests   CI gate dispatchers, shared by CI and the git hooks
│   ├── core-env-guard.sh  Fails a test that resets HOME or another core env var (allowlist beside it)
│   ├── generate-changelog.py      Release changelog extraction from merged PR bodies
│   ├── sync-dev-after-release.sh  Backport a release's CHANGELOG.md and release-branch edits to dev by PR
│   ├── release/           Release gates (drift.sh, guarded-paths.sh)
│   ├── tools-atime/       Multi-package-manager unused-tool audit + reclaim
│   └── sync/              iCloud and Box sync
├── .githooks/             Repo-local git hooks (core.hooksPath)
├── .github/
│   ├── workflows/         CI: release, shellcheck (+ actionlint, markdownlint), bats, and three main-PR guards
│   └── rulesets/          Branch protection rules (protect-dev, protect-main)
├── tests/                 bats-core test suites
└── docs/
    ├── solutions/         Solved problems and patterns (symlink to a separate private repo)
    ├── runbooks/          Operational runbooks (GPU driver drift, Playwright launch)
    ├── plans/             Implementation plans (dev only)
    └── brainstorms/       Design explorations (dev only)
```

The engineering-doc directories marked *dev only* are inert planning text that never ships. They live on `dev`, the
release recipe strips them from the release branch, and `guard-main-docs.yml` blocks them from any PR to `main` — so a
checkout of `main` carries `docs/runbooks/` and the `docs/solutions/` symlink but none of the planning trees.

### Stow Packages

Each directory under `stow/` is a package. Files prefixed with `dot-` become dotfiles (`.` prefix) when symlinked via
`stow --dotfiles`.

| Package             | What it manages                                                                                                                  |
| ------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `agent-slot-config` | `.config/agent-slot/`: agent-slot's trusted owners, prime display names, and skill sets                                          |
| `bash`              | `.bashrc`, `.bash_profile`, `.bash_aliases`                                                                                      |
| `brew`              | `Brewfile`, `Brewfile.optional`                                                                                                  |
| `bun`               | `.bunfig.toml`                                                                                                                   |
| `caddy`             | `.config/caddy/Caddyfile`, `caddy.service` — loopback proxy fronting Ollama for `svc:ollama` (Host rewrite) (Linux only)         |
| `cargo`             | `.cargo/config.toml` (git fetches via the git CLI), `cargo-target-sweep` + weekly timer (stale build output; Linux only)         |
| `claude`            | `.claude/` (settings, hooks, statusline, templates incl. the `gitattributes` canon), `.markdownlint-cli2.yaml`, `.editorconfig`  |
| `codex`             | `.codex/config.toml`                                                                                                             |
| `codex-proxy`       | systemd user unit for the docker-compose codex-proxy backend (Linux only)                                                        |
| `cswap`             | systemd timer and oneshot unit running the cswap account rotation check each minute (Linux only)                                 |
| `cursor`            | `.cursor/rules/`, `extensions.txt`                                                                                               |
| `gh`                | `.config/gh/` (GitHub CLI config), `.local/bin/gh` (in Claude Code: no `pr`/`stack` merge into main or master, no `api` merge)   |
| `ghostty`           | `.config/ghostty/config`                                                                                                         |
| `git`               | `.gitconfig`, `.config/git/` (ignore, allowed\_signers)                                                                          |
| `github`            | `.config/github/` (PR template and other repo-workflow assets)                                                                   |
| `gogcli`            | `.config/gogcli/config.json` — Google Workspace CLI config                                                                       |
| `launchagent`       | `~/Library/LaunchAgents/` (macOS only)                                                                                           |
| `lazygit`           | `.config/lazygit/config.yml` — clipboard over SSH via OSC 52                                                                     |
| `local`             | `.local/bin/` — signing, prose, session, qmd, and commit helpers (see [Local Binaries](#local-binaries)); systemd timers (Linux) |
| `micro`             | `.config/micro/settings.json` — editor settings                                                                                  |
| `obsidian`          | `.config/obsidian/`, systemd service, CLI wrapper, vault-mirror timers (Linux only)                                              |
| `ollama`            | systemd service override binding Ollama to loopback `127.0.0.1:11434`; system-level, stowed into `/etc` with `sudo` (Linux only) |
| `opencode`          | `.config/opencode/config.json`                                                                                                   |
| `pip`               | `.config/pip/pip.conf`                                                                                                           |
| `qmd`               | `.local/bin/qmd` wrapper (both platforms); the qmd-serve daemon and index-timer units ship in `local` (Linux)                    |
| `rex`               | `.config/rex/`: Rex's `init.lua` and the dev layout actions; rexurrect's `config.toml`                                           |
| `rclone`            | `.config/rclone/`, Box bisync systemd service + timer (Linux only)                                                               |
| `rust`              | `rustup-update.service` + `.timer` (nightly `rustup update stable --no-self-update`; units land on Linux only)                   |
| `secrets`           | `.secrets` (git-crypt encrypted)                                                                                                 |
| `shell`             | `.profile` — the shell config chain's entry file, which auto-sources `config/shell/`                                             |
| `ssh`               | `.ssh/config` (git-crypt encrypted)                                                                                              |
| `timeout`           | `.local/bin/timeout` (macOS only): GNU `timeout`, which Homebrew installs there only as `gtimeout`                               |
| `tmux`              | `.config/tmux/tmux.conf`                                                                                                         |
| `yazi`              | `.config/yazi/` — file manager config, keymaps, theme, packages                                                                  |
| `zsh`               | `.zshrc`, `.zshenv`, `.zprofile`, `.p10k.zsh`                                                                                    |

One directory under `stow/` is in no package set and never deploys through `stow-deploy`: `ollama` targets `/etc` rather
than `$HOME` and is stowed with `sudo stow -t /etc -d stow ollama` (see [stow/ollama/README.md](stow/ollama/README.md)).
It is the recorded exemption in `tests/stow-deploy-packages.bats`, which fails when any other `stow/` directory is
missing from a package set.

### Local Binaries

The `local` package deploys `stow/local/dot-local/bin/` to `~/.local/bin/`. These are machine-level entry points: repo
hooks, systemd units, and agent tooling call them by name, so each one resolves the same way on every host without
knowing where the underlying implementation lives.

| Binary                  | Purpose                                                                                        |
| ----------------------- | ---------------------------------------------------------------------------------------------- |
| `brave-search`          | Query the Brave Search API, printing ranked results as plain text or raw JSON                  |
| `charcount`             | Count characters against platform length caps, exiting non-zero so it gates in scripts         |
| `env`                   | Put `~/.local/bin` on `PATH` for user-installed binaries                                       |
| `gh-revision-audit`     | List your issues and PRs that still carry prior edit revisions on GitHub                       |
| `github-stars`          | Clone and update starred GitHub repos under `~/github-stars`, run by the `github-stars` timers |
| `github-stars-pdf`      | Markdown copies of star PDFs marked `convert` in `pdfs.tsv` for qmd; reports new PDFs          |
| `gstack-config-apply`   | Converge `~/.gstack/config.yaml`, which gstack rewrites and so cannot be a stow package        |
| `mac-open`              | Open a file from yazi on a Linux host on the Mac the session is driven from                    |
| `mac-open-here`         | The Mac half of `mac-open`, run over SSH: open a host file in VS Code or the default app       |
| `msg-prime`             | Message a repo's prime on the Linux server from a Mac signed in to another claude.ai account   |
| `nvidia-gpu-verify`     | Check the NVIDIA `-server` packages, DKMS builds, NVENC, NVDEC, and apt guard daily, by timer  |
| `nvidia-lts-watch`      | Fail its daily timer once apt sees the 620-server NVIDIA driver released                       |
| `op-ssh-sign-wrapper`   | Cross-platform commit signing: 1Password agent on macOS, `ssh-keygen -Y sign` headless         |
| `qmd-gpu-verify`        | Prove the `qmd-serve` daemon runs its model work on the GPU rather than the CPU                |
| `qmd-ollama-unload-all` | Evict resident Ollama models, but only when VRAM is too low for `qmd embed` to load safely     |
| `sd-commit-doc`         | Publish `docs/solutions/` files from a slot's worktree or the shared clone without races       |
| `skill-listing-refresh` | List skills no session used in 30 days by name only in Claude Code's `settings.json`, daily    |
| `transcribe-diarize`    | Local GPU speaker-diarized transcription (ffmpeg → whisperx → pyannote)                        |
| `unslop`                | Machine-level entry point for the prose scorer, resolved through `~/.claude/skills`            |
| `unslop-gate`           | Git-hook prose gate over `unslop`, scoring only the markdown in the change being pushed        |
| `uuidv7`                | Print a time-ordered UUIDv7, used for collision-proof `/tmp` artifact names                    |
| `xurl`                  | Real `xurl` on `PATH` that execs xurl-rs's `xr`, for callers that load no interactive alias    |

`SendMessage` reaches only sessions signed in to the same claude.ai account, and `msg-prime` covers the case where the
Mac and the Linux server use different ones. Whether a session on the Mac reaches the server's primes with `SendMessage`
directly is untested: try that first, and use `msg-prime` when it fails. `msg-prime` reaches the server through
`AGENT_SLOT_REX_SERVER`, the variable agent-slot reads in its `scripts/agent-slot-rex/lib/settings.sh`, with the same
default.

### Yazi Hand-off to the Mac

On a Linux host, yazi's open action (`Enter` or `o` on a file) puts the file on the Mac the session is driven from,
routed by what the file is:

- **Edit route.** Anything yazi would hand to the editor (text, JSON, JavaScript, empty files) opens in VS Code on the
  Mac through Remote-SSH, editing the host's file in place: a save is a write to the host's disk.
- **View route.** Everything else (PDFs, images, audio, video, office documents, unknown binaries) opens in the Mac's
  default app. A file under a Taildrive share opens in place at `/Volumes/<share>/…`, and the share is mounted first
  when it is not; the share roots come from `tailscale drive list`. A file outside every share is streamed to the Mac as
  a copy in `~/Downloads/mac-open/`, where nothing is ever deleted automatically, and yazi says so: edits to a copy do
  not write back.

The hand-off runs only when the SSH connection driving the session comes from the Mac. Inside tmux that is the session's
most recently active client, whose address `tailscale whois` must name as the Mac. From the host's console, or from a
session attached from any other device, files open locally as they always do there. When the session is not from the
Mac, the Mac cannot be reached, or the hand-off fails, text falls back to `$EDITOR` and PDFs to the local `pdftotext`
view in micro; other types have no local opener on a headless host. Every such outcome prints one `mac-open: <reason>`
line naming the next step, and yazi shows it as a notification once the fallback editor exits. For text, the `O` picker
still offers the local `$EDITOR`; a PDF reaches the local text view only when the hand-off fails. Directories open as
they always do, archives extract on the host, and yazi's bulk rename and bulk create keep using the local editor, since
yazi reads their list back when the editor exits.

Setup, from a merged change to the first file on the Mac:

1. On the Linux host: `cd ~/dotfiles && git pull && scripts/stow-deploy local yazi`.
2. On the Mac: the same two commands in `~/dotfiles`.
3. On the Mac: System Settings → General → Sharing → Remote Login (ⓘ) → turn on "Allow full disk access for remote
   users". Without it, an SSH session cannot read a Taildrive share, and in-place viewing fails with `no-disk-access`.
   The grant covers every SSH session on the Mac, including the one this host's key opens, so a compromised host could
   then read the Mac's protected data; leaving it off keeps text edits and copies working and gives up only in-place
   viewing.
4. Quit and restart every yazi already running in a tmux pane. yazi reads its openers only at startup, and `ya emit`
   notifications fail while any yazi from before a yazi upgrade is still running.
5. Press `Enter` on a markdown file; a VS Code tab opens on the Mac. The first connection after a VS Code update
   installs its server on the host and takes a few seconds longer.

The Mac is reached by its SSH alias with `BatchMode`, a 3 s connect timeout, and a hard 20 s bound per call (plus 1 s
per MiB for a copy); Ctrl-C abandons a hand-off in progress, which is the way out of a large copy. Overrides:
`MAC_OPEN_HOST` (the Mac's SSH alias, which is also its tailnet name) and `MAC_OPEN_SERVER_ALIAS` (this host as the
Mac's SSH config names it, default `hostname -s`) on the Linux host; `MAC_OPEN_CODE_CLI` (the VS Code CLI inside the app
bundle by default) on the Mac. `tests/mac-open.bats` and `tests/mac-open-here.bats` stub every external command, and
`tests/yazi-config.bats` pins the routing table in `yazi.toml`, which replaces yazi's built-in one.

### Parallel Agents

agent-slot runs many Claude Code agents on the same repo at once, each in its own clone at `~/slots/<repo>/<N>`, and
shows each one as a tab in Rex. It lives in its own repo, checked out at `~/dev/agent-slot`, and that checkout is the
live install: its `scripts/install` links the `agent-slot` and `agent-slot-rex` commands into `~/.local/bin`, the five
slot hooks into `~/.claude/`, the Rex Lua into `~/.config/rex/`, `slots.conf` into `~/.config/tmux/`, and the skill into
`~/.claude/skills/agent-slot`. Its README covers the commands, keys, tab labels, reasons, and teardown.
[BOOTSTRAP.md § Agent slots](BOOTSTRAP.md#agent-slots) sets it up on a new host. On the Linux server it updates with
`git -C ~/dev/agent-slot pull --ff-only`, then `~/dev/agent-slot/scripts/install --check`.

This repo keeps the operator's own settings and the lines that hook agent-slot into Claude, Rex, tmux, and systemd:

| Path                                                       | What it holds                                                                                           |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `stow/agent-slot-config/` → `~/.config/agent-slot/`        | `trusted-owners`, `primes.tsv` (each repo's display name), and the `seo` skill set for `--skills`       |
| `stow/claude/dot-claude/settings.json`                     | The five slot hooks' entries, `skipDangerousModePermissionPrompt: true`, and the agent-slot allow rules |
| `stow/claude/dot-claude/agent-slot-hook.sh`                | Runs each slot hook where `~/.local/bin/agent-slot` exists, and exits 0 elsewhere                       |
| `stow/claude/dot-claude/statusline.sh`, `session-title.sh` | Name a prime's task and a generic session with agent-slot's libraries, from `AGENT_SLOT_HOME`           |
| `stow/rex/dot-config/rex/init.lua`                         | `require("agent-slots")` and `require("slot-startup")` where the install linked them                    |
| `stow/tmux/dot-config/tmux/base.conf`                      | The settings `slots.conf` sources from beside itself, shared with the default server's `tmux.conf`      |
| `config/shell/supply-chain.sh`                             | The age gate a slot's npm or pnpm install runs under, which agent-slot reads in place                   |
| `stow/local/` systemd user units (Linux)                   | `rexurrect-save.timer` and `rex-server.service`, below                                                  |

`AGENT_SLOT_HOME` defaults to `~/dev/agent-slot`, and `AGENT_SLOT_SOLUTIONS` to `~/dev/solutions-docs`, so this repo
sets neither.

On the Linux server, agent-slot's install links and enables its own systemd user units: the reconcile, sweep, and warm
timers and the `agent-slots` tmux server's prune. This repo ships `rexurrect-save.timer`, which runs
`scripts/rexurrect-save.sh` every 2 minutes, and `bash scripts/host-jobs-enable.sh` enables it.

`scripts/rexurrect-save.sh` runs `rexurrect save` only once agent-slot-rex's start-up step has restored the operator's
own tabs into the running Rex server: its record, `~/.local/state/agent-slot-rex/startup.json`, names that server's
instance, and rexurrect's `restored-instances` lists it. rexurrect's save first restores into a server it has not
restored, which after the start-up step's reconcile would open a second copy of every repo session. Before the record
names the server, the save changes nothing and exits 0. When the record names it but rexurrect never restored into it,
the save fails, so the failed-units notice at each Claude session start shows it, until a restart of the Rex server runs
the step again. `rex-server.service` runs the same save as it stops, so a planned restart keeps the newest tabs; at host
shutdown, where the user manager has 5 s in all to stop every unit, the server stops without it.
`stow/rex/dot-config/rexurrect/config.toml` keeps 720 snapshots, a day of saves at that interval.
`scripts/rexurrect-deploy.sh` installs the pinned rexurrect and its zsh recorder. On the Linux server, leave
`rexurrect setup` and `rexurrect autosave install` unrun: each installs a timer of rexurrect's own that saves without
the gate.

`rex-server.service` keeps the account's Rex server running with no client connected. It stops and handles memory as the
Rex package's own user unit does. Only the server gets SIGTERM, so it saves every session before it closes their
terminals. An OOM kill in one tab leaves the server running, and each terminal runs in a cgroup of its own inside the
unit's, so systemd-oomd stops only the terminal that used too much.

### System-Level Units (`config/systemd/system/`)

System-level systemd units are **not** managed by stow (which targets `$HOME`). They live in `config/systemd/system/`
and are deployed via `scripts/nas-deploy.sh`, which copies them to `/etc/systemd/system/` and activates them.

| Unit                | Purpose                                              |
| ------------------- | ---------------------------------------------------- |
| `mnt-nas.mount`     | SMB mount for the NAS (`//<nas-host>/bigdaddy_data`) |
| `mnt-nas.automount` | On-demand automount, solves WiFi boot race           |

**Deploy:** `sudo scripts/nas-deploy.sh` (requires `/root/.smbcredentials-<nas-host>` from 1Password).

Five more system-level configs deploy through their own paths: `apparmor-playwright.service` (with the AppArmor profile,
via `scripts/apparmor-deploy.sh`, below), the `ollama` loopback override (`sudo stow -t /etc`, see the `ollama`
package), the sshd locale change (`sudo scripts/sshd-locale-deploy.sh`, which edits `/etc/ssh/sshd_config` in place; see
[BOOTSTRAP.md § SSH session locale](BOOTSTRAP.md#ssh-session-locale)), the `tmp.mount` mask that keeps `/tmp` on disk on
Ubuntu 26.04, with the rule that cleans it (`sudo scripts/tmp-on-disk-deploy.sh`; `--check` reads both without root),
and the kernel settings in `config/sysctl.d/` (`sudo scripts/sysctl-deploy.sh`; see [BOOTSTRAP.md § Kernel
settings](BOOTSTRAP.md#kernel-settings)).

### launchd User PATH (`config/launchd/user-path`, macOS)

launchd starts every GUI application and LaunchAgent with the user PATH it reads at boot; it never reads the shell
config chain. Unset, that PATH is `/usr/bin:/bin:/usr/sbin:/sbin`, where `#!/usr/bin/env bash` resolves to the system
bash 3.2. `config/launchd/user-path` declares the value with Homebrew first, so a process launchd starts finds
Homebrew's `bash` and the rest of `/opt/homebrew/bin` ahead of the system copies. `scripts/launchd-user-path.sh`
compares the declared value with launchd's (`/var/db/com.apple.xpc.launchd/config/user.plist`) and, on drift, prints the
exact `sudo launchctl config user path` fix and exits 1; `--apply` runs that fix. `scripts/stow-deploy` runs the check,
never the fix, on every macOS deploy to `$HOME`. launchd reads the value only at boot, so a change reaches apps after
the next reboot, and the check notes when the configured value is newer than the last boot.

### Playwright / browse browser launch (`scripts/playwright-deps-deploy.sh`)

On Linux the `browse` tool and Playwright e2e need three things to launch browsers: the browser binaries in the shared
cache, an AppArmor profile (for Chromium's sandbox), and, for Safari/iOS testing, WebKit system libraries. One script
provisions all three, run as your normal user (it escalates to sudo only where needed). On a Mac it deploys the browser
set and skips the other two:

```bash
scripts/playwright-deps-deploy.sh            # browser set + AppArmor profile + boot persistence (Chromium / browse)
scripts/playwright-deps-deploy.sh --webkit   # + Safari/iOS system libs (WebKit, heavy ~380 MB)
scripts/playwright-deps-deploy.sh --all       # + Chromium and WebKit system libs
```

The **system browser set** is one Chrome for Testing build with its headless shell, one WebKit, and one ffmpeg in the
shared cache (`$PLAYWRIGHT_BROWSERS_PATH`), provisioned by `scripts/playwright-browsers-deploy.sh` (run directly, or via
the script above) on the Linux server and on Apple silicon Macs. Every version, revision, alias list, and archive sha256
comes from `config/playwright/browsers.pin`, read through one parser. Archives come over `curl` and `unzip` rather than
`playwright install`, because node's extractor deadlocks on this host's io_uring/kernel combo, each held to the pin's
sha256. Every Chromium and ffmpeg revision a Playwright release from 1.57 to the pin's `source-release` asks for is an
alias to the set, and WebKit is the one revision the pin's `library-version` (the Playwright the repos run) names, with
no alias. A repo's `playwright install` naming the set's browsers is a no-op whichever Playwright in that range it pins,
WebKit aside, which only a Playwright naming the pin's `webkit-revision` finds (a bare install also pulls Firefox, which
no alias covers); moving the set is a pin edit, steps in the runbook. The script registers the set in the cache's
`.links`, so another tool's install does not delete it, and `scripts/playwright-browsers-deploy.sh --check` reports any
difference from the pin with a stable reason. WebKit deps are opt-in because they pull ~180 packages and are only needed
for Safari/iOS e2e (the `mobile-ios` / `tablet` projects). See
[docs/runbooks/playwright-browser-launch.md](docs/runbooks/playwright-browser-launch.md) for the reason table, failure
signatures, the io_uring root cause, and recovery.

**AppArmor profiles** (`config/apparmor.d/`) are deployed by `scripts/apparmor-deploy.sh` (called by the script above,
or run standalone as `sudo scripts/apparmor-deploy.sh`), which copies each file to `/etc/apparmor.d/`, loads it with
`apparmor_parser -r`, and installs `apparmor-playwright.service` to reload it at boot. The boot unit is required because
Ubuntu's own `apparmor.service` is skipped at boot on minimized server images, so `/etc/apparmor.d/` is otherwise never
reloaded and the profile drops on reboot.

| Profile      | Purpose                                                                                   |
| ------------ | ----------------------------------------------------------------------------------------- |
| `playwright` | Grants `userns` to Playwright's bundled Chromium so the browse tool works on Ubuntu 24.04 |

### Shell Environment (`config/shell/`)

`.profile` sources every `*.sh` file in `config/shell/` automatically — drop a file in and it's picked up, no manifest
needed.

The loop runs after `.profile` finishes assembling `PATH` (Homebrew, `~/.local/bin`, bun, cargo). Files here routinely
gate their contents on `command -v <tool>`, and that guard is evaluated at source time: sourced any earlier, every such
file would silently no-op in a shell that did not inherit a populated `PATH` — a launchd-spawned terminal, cron, or
`ssh host cmd`. `tests/shell-startup-shapes.bats` pins the ordering and exercises each shell shape;
`tests/shell-path-matrix.bats` checks `PATH` assembly across all eight supported invocation shapes, tabulated in
[AGENTS.md](AGENTS.md#supported-invocation-shapes). `tests/shell-nested-idempotence.bats` sources each fragment in a
shell and again in its child, and fails when the child's exported environment differs, since every new shell re-sources
the fragments.

Shell startup latency budgets live in `tests/perf/`, outside the `tests/*.bats` glob that the pre-push hook and CI use.
The hook runs that directory first, on a quiet machine, only when the push changes a file the shells read (see
`SHELL_STARTUP_PATHS` in `.githooks/lib/push-scope.sh`), and it times the checkout's startup files rather than the
installed ones. Each measurement is a best-of-N minimum: run at the tail of the full suite, the several hundred shells
it spawns push interactive zsh past its budget with nothing about the config having changed.

| File                | Purpose                                                        |
| ------------------- | -------------------------------------------------------------- |
| `build-flags.sh`    | Make/CMake parallelism, CUDA architectures, Go amd64 level     |
| `caches.sh`         | XDG cache directory locations                                  |
| `claude-code.sh`    | Claude Code environment variables                              |
| `github.sh`         | GitHub CLI aliases                                             |
| `gnu-time.sh`       | `gtime` runs Homebrew's GNU time on Linux, as on macOS         |
| `gogcli.sh`         | Google Workspace CLI keyring password injection                |
| `languagetool.sh`   | LanguageTool prose-lint wrapper, default server from Tailscale |
| `litellm.sh`        | LiteLLM proxy configuration                                    |
| `lm-studio.sh`      | LM Studio PATH setup                                           |
| `local-paths.sh`    | Custom local PATH additions                                    |
| `models.sh`         | AI/ML model storage locations                                  |
| `platform-linux.sh` | Linux-specific platform checks and config                      |
| `python.sh`         | Python tooling config                                          |
| `qmd.sh`            | `QMD_REMOTE_URL` export (qmd-serve daemon URL)                 |
| `run-flags.sh`      | Runtime performance env vars (CUDA, io_uring, PyTorch) — Linux |
| `supply-chain.sh`   | Supply-chain safety (package age gates)                        |
| `taildrive.sh`      | Taildrive mount helpers (macOS)                                |
| `telemetry.sh`      | Telemetry opt-out environment variables                        |
| `xurl.sh`           | Alias `xurl` to the `xr` binary (xurl-rs)                      |
| `shell-functions`   | Interactive shell utilities (sourced by bashrc/zshrc)          |

`languagetool.sh` uses the `languagetool` Tailscale Service as its server unless `LANGUAGETOOL_URL` or `--lt-url` names
another, reading the tailnet's name from `tailscale status --json` at call time. An unreachable server, or a tailnet
name it cannot read, makes `lt_check` exit 2 with a `WARNING:` notice on stderr; see
[AGENTS.md § LanguageTool server and exit 2](AGENTS.md#languagetool-server-and-exit-2).

## Secrets Management

Sensitive files are encrypted with git-crypt:

- `stow/secrets/dot-secrets` — API keys and tokens
- `stow/ssh/dot-ssh/config` — SSH host configurations
- `stow/git/dot-config/git/allowed_signers` — SSH allowed signers

Git hooks auto-unlock on checkout and merge. Back up `~/.config/git-crypt/key` in a password manager — if lost,
encrypted files cannot be recovered.

## Git Hooks

Activated via `core.hooksPath` (set automatically by `stow-deploy`):

| Hook            | Purpose                                                                           |
| --------------- | --------------------------------------------------------------------------------- |
| `pre-commit`    | Blocks commits on `main`, verifies `commit.gpgsign`, gates staged paths           |
| `post-checkout` | Auto-unlocks git-crypt, restows changed packages, chains Git LFS                  |
| `post-merge`    | Auto-unlocks git-crypt, restows changed packages, chains Git LFS                  |
| `pre-push`      | Mirrors CI (shellcheck, actionlint, markdownlint, bats, core-env), chains Git LFS |

Both gates call the same dispatchers CI calls (`scripts/lint-shell`, `scripts/lint-workflows`, `scripts/lint-markdown`,
`scripts/run-tests`, `scripts/core-env-guard.sh`), so the three cannot drift. `pre-push` runs them over the whole repo;
`pre-commit` runs them over staged paths only, and bats over the suites `scripts/run-tests --affected-by` names for
those paths. See [AGENTS.md § Local gates mirror CI](AGENTS.md#local-gates-mirror-ci).

## CI and Testing

| Workflow                    | Trigger                | Purpose                                                      |
| --------------------------- | ---------------------- | ------------------------------------------------------------ |
| `release.yml`               | Push to `main`         | CalVer tag + GitHub Release, notes read from `CHANGELOG.md`  |
| `shellcheck.yml`            | Pull request           | Lints shell and hooks, workflows (actionlint), and markdown  |
| `bats.yml`                  | Pull request           | Runs the bats-core test suites, split across parallel shards |
| `cache-seed.yml`            | Push to `dev`          | Saves the bats tools' caches on `dev` for pull requests      |
| `guard-main-docs.yml`       | Pull request to `main` | Blocks engineering docs from reaching `main`                 |
| `guard-main-provenance.yml` | Pull request to `main` | Requires every commit to carry a PR reference                |
| `guard-release-branch.yml`  | Pull request to `main` | Rejects any head branch that is not `release/*`              |

`shellcheck.yml` and `bats.yml` are required status checks on both `dev` and `main`; `main` additionally requires the
three guard callers. They run on every pull request with no path filter so the required context is always reported. The
`pre-push` hook runs the same checks locally. A markdown-only push skips all of them but the markdown lint.

`release.yml` does not generate the changelog. `CHANGELOG.md` is generated on the release branch by
`scripts/generate-changelog.py` and committed through the release PR; the workflow only extracts its topmost section as
the GitHub Release body. See [RELEASES.md](RELEASES.md).

Shell scripts are tested with [bats-core](https://github.com/bats-core/bats-core) (`scripts/run-tests --all`). Suites
cover stow-deploy and its package sets, git hooks and the gate dispatchers, the shell config chain and its `PATH`
matrix, supply-chain age gates, symlinks, the qmd-serve units, and the CLI wrappers.

`scripts/run-tests` prints each test's time on its line (`ok N <name> # in <ms> ms`) and names a test that runs longer
than 3000 ms when rerun alone; it fails one only when `RUN_TESTS_BUDGET_MS` sets the budget (0 turns the check off). It
fails a suite whose `setup()` builds a repository for every test. Either passes when `tests/slow-tests.tsv` lists it
with the reason it must cost that. `scripts/test-cost-guard.sh` holds both rules; see
[AGENTS.md § Test cost](AGENTS.md#test-cost).

## Performance

Shell startup budgets are enforced — non-interactive shells must start under 200ms, interactive shells under 500ms.

See `docs/solutions/performance-issues/` for optimization details.

## Cross-Platform Notes

- `$OSTYPE` checks gate macOS-specific features; `$HOME` used everywhere
- Homebrew paths: `/opt/homebrew` (macOS) vs `/home/linuxbrew/.linuxbrew` (Linux)
- Git signing: 1Password on macOS, `ssh-keygen` fallback on Linux (via `op-ssh-sign-wrapper`)
- SSH config uses `Match exec` for platform-conditional 1Password agent paths
- All GitHub/Gist URLs rewritten to SSH via `url.insteadOf` in `.gitconfig`
- SSH key: `~/.ssh/brett_ed25519` on all machines
- oh-my-zsh plugins: brew symlinks on macOS, git clones on Linux

## Release Automation

Every squash merge to `main` triggers a GitHub Action that computes a CalVer version (`YYYY.MM.DD`), tags the commit,
and creates a GitHub Release. Release notes are extracted from the topmost section of the committed `CHANGELOG.md`. See
[RELEASES.md](RELEASES.md) for the end-to-end flow (feature branch → dev → `release/*` overlay branch → main).

### CI_RELEASE_TOKEN Secret

The workflow pushes back to protected `main`, which requires a fine-grained PAT stored as the `CI_RELEASE_TOKEN` repo
secret.

**Create / rotate the token:**

```bash
op read "op://secrets-dev/dotfiles_RELEASE_TOKEN/credential" \
  | gh secret set CI_RELEASE_TOKEN
```

**Creating a new PAT** (if the 1Password entry doesn't exist):

1. Go to <https://github.com/settings/personal-access-tokens/new>
2. **Repository access:** `brettdavies/dotfiles` only
3. **Permissions:** Contents: Read and write
4. Save to 1Password at `secrets-dev/dotfiles_RELEASE_TOKEN`
5. Run the `gh secret set` command above

## Documentation

Project vocabulary is defined in [CONCEPTS.md](CONCEPTS.md). Operational runbooks live in `docs/runbooks/` (headless GPU
driver drift, Playwright browser launch). Past solutions and design decisions live in `docs/solutions/` (a symlink to a
separate private repo):

- **Deployment** — cross-platform stow deployment, shell config fixes, headless git signing, conflict resolution
- **Configuration** — branch divergence reconciliation, workflow enforcement
- **Performance** — shell startup optimization, zsh interactive startup tuning

## License

Personal dotfiles — use at your own risk.
