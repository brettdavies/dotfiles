# Bootstrap Guide

Detailed setup instructions for new machines. For a quick overview, see [README.md](README.md).

## Prerequisites

### Homebrew

**macOS (Apple Silicon):**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"
```

**Linux:**

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
```

### Core Tools

```bash
brew install stow git-crypt
```

> **Stow >= 2.4.0 required.** Versions 2.3.x have a
> [bug with `--dotfiles` and nested directories][stow-bug] that breaks
> packages like `ssh`, `git`, and `gh`. Ubuntu 24.04 apt only has 2.3.1 —
> use Homebrew/Linuxbrew.

[stow-bug]: https://github.com/aspiers/stow/issues/33

### Claude Account Rotation (cswap)

`cswap` manages multiple Claude accounts and switches between them as each nears its rate limit. It ships as a Python
tool rather than a stow package, so install it directly on every machine:

```bash
uv tool install claude-swap
```

Accounts are registered per machine with `cswap add`, or copied from an existing machine with `cswap export <path>` and
`cswap import <path>`. An export is **plaintext credentials**: transfer it over an encrypted channel and delete both
copies once the import succeeds.

Rotation runs as a scheduled `cswap auto --once` check, once a minute. The trip point and the rest of the auto-switch
settings are applied by script rather than by unit flags, so a hand-run check behaves the same as a scheduled one:

```bash
scripts/cswap-autoswitch-deploy.sh
```

That pins three keys: the trip point at 99% so a switch lands while the account can still serve, the anti-flap margin at
2 so that trip point is reachable, and the API-key-account exclusion, which is already the default but is the one
setting whose flip would start metered spend. It also holds `autoswitch.model` unset, clearing it if an earlier run
pinned it. The script is idempotent and reports what it changed.

Leaving the per-model trigger unset is deliberate. A counted per-model weekly window gates the account outright with no
fallback: once one reads 100% on every account, cswap reports all-exhausted and waits for that window to reset rather
than deciding on the 5-hour and 7-day windows. Today the only scoped window these accounts report is Fable, so counting
it would park rotation on a limit that does not bind the work. Revisit if a scoped window appears for the model actually
in use.

Scheduling the check is per-OS: launchd on macOS (see [macOS-Only Setup](#macos-only-setup)) and a systemd timer on
Linux (see [Linux Server Setup](#linux-server-setup)). Both are safe to enable with one account registered; ticks report
that there is nothing to rotate into and rewrite nothing.

## Clone and Unlock

```bash
git clone git@github.com:brettdavies/dotfiles.git ~/dotfiles
cd ~/dotfiles
git-crypt unlock ~/.config/git-crypt/key
```

The git-crypt key must be copied from a secure backup (password manager). Without it, `stow/secrets/dot-secrets` and
`stow/ssh/dot-ssh/config` remain encrypted.

> **SSH preferred:** After the gitconfig is stowed, all GitHub URLs are
> rewritten to SSH via `url.insteadOf`. Using SSH for the initial clone
> keeps things consistent. HTTPS also works since the rewrite rules
> aren't active yet.

## Deploy Stow Packages

```bash
cd ~/dotfiles

# macOS: all packages (shared + desktop)
scripts/stow-deploy --all

# Headless servers: shared packages only
scripts/stow-deploy --headless --all

# Selective: shared defaults + specific extras
scripts/stow-deploy ghostty cursor
```

The wrapper handles non-stow symlinks, existing plain files (`--adopt`), and tree-fold detection. It always uses
`--no-folding` and auto-configures `core.hooksPath=.githooks`. The `--headless` flag auto-restores repo versions after
adopt.

**Manual alternative** (without conflict resolution). The package sets below must match `SHARED_PACKAGES` and
`DESKTOP_PACKAGES` in `scripts/stow-deploy`, which are authoritative — read them there rather than trusting this copy if
the two ever disagree:

```bash
cd ~/dotfiles/stow

# macOS (shared + desktop). The Linux-only packages are omitted: stow-deploy
# skips rclone, obsidian, codex-proxy, and cargo on Darwin.
# --ignore drops the systemd units that cross-platform packages carry, and the
# .DS_Store Finder leaves in a package, which collides with ~/.DS_Store.
stow --dotfiles --no-folding --target="$HOME" --ignore='\.(service|timer)$' \
  --ignore='\.DS_Store$' \
  secrets shell zsh bash git ssh gh github local claude codex opencode pip bun brew \
  rust tmux lazygit micro yazi qmd caddy gogcli ghostty cursor launchagent rex \
  agent-slot-config timeout

# Headless (shared only)
stow --dotfiles --no-folding --target="$HOME" \
  secrets shell zsh bash git ssh gh github local claude codex opencode pip bun brew \
  cargo rust tmux lazygit micro yazi rclone qmd obsidian caddy \
  gogcli codex-proxy rex agent-slot-config
```

`ollama` is deliberately absent from both lists: it targets `/etc`, not `$HOME` (see
[stow/ollama/README.md](stow/ollama/README.md)).

The `claude` package's `settings.json` runs agent-slot's five slot hooks, which agent-slot's own install links
([Agent slots](#agent-slots)), through `~/.claude/agent-slot-hook.sh`. On a host where `~/.local/bin/agent-slot` does not
exist, the wrapper exits 0 and the hooks do not run.

### Restow After Changes

```bash
cd ~/dotfiles && scripts/stow-deploy --only <package>
```

`stow-deploy` applies each platform's ignores, such as the Linux-only units it leaves off the Mac, in one place; a
hand-run `stow -R` skips them.

## Install Packages from Brewfile

```bash
brew bundle --file=~/dotfiles/stow/brew/Brewfile
```

Optional packages:

```bash
brew bundle --file=~/dotfiles/stow/brew/Brewfile.optional
```

### Ruby Bundler (supply-chain cooldown)

`config/shell/local-paths.sh` puts Homebrew's keg-only Ruby ahead of the macOS system Ruby 2.6, but Homebrew's Ruby
bundles a Bundler that may lag the `>= 4.0.13` the cooldown policy needs (`config/shell/supply-chain.sh`). Install a
current Bundler into Homebrew's Ruby once per machine:

```bash
"$(brew --prefix ruby)/bin/gem" install bundler -v '~> 4.0' --no-document
```

Open a fresh shell, then confirm `bundle --version` reports `4.0.13` or newer.

## oh-my-zsh

```bash
sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
```

### Zsh plugins and theme

`zsh-autosuggestions`, `zsh-syntax-highlighting`, `zsh-completions`, and `powerlevel10k` are all installed by
`brew bundle` (Brewfile entries on both macOS and Linux). They live under `$HOMEBREW_PREFIX/share/`.

- **`zsh-autosuggestions` and `zsh-syntax-highlighting`** are NOT wired through oh-my-zsh's `plugins=(...)` array. Brew
  ships them without the `<name>.plugin.zsh` file omz's `is_plugin()` requires, so `plugins=(zsh-autosuggestions ...)`
  produces `plugin '...' not found` warnings. Instead, `stow/zsh/dot-zshrc` sources them directly from
  `$HOMEBREW_PREFIX/share/...` at the end of the file (with syntax-highlighting last, per its install docs). No symlink
  needed.
- **`zsh-completions`** is loaded via `fpath` (already wired in `stow/zsh/dot-zshrc`). No symlink needed.
- **`powerlevel10k`** is the theme — needs a symlink into `$OMZ_CUSTOM/themes/` so omz's `ZSH_THEME` resolver finds it:

```bash
BREW_SHARE="$(brew --prefix)/share"
OMZ_CUSTOM="$HOME/.oh-my-zsh/custom"

mkdir -p "$OMZ_CUSTOM/themes"
ln -sf "$BREW_SHARE/powerlevel10k" "$OMZ_CUSTOM/themes/powerlevel10k"
```

That's the only manual symlink step. If you're migrating from the old git-clone layout, trash any leftover
`$OMZ_CUSTOM/plugins/zsh-autosuggestions` and `$OMZ_CUSTOM/plugins/zsh-syntax-highlighting` directories — they're unused
now.

## Tmux Plugins

```bash
git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
~/.tmux/plugins/tpm/scripts/install_plugins.sh
```

> TPM reads the plugin list from `~/.config/tmux/tmux.conf` (deployed by the `tmux` stow package).

## macOS-Only Setup

### launchd User PATH

launchd starts GUI apps and LaunchAgents with its own user PATH, not the shell's. Set it to the value in
`config/launchd/user-path` (Homebrew first) once per Mac, then reboot, since launchd reads it only at boot:

```bash
bash ~/dotfiles/scripts/launchd-user-path.sh --apply   # prompts for sudo
```

`scripts/stow-deploy` runs the same script without `--apply` on every deploy and prints the fix if the value drifts.

### Touch ID for sudo

`config/pam.d/sudo_local` holds the one line that lets Touch ID approve `sudo`. macOS 14 and later include
`/etc/pam.d/sudo_local` from `/etc/pam.d/sudo` and keep it across OS updates. Install the file once per Mac:

```bash
bash ~/dotfiles/scripts/pam-sudo-local.sh --apply   # prompts for sudo
```

A bad PAM line can lock sudo out, so keep the first terminal open after `--apply`, and from a second terminal run
`sudo -k; sudo true`. Close the first terminal only after that prompt takes Touch ID or your password. If the test
fails, run `sudo rm /etc/pam.d/sudo_local` in the first terminal right away, while the sudo credential from `--apply` is
still cached, then test again from the second. A second terminal would meet the same broken PAM stack.

The script installs the repo file whole, with the owner, group and mode of `/etc/pam.d/sudo_local.template`, and
replaces whatever else `/etc/pam.d/sudo_local` held. It refuses to run unless the repo file is exactly that one line.
`scripts/stow-deploy` runs the same script without `--apply` on every deploy and prints the fix if the file is missing
or different. Inside tmux, Touch ID does not reach `sudo`, which asks for the password there.

### Ghostty Application Support Symlink

Ghostty checks both `~/.config/ghostty/` (created by stow) and `~/Library/Application Support/com.mitchellh.ghostty/`:

```bash
mkdir -p "$HOME/Library/Application Support/com.mitchellh.ghostty"
ln -sf ~/dotfiles/stow/ghostty/dot-config/ghostty/config \
  "$HOME/Library/Application Support/com.mitchellh.ghostty/config"
```

### iCloud Sync LaunchAgent

`com.user.devtosync` mirrors `~/dev` into iCloud Drive through `scripts/sync/sync_dev_to_icloud.sh`, once an hour and
when the agent loads. The mirror leaves out `node_modules`, `.build`, and `target` directories and removes any copy of
them already in iCloud: they rebuild from source and are most of `~/dev`'s files, each of which iCloud would upload and
Spotlight would index. The agent starts the script through `scripts/launchd-run.sh`, so each run appends one summary
line to `~/Library/Logs/devtosync.log` and any rsync errors to `devtosync.error.log`, and each log keeps only its last 1
MiB.

Already deployed by `stow-deploy --all` on macOS. To load it, or to reload it after a plist change (a loaded agent keeps
the command it was loaded with):

```bash
launchctl bootout "gui/$(id -u)/com.user.devtosync" 2>/dev/null
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.user.devtosync.plist"
```

### Cursor Extensions

```bash
while IFS= read -r ext; do
  [[ "$ext" =~ ^[[:space:]]*#|^$ ]] && continue
  cursor --install-extension "$(echo "$ext" | xargs)"
done < ~/dotfiles/stow/cursor/extensions.txt
```

### QMD LaunchAgents (Knowledge-Base Index Maintenance)

macOS port of the Linux systemd timers under `stow/local/dot-config/systemd/user/`. Three LaunchAgents keep the qmd
knowledge-base index fresh:

| Agent                  | Schedule              | What it does                                                            |
| ---------------------- | --------------------- | ----------------------------------------------------------------------- |
| `com.user.qmd-update`  | every 5 min + at load | `qmd update` (re-index changed files)                                   |
| `com.user.qmd-embed`   | every 5 min + at load | `qmd embed` with throttled batches (avoids Apple Silicon KV-cache wall) |
| `com.user.qmd-cleanup` | nightly 03:00         | `qmd cleanup` (deeper vacuum, drop stale rerank cache)                  |

After `stow-deploy --all` symlinks the plists into `~/Library/LaunchAgents/`, bootstrap them into the user's GUI domain:

```bash
bash ~/dotfiles/scripts/qmd-launchd-enable.sh
```

The script is idempotent — safe to re-run after editing a plist. Logs land in `~/dotfiles/scripts/qmd-launchd/logs/`
(gitignored). Stop an agent with `launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.user.qmd-<name>.plist`.

### Rectangle Window Manager

Installed by `brew bundle` from the Brewfile. First-launch requires Accessibility permission, then run the defaults
script to lock in the Recommended preset, enable size-cycling on repeated presses, and disable macOS native tiling so
Rectangle is the sole snapper.

```bash
# 1. Launch Rectangle once and grant Accessibility permission
open -a Rectangle
# System Settings → Privacy & Security → Accessibility → toggle Rectangle ON

# 2. Apply preferences (idempotent; re-run any time)
bash ~/dotfiles/scripts/rectangle-defaults.sh
```

Hotkeys after setup: `⌃⌥←/→/↑/↓` for halves, `⌃⌥U/I/J/K` for quarters, `⌃⌥↵` maximize, `⌃⌥⌫` restore previous size.
Repeat the same arrow to cycle 1/2 → 2/3 → 1/3 width.

### Rex app preferences

The defaults script writes every Rex app preference that differs from Rex's defaults, including MesloLGSDZ Nerd Font
Mono at 12 pt, ligatures off, font smoothing on, Display P3 off, a yellow edge on the focused pane, inactive panes
faded, remote control and developer mode on, and the 1Password SSH agent. Rex reads them at launch.

```bash
bash ~/dotfiles/scripts/rex-defaults.sh   # idempotent; quit and reopen Rex afterwards
```

Rex has no setting to tint unfocused panes. `config/shell/rex-focus-tint.zsh`, sourced from `.zshrc`, paints a pane dark
amber while it is unfocused and zsh sits at the prompt. It reads the amber from the `window-style` line of the `tmux`
package's `base.conf` and stays off when that file is missing. Focus reports are off while a command, a Ctrl-R search, or
a completion menu runs, so a focus change then does not move the tint until the next one.

### cswap auto-switching (launchd)

`config/launchd/com.user.cswap-auto.plist` runs the same minutely check as the Linux timer. It is a LaunchDaemon that
runs as your account, so it keeps running with nobody logged in. Apply the settings first, then install it:

```bash
bash ~/dotfiles/scripts/cswap-autoswitch-deploy.sh
sudo ~/dotfiles/scripts/cswap-daemon-deploy.sh
```

The daemon cannot reach the login keychain, so each account's credentials have to be in cswap's own files,
`~/.claude-swap-backup/credentials/` (mode 0600, base64 and not encrypted, as on Linux). A shell that also runs outside
the desktop login, such as a Rex pane, writes them there: run `cswap login <num>` in one for each account that
`cswap list` shows there with `no credentials`. A cswap command that saves an account from a desktop terminal, the
dashboard and the menu bar included, moves that account back into the login keychain and out of the daemon's reach, so
manage accounts from a Rex pane.

A switch reaches the Claude Code sessions that read `~/.claude/.credentials.json`, which are the ones outside the
desktop login. Claude Code started from a desktop terminal reads the login keychain first and stays on its account.

With FileVault on, nothing runs after a restart until the disk is unlocked.

Read switch decisions from `~/Library/Logs/cswap-auto.log`. A tick that finds nothing to do exits 2, which launchd
records without treating it as a crash.

### Scheduled brew and uv upgrades (launchd)

The `launchagent` package ships two agents that each upgrade at most once a day: `com.user.brew-upgrade` runs
`bu --no-greedy`, and `com.user.uv-tools-upgrade` runs `uv tool upgrade --all`. launchd fires brew every hour on the
hour and uv every hour at half past, and `scripts/upgrade/daily-gate.sh` lets a fire through only when the job has not
succeeded in the last 20 hours and the network answers. A Mac asleep overnight wakes for a few seconds at a time with no
network, so the day's run lands at the first hour the Mac is awake and online, brew half an hour ahead of uv, which `bu`
upgrades. A skipped fire writes nothing to the logs, except that an offline fire when the job has not succeeded in 48
hours writes a `WARNING:` line to its `.error.log`, so a network check that never passes cannot stop the upgrades
unnoticed. The gate records each success in `~/.local/state/dotfiles/<job>.last-success`, and deleting that file lets
the next fire run.

Their scripts in `scripts/upgrade/` load `config/shell/*.sh` because launchd reads no startup file, so the brew run
keeps the shell's analytics opt-out and cache location, and each run refuses to start unless the release cooldown from
`config/shell/supply-chain.sh` is set. Homebrew has no cooldown of its own, so `bu` holds back a formula from a
third-party tap (any tap but `brettdavies/tap`) until that many days after `brew update` wrote its formula file into the
tap's clone, along with any formula that depends on it, and prints a `Holding <formula>: …` line for each; homebrew/core
formulae are never held. Running `brew upgrade <formula>` by hand takes a held release early. After `bu`, the brew run
also installs the yazi plugins `package.toml` pins ([yazi plugin pins](#yazi-plugin-pins)); bumping the pins is the
Linux server's job. Load both once:

```bash
cd ~/dotfiles/stow && stow --dotfiles --no-folding --ignore='\.DS_Store$' --target="$HOME" launchagent
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.user.brew-upgrade.plist
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.user.uv-tools-upgrade.plist
```

A loaded agent keeps the command it was loaded with, so after a plist change unload it and load it again:

```bash
launchctl bootout "gui/$(id -u)/com.user.brew-upgrade"
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.user.brew-upgrade.plist
```

Each run appends JSON Lines to `~/Library/Logs/brew-upgrade.jsonl` or `~/Library/Logs/uv-tools-upgrade.jsonl`: a
`run.start` event, one `output` event per line the tool printed, and a `run.end` event with the outcome, a stable
`reason`, what changed, and a `next_step`. `scripts/upgrade/lib/run-log.sh` documents the schema. Anything the script
itself writes to stderr lands in the matching `.error.log`, which stays empty on a healthy run. Both agents start their
job through `scripts/launchd-run.sh`, which cuts a log past 1 MiB down to its last 1 MiB before the run, starting at the
first whole line so the JSON Lines log still parses, and keeps no older copy. A stop of the job ends the run with a
`run.end` whose reason is `script-error` and whose counts hold what it had logged, and the next fire runs it again,
since the daily gate records only a run that exits 0.

```bash
jaq -c 'select(.event == "run.end")' ~/Library/Logs/brew-upgrade.jsonl | tail -n 5
jaq -c 'select(.event == "run.end" and .outcome == "failure")' ~/Library/Logs/*-upgrade.jsonl
trash ~/.local/state/dotfiles/brew-upgrade.last-success   # without this, a run within 20 hours of a success is skipped
launchctl kickstart "gui/$(id -u)/com.user.brew-upgrade"
```

launchd runs a fire missed during sleep at the next wake and cannot order one agent after another, so when sleep spans
both fires the two start together and that uv run may use the uv that `bu` is replacing. The scheduled run skips
`--greedy`, so it leaves alone the self-updating casks whose upgrade quits their app (Ghostty, Rectangle, Telegram,
AppCleaner), which would otherwise close mid-session. A manual `bu` still upgrades them.

### Rex config and agent slots

The `rex` package deploys `~/.config/rex/init.lua` and `layout.lua` (the dev layout actions) to both machines.
agent-slot's own Lua comes from its install ([Agent slots](#agent-slots)): where it linked `slot-startup.lua`,
`init.lua` loads `agent-slots.lua` and the start-up step, which restores the operator's own tabs with rexurrect and then
gives every live slot and running prime its tab; elsewhere `init.lua` runs `rexurrect auto-restore` itself. Rex reads
`init.lua` only when it starts and on `rex config reload`, so `scripts/stow-deploy` runs `rex config reload` after it
stows the package; with no rex CLI found, or Rex not running, it says so and the deploy still succeeds.

Stow does not replace a plain file with a link, so move hand-written copies aside before the first deploy:

```bash
mv ~/.config/rex/init.lua ~/.config/rex/init.lua.pre-stow
mv ~/.config/rex/layout.lua ~/.config/rex/layout.lua.pre-stow
cd ~/dotfiles && scripts/stow-deploy rex
```

Left in place, the plain files are adopted: `stow-deploy` moves each one into `stow/rex/dot-config/rex/` over the repo's
version, links it back, and prints the diff (with `--headless`, it restores the repo's version itself). The reload that
follows then loads the old files. To recover, run `git checkout -- stow/rex/` in `~/dotfiles`, then `rex config reload`
from a Rex terminal.

Every slot and every repo session lives on the Linux server's Rex server, and Rex.app and the Rex iOS app connect to it
through the Rex login server. On the Linux server, `scripts/stow-deploy --headless --all` deploys the package, and
`bash scripts/host-jobs-enable.sh` enables and starts the units that run the Rex side of the slot layer:

- `rex-server.service` keeps the account's Rex server running with no client connected, and saves the operator's own
  tabs each time it stops, except at host shutdown.
- `rexurrect-save.timer` saves the operator's own tabs every 2 minutes, once the start-up step has restored them.

agent-slot's install links and enables the reconcile timer that matches slot tabs to the live slots
([Agent slots](#agent-slots)).

`scripts/rexurrect-deploy.sh` installs the pinned rexurrect and its zsh recorder, after checking the release's SHA-256
and GitHub attestation.

A planned restart of the Rex server, such as applying a new preview, needs no save first: `rex-server.service` saves the
operator's own tabs as it stops, and the start-up step restores them when the server starts again. While the save fails
because rexurrect never restored into the running server, which the failed-units notice at each Claude session start
names as `rexurrect-save.service`, the restart brings back the newest snapshot instead, and a tab opened after it does
not come back:

```bash
systemctl --user restart rex-server.service
```

agent-slot's README covers its keys ("Keys and tab labels") and the logs its Rex helper writes under
`~/.local/state/agent-slot-rex/`. The Mac's dev ports reach the Linux server through the `com.user.bd-tunnel`
LaunchAgent, which `launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.user.bd-tunnel.plist` loads.

### Hex dictation settings

`config/hex/settings.json` holds the settings of the Hex dictation app (`brew install --cask anomalyco/tap/hex`):
shortcuts, Labs toggles, per-app modes with their corrections, and the shared vocabulary. Hex rewrites its own file,
`~/Library/Application Support/hex/settings.json`, whenever a setting changes and when a release adds settings, so the
file is copied, not stowed, and Hex's writes never reach this checkout. The repo's copy is git-crypt encrypted, because
the vocabulary holds people's names and Hex can store calendar identifiers and an API key in the same file;
`tests/hex-settings.bats` fails when it is not.

`scripts/hex-settings.sh` compares the two, and every macOS deploy runs it without changing either. To keep what Hex
holds, copy its file over the repo's and commit it:

```bash
cp ~/Library/Application\ Support/hex/settings.json ~/dotfiles/config/hex/settings.json
```

To install the repo's, first run `scripts/hex-settings.sh` and keep anything Hex holds that the repo lacks, since
`--apply` keeps no copy of it. Then quit Hex: it keeps its settings in memory and writes all of them back on its next
save, so `--apply` waits up to 5 s for it to exit, then refuses.

```bash
/Applications/Hex.app/Contents/MacOS/hex quit
~/dotfiles/scripts/hex-settings.sh --apply
/Applications/Hex.app/Contents/MacOS/hex start
```

Hex's transforms in `~/.config/hex/hex.config.ts` are copied, not stowed: Hex refuses a config whose real path is
outside that folder, so a symlink into this repo never loads. Edit `config/hex/hex.config.ts` here, then run
`scripts/hex-config.sh --apply`; Hex reloads it within a second, and every macOS deploy reports drift between the two
without overwriting either.

### fseventsd memory check

After a flood of file events, fseventsd can hold gigabytes it never gives back and keep a core busy for days, and every
program that watches files through FSEvents stalls while it registers, Claude Code's startup included.
`scripts/fseventsd-check.sh` compares the daemon's resident memory with ten times the memory budget launchd gives it
(`jetsam memory limit` in `launchctl print system/com.apple.fseventsd`, 30 MB). When the daemon is over, the script
prints one `WARNING:` line with the reset command and exits 1; otherwise it prints nothing. A SessionStart hook in
`~/.claude/settings.json` runs it with `--claude-hook`, which turns the warning into hook JSON: every new Claude Code
session shows it under the startup banner and adds it to Claude's context. The script also runs by hand.

Restarting the daemon resets it, and launchd starts a new one at once:

```bash
sudo killall fseventsd
```

`launchctl kickstart` refuses the restart while System Integrity Protection is on. The restart erases the daemon's event
history, so Spotlight, Dropbox, and iCloud Drive may rescan for a few minutes.

## Linux Server Setup

### Rust toolchains

Rust lives only on the Linux hosts. Install rustup with the minimal profile, so no toolchain ever pulls the docs in the
first place:

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- --profile minimal
```

`scripts/stow-deploy` reconciles the setting on every deploy once the `cargo` package is installed, so a host that
already has rustup gets it without a manual step, and one someone set back to `default` is repaired. Neither hook helps
a toolchain that is already on disk, which is why the flag matters more than the cleanup.

There is no environment variable for this. rustup reads the profile from `~/.rustup/settings.toml`, which it rewrites
itself, so the value can be neither exported from `config/shell` nor stowed: a symlink there would be written through
into the repo.

A repo can close the gap independently of machine state with `profile = "minimal"` in its `rust-toolchain.toml`, which
rustup honors when it auto-installs the pinned toolchain.

The default profile bundles `rust-docs`, roughly 800MB of offline HTML per toolchain and 2.4GB across the three pinned
here. Nothing reads it: the host has no browser, and API lookups go to docs.rs. `minimal` still honors the
`components = ["rustfmt", "clippy"]` line in each repo's `rust-toolchain.toml`, so pinned repos get what they ask for
and nothing else.

The setting governs new installs. Removing it from toolchains already on disk is a separate step, and `rustup update`
preserves whatever component set a toolchain currently has:

```bash
for tc in $(rustup toolchain list | awk '{print $1}'); do
  rustup component remove rust-docs --toolchain "$tc" 2>/dev/null || true
done
```

### Rust build output sweep (systemd)

Cargo cleans its own download cache but never a project's `target/`, which keeps every unit each toolchain, feature set
and flag combination ever built. The `cargo` package ships `cargo-target-sweep` and a weekly timer that delete build
output under `~/dev` no build has used in 14 days; `cargo-target-sweep --help` lists its passes. It needs the
`cargo-sweep` formula from the Brewfile. Enable the timer once per host:

```bash
brew install cargo-sweep
systemctl --user daemon-reload
systemctl --user enable --now cargo-target-sweep.timer
```

Preview a run with `cargo-target-sweep --dry-run`, change the window with `CARGO_TARGET_SWEEP_DAYS`, and read past runs
with `journalctl --user -u cargo-target-sweep`. Lingering must be on for the timer to fire while logged out
(`loginctl enable-linger $USER`).

### SSH session locale

A minimal server has no `locales` package and generates only `C.UTF-8`, which `/etc/default/locale` selects. macOS
clients send `LANG=en_US.UTF-8` and Ubuntu's stock sshd accepts it, so every session lands on a locale the box cannot
set and glibc falls back to plain C: `perl` warns on each run, `shellcheck` aborts its report at the first non-ASCII
character, and `sort` and `grep` lose multibyte awareness. Installing `locales` (17 MB) works but adds a package the
server does not otherwise need. Stop accepting the variable instead; `pam_env` then supplies the box default:

```bash
sudo ~/dotfiles/scripts/sshd-locale-deploy.sh
```

The script strips `LANG` and `LC_*` from every `AcceptEnv` directive (main file and `sshd_config.d/` drop-ins),
validates with `sshd -t`, reloads sshd, and is safe to re-run. Sessions already open keep their value, as does a tmux
server started from one; `tmux set-environment -g LANG C.UTF-8` fixes new panes without a restart. The `ssh` package
pins `SetEnv LANG=C.UTF-8` on the affected host entries as the client-side half, so a server that still accepts the
variable gets the right value anyway.

### Kernel settings

`config/sysctl.d/` holds the kernel settings for Linux hosts. `60-pipe-user-pages.conf` turns off
`fs.pipe-user-pages-soft`: once a user's pipes pass that limit, the kernel creates each new pipe at 8 KiB instead of 64
KiB, and tools that write a large block before the reader starts (actionlint feeding shellcheck, for one) hang. A
desktop app with many helper processes, plus the shells of a busy session, is enough to pass it.

```bash
sudo ~/dotfiles/scripts/sysctl-deploy.sh   # copy to /etc/sysctl.d, restart systemd-sysctl, read each key back
~/dotfiles/scripts/sysctl-deploy.sh --check  # read-only drift check, no root
```

The change takes effect for pipes created after the deploy, with no reboot. A pipe that already exists keeps its size.

### Ollama Host-rewrite proxy (Caddy)

Ollama binds to loopback only (`127.0.0.1:11434`) and 403s any request whose `Host` header is not localhost
(DNS-rebinding protection). Tailscale Serve forwards the original tailnet Host (`ollama.<tailnet>.ts.net`), so the
`svc:ollama` VIP cannot reach Ollama directly. A loopback Caddy proxy rewrites `Host` to localhost before forwarding,
which keeps Ollama off the network. Deploy and enable it before pointing the serve VIP at it:

```bash
brew bundle --file=~/dotfiles/stow/brew/Brewfile          # installs caddy on Linux
cd ~/dotfiles/stow && stow --dotfiles --no-folding --target="$HOME" caddy
systemctl --user daemon-reload
systemctl --user enable --now caddy.service
```

Caddy listens on `127.0.0.1:11500` only and forwards to `127.0.0.1:11434`.

### Tailscale Serve

The GPU server serves `svc:ollama` over Tailscale Serve as a tailnet service VIP, the single embedding backend shared
across the tailnet. tailscaled keeps serve config in its own state, but a binding can be dropped by a daemon restart or
version upgrade while the `AdvertiseServices` pref survives, leaving a service advertised with nothing bound.
Re-establish the config in one idempotent run (the script fail-fasts if the Caddy proxy above is not up):

```bash
bash ~/dotfiles/scripts/tailscale-serve-setup.sh
```

The script binds `https://ollama.<tailnet>/` to `127.0.0.1:11500` (svc:ollama, then Caddy, then Ollama) and
`https://codex-proxy.<tailnet>/` to `127.0.0.1:8080`, then `https://openseo.<tailnet>/` to `127.0.0.1:8946`
(svc:openseo) where `~/.config/openseo/local.env` exists, and prints `tailscale serve status`. svc:openseo binds only
once OpenSEO is healthy and has an account, and the unit fails while OpenSEO is down (`docs/runbooks/openseo.md`). It is
gated to that one host and safe to re-run.

Last, it binds `https://qmd.<tailnet>/` to `127.0.0.1:8181` (svc:qmd), whose `/mcp` path is the MCP endpoint every
machine searches through. Define the service in the Tailscale admin console and grant it to the machines that may search:
qmd asks for no credential, so a machine the grant admits can read every indexed collection. Then start the server and
re-run the script:

```bash
systemctl --user enable --now qmd-mcp.service
bash ~/dotfiles/scripts/tailscale-serve-setup.sh
curl -sf https://qmd.<tailnet>/health
```

To re-apply it automatically, install the unit that runs it every time tailscaled starts, at boot and after every
tailscaled restart or upgrade. It runs as the Tailscale operator and retries every 30 seconds until the upstreams
answer:

```bash
sudo ~/dotfiles/scripts/tailscale-serve-deploy.sh
```

> **One-time admin step:** the service host must be approved once in the
> [admin console](https://login.tailscale.com/admin/services/svc:ollama). An advertised-but-unapproved host gets no VIP
> and the script's binding routes nowhere. The same step applies to
> [svc:openseo](https://login.tailscale.com/admin/services/svc:openseo).

### Rex login server

The Rex login server lets Rex for Mac use the GPU server as a remote host. Each connection runs as the account the caller
is mapped to, on the same server a local `rex` command reaches, so local and remote see the same sessions. It identifies
callers by their Tailscale login, through the host's own tailscaled, and `/etc/rex/accounts.jsonc` maps each login to an
account. A tagged device has no login, so the file lets in every device tagged `tag:devbox` as the same account: any
process on such a device can open a terminal as that account, with no password or key. The script refuses root.

Install the `rex` package first with the install command on Superlogical's
[Linux install page](https://www.superlogical.com/rex/docs/linux/installation), on the preview channel. Until the first
release, the repository requires the pre-release token from that page in `REX_PACKAGE_TOKEN`, and the script saves it in
`/etc/apt/auth.conf.d/rex.conf` for later upgrades:

```bash
curl -fsSL -u "rex:$REX_PACKAGE_TOKEN" https://pkgs.superlogical.com/rex/install.sh | sh -s -- --channel preview
```

Then write the accounts file and the tailnet listener, and enable the service. `--login` is the Tailscale login to let
in, and it gets the account that runs `sudo` unless `--account` names another:

```bash
sudo ~/dotfiles/scripts/rex-login-server-deploy.sh --login <tailscale-login>
```

The listener is plain HTTP on port 7297 of the host's tailnet addresses, which WireGuard encrypts. In Rex for Mac,
choose **Add Remote Host…** and enter the host's tailnet name. The client tries HTTPS on 443 and 7297 before HTTP
on 7297. `rex client ls` on the server shows each connected client's Tailscale login, or a tagged device's tag, in its
`principal` column.

### cswap auto-switching (systemd)

The `cswap` package ships a oneshot unit and the timer that drives it. Apply the settings first, then enable the timer
rather than the service:

```bash
bash ~/dotfiles/scripts/cswap-autoswitch-deploy.sh
cd ~/dotfiles/stow && stow --dotfiles --no-folding --target="$HOME" cswap
systemctl --user daemon-reload
systemctl --user enable --now cswap-auto.timer
```

Read switch decisions with `journalctl --user -u cswap-auto`. Lingering must be on for the timer to run while logged out
(`loginctl enable-linger $USER`); without it the timer looks enabled and never fires after a reboot.

A tick exits 2 when there is nothing to do and 3 when every account is spent and the credential is held. The unit counts
both as success, so the failed-unit list stays meaningful.

### Agent slots

agent-slot hands out clones of a repo for parallel Claude agents ([README](README.md#parallel-agents)). It lives in a
repo of its own, and its checkout at `~/dev/agent-slot` is the live install. Clone it there from GitHub on the Linux
server, or from the Mac's own hub on the work Mac, after the dotfiles packages are deployed, since its `slots.conf`
sources the `tmux` package's `base.conf` and its commands read `~/.config/agent-slot/` from `agent-slot-config`:

```bash
git clone git@github.com:brettdavies/agent-slot.git ~/dev/agent-slot   # the Linux server
git clone ~/git/agent-slot.git ~/dev/agent-slot                        # the work Mac
```

The work Mac's hub is the bare repository it keeps at `~/git/agent-slot.git`; a Mac without one clones from GitHub, as
the Linux server does.

On the Linux server, agent-slot also needs `lsof`:

```bash
sudo apt install lsof
```

Then run its install, which links the two commands into `~/.local/bin`, the five slot hooks into `~/.claude/`, the Rex
Lua into `~/.config/rex/`, `slots.conf` into `~/.config/tmux/`, and the skill into `~/.claude/skills/agent-slot`. It
leaves alone any path that already holds something else and names it (`path-foreign`); `--check` changes nothing and
reports what is not in place:

```bash
~/dev/agent-slot/scripts/install
~/dev/agent-slot/scripts/install --check
```

Rex loads the Lua it linked at its next config reload. `cd ~/dotfiles && scripts/stow-deploy rex` runs one and finds the
rex CLI on either machine; on the Mac, where that CLI is not on `PATH`, a bare `rex config reload` works only from a Rex
terminal.

`stow/claude/dot-claude/settings.json` already holds the slot hooks' entries and `skipDangerousModePermissionPrompt`,
and `init.lua` already requires the two modules, so the install's closing reminders about both need nothing more here.
Update with `git -C ~/dev/agent-slot pull --ff-only`, then `~/dev/agent-slot/scripts/install --check`, and run the
install again after a pull that adds a file. On the Linux server, run `systemctl --user daemon-reload` after a pull that
changes one of agent-slot's units.

On the Linux server, the install also links agent-slot's systemd user units into `~/.config/systemd/user/` and enables
their timers: the reconcile, sweep, and warm passes, and the daily prune of orphaned clients on the `agent-slots` tmux
server. Then check the prerequisites, and trust the slot paths of the repos you start agents on. `warm` trusts slot
paths only for a repo whose prime checkout you have already trusted in Claude, which the new-agent key's first press in
the repo's Rex session lets you do, by opening its prime and showing Claude's trust dialog:

```bash
agent-slot doctor
agent-slot-rex doctor
agent-slot warm <repo>
```

Each doctor names what else is missing, with the command that fixes it, and `~/dev/agent-slot/scripts/install --check`
names any of agent-slot's timers that is not running.

### Scheduled brew and uv upgrades (systemd)

The `local` package ships `brew-upgrade` and `uv-tools-upgrade`, oneshot units on daily timers at 02:35 and 04:30 that
run the same `scripts/upgrade/` scripts as the macOS agents. The uv unit is ordered after the brew unit, so catch-up
runs after downtime still upgrade uv first, and each unit has a start timeout (2 hours for brew, 1 hour for uv) so a
wedged fetch fails the run instead of holding the unit. On a host with Ad Astra's data jobs, both skip the night when a
launch is near or not reviewed yet, and test afterwards that yt-dlp still reads a broadcast on X. Like the server's
other scheduled jobs they carry a host condition, so a deploy leaves them inert on every other Linux host. On the
server, a deploy restarts only timers that are already enabled, so both stay off until `scripts/host-jobs-enable.sh`
enables them with the rest:

```bash
bash ~/dotfiles/scripts/host-jobs-enable.sh
```

Both write the same JSON Lines run log as the macOS agents, to the journal under the identifiers `brew-upgrade` and
`uv-tools-upgrade`. Query by identifier (`-t`) rather than by unit (`-u`): the unit also matches systemd's own
plain-text "Starting" and "Finished" lines, which stop `jaq` at the first one. Each line carries a syslog priority, so
journald files error lines at priority 3 and warnings at 4, and the `run_id` of a systemd run is its invocation ID:

```bash
journalctl --user -t brew-upgrade -o cat | jaq -Rc 'fromjson? | select(.event == "run.end")' | tail -n 5
journalctl --user -t brew-upgrade -t uv-tools-upgrade -p warning -o cat
systemctl --user start brew-upgrade.service
```

An upgrade deletes the kegs it replaces while processes still run their binaries. After `bu`, the brew job restarts each
long-running user service still running a removed binary (`caddy.service`, `qmd-serve.service`) with
`systemctl --user try-restart`, and counts the restart only if the unit is still active three seconds later and systemd
has not restarted it on its own meanwhile. A restart that fails or does not stay up is a warning. Everything else on a
removed binary is left running and reported as a warning: a oneshot or a transient `systemd-run` unit, whose restart
would rerun its command, and session processes such as tmux. The scan runs as you, so another user's processes, system
services among them, are never seen. `run.end` lists each one under `stale_processes` with what was done:

```bash
journalctl --user -t brew-upgrade -o cat | jaq -Rc 'fromjson? | select(.event == "run.end") | .stale_processes' | tail -n 1
```

Lingering must be on for the timers to fire while logged out (`loginctl enable-linger $USER`).

#### yazi plugin pins

After `bu`, the brew job runs `ya pkg install --discard` on both operating systems, so the installed yazi plugins and
flavor match what `stow/yazi/dot-config/yazi/package.toml` pins; `scripts/stow-deploy` runs the same install after a
`$HOME` deploy that stows yazi. A failed install is a warning in the run log; the run still succeeds.

`--discard` is what moves an installed package to a new pin. Without it, ya refuses to replace a package whose files
differ from the hash `package.toml` records, and after a pin moves, the old revision's files always do: the install
stops at the first such package with `You have modified the contents of the ...` and leaves every package where it was.
`package.toml` owns the installed plugins and flavor, so nothing under them is a local edit to keep. To install by hand,
run `ya pkg install --discard`.

On the server, the job also keeps the pins working with the yazi Homebrew installs. When `yazi --version` differs from
the version the pins were last proven on (`~/.local/state/dotfiles/yazi-pins-proven`), it runs
`scripts/upgrade/yazi-pins.sh`, which:

1. Clones `dev` into a scratch directory and, for each upstream repo, takes the newest commit that reached its default
   branch at least `YAZI_PINS_COOLDOWN_DAYS` days ago by GitHub's push time, never moving a pin backwards.
   `config/shell/supply-chain.sh` sets that to the release cooldown every package manager on the machine uses.
2. Installs those revisions into a scratch HOME, where `ya` records their hashes, and runs yazi on them in a private
   tmux server: the git sign must render, no fetcher may fail or stay pending, and a Markdown file must preview through
   piper.
3. When the hashes changed and the check passes, opens a PR to `dev`, waits up to 30 minutes for its checks (updating
   the branch if `dev` moved), squash-merges it at the head the checks passed on, and fast-forwards `~/dotfiles` when it
   is on `dev` and git can fast-forward, then runs `ya pkg install --discard`.

`run.end` reports the result under `yazi_pins`, `null` on runs that did not bump:

```bash
journalctl --user -t brew-upgrade -o cat | jaq -Rc 'fromjson? | select(.event == "run.end") | .yazi_pins' | tail -n 1
```

| `outcome`    | `reason`                                                                                       | Meaning                                                                                                             |
| ------------ | ---------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `bumped`     | `pr-merged`                                                                                    | The PR merged; `host_update` says whether `~/dotfiles` was pulled, and `next_step` gives the pull when it was not   |
| `not-needed` | `up-to-date`                                                                                   | The current pins work with this yazi; `value` names any candidate that failed the check                             |
| `waiting`    | `cooldown`                                                                                     | No pins passed, and a pinned plugin changed upstream within the gate; the next daily run retries                    |
| `failed`     | `check-failed`                                                                                 | No pins passed, and nothing newer is upstream; the saved screen is in `~/.local/state/dotfiles/yazi-pins-check.txt` |
| `failed`     | `ci-failed`, `ci-timeout`, `merge-failed`, `pr-open`                                           | The PR's checks, merge, or ownership; `next_step` names the `gh` command to inspect it                              |
| `failed`     | `upstream-unreachable`, `git-failed`, `gh-failed`, `hash-failed`, `bad-output`, `script-error` | A step failed before a PR existed, or the job ended mid-bump; the next daily run retries                            |
| `failed`     | `cooldown-unset`                                                                               | Whatever started the bump never loaded `config/shell/supply-chain.sh`; `next_step` reruns it with that file         |

Only `bumped` and `not-needed` write the stamp, so every other outcome retries on the next daily run. The bump also runs
by hand, with the same output and exit codes (0 done, 75 waiting, 1 failed):

```bash
~/dotfiles/scripts/upgrade/yazi-pins.sh --help
```

## Restart Shell

```bash
exec zsh
```
