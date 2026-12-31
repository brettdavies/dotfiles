# Dotfiles Project Instructions

## Deployment Context

This repository is a **configuration store** deployed to thousands of headless Ubuntu servers, plus the development
macOS machine. Everything must be fully automated -- no manual steps, no interactive prompts, no human intervention
during deployment.

- **macOS (development):** Single machine, interactive use, 1Password desktop app available
- **Ubuntu servers (headless):** Thousands of machines, non-interactive, no GUI, no 1Password desktop app
- **Default shell:** zsh on all machines (macOS and Ubuntu)
- **This repo is config-only** — configuration payloads plus the scripts that deploy them.

### Automation Requirements

- Clone + unlock + stow must be scriptable with zero interaction
- Git hooks auto-install via `core.hooksPath` (no manual `cp` commands)
- Shell environment must work for both interactive and non-interactive zsh
- Git signing must work headless (ssh-keygen fallback, no 1Password dependency)
- Per-host overrides via `~/.config/git/local` (not tracked in repo)

---

## Stow Packages

Packages live in `stow/<package-name>/`. Files use the `dot-` prefix convention:

- `stow/git/dot-config/git/ignore` becomes `~/.config/git/ignore`
- `stow/zsh/dot-zshrc` becomes `~/.zshrc`

Stow's `--dotfiles` flag converts `dot-` to `.` automatically. **Requires Stow >= 2.4.0** — versions 2.3.x have a bug
where `--dotfiles` fails with nested `dot-` directories. Install via Homebrew/Linuxbrew (Ubuntu 24.04 apt only has
2.3.1).

To add a new package:

1. Create `stow/<package-name>/` with `dot-` prefixed files
2. Add the package name to `SHARED_PACKAGES` or `DESKTOP_PACKAGES` in `scripts/stow-deploy`
3. If the package genuinely cannot deploy through stow, add it to `NOT_DEPLOYED` in `tests/stow-deploy-packages.bats`
   with the reason instead

A `stow/` directory in no package set and no exemption list fails `tests/stow-deploy-packages.bats`. That gate exists
because the alternative failure is silent: the machine it was hand-stowed on works, and the next host simply lacks the
config with nothing pointing back at the omission.

**Tree folding:** `stow-deploy` passes `--no-folding` globally. This prevents stow from creating directory-level
symlinks (which would pollute the repo when programs write into symlinked dirs). Individual file symlinks are created
instead. No per-package opt-in is needed.

### Conflict Resolution (`scripts/stow-deploy`)

GNU Stow has no `--force` flag. The `scripts/stow-deploy` wrapper handles three conflict types:

| Conflict            | Cause                                 | Resolution                                                           |
| ------------------- | ------------------------------------- | -------------------------------------------------------------------- |
| Non-stow symlink    | Manually created absolute symlink     | Remove symlink, restow                                               |
| Existing plain file | Config created by installer           | `--adopt` moves file into package, then review or auto-restore       |
| Tree folding        | Directory-level symlink pollutes repo | Detected and resolved pre-deploy; `--no-folding` prevents recurrence |

**Usage:**

```bash
scripts/stow-deploy --all                     # macOS: shared + desktop packages
scripts/stow-deploy --headless --all          # headless: shared packages only
scripts/stow-deploy ghostty cursor            # shared defaults + explicit extras
scripts/stow-deploy --headless --only claude  # exactly the named packages
```

**Flags:** `--all` expands to `SHARED_PACKAGES` + `DESKTOP_PACKAGES` (macOS) or `SHARED_PACKAGES` only (Linux). Without
`--all`, extra args extend `SHARED_PACKAGES`; `--only` deploys exactly the named packages instead. `--headless`
auto-restores repo versions after adopt, and refuses to adopt into a package whose `stow/<package>/` has uncommitted
changes, since the restore would overwrite them; it lists that package under `FAILURES` and deploys the rest. A package
holding any file `.gitattributes` marks `filter=git-crypt` requires git-crypt unlock first: `stow-deploy` refuses to
deploy it while that file is still ciphertext, and names the file.

### System-Level Units (`config/systemd/system/`)

System-level systemd units (targeting `/etc/systemd/system/`) are **not** managed by stow. Stow targets `$HOME` and
creating symlinks from root-owned system paths into a user-owned directory is a security concern. Instead, these units
are version-controlled in `config/systemd/system/` and deployed via dedicated scripts that `sudo cp` them into place.

**Current units:**

- `mnt-nas.mount` + `mnt-nas.automount` — deployed by `scripts/nas-deploy.sh`
- `apparmor-playwright.service` — deployed by `scripts/apparmor-deploy.sh` alongside the profile it reloads at boot
- `tailscale-serve-setup.service`: deployed by `scripts/tailscale-serve-deploy.sh`, which fills in the Tailscale
  operator and checkout path; re-runs `scripts/tailscale-serve-setup.sh` on every tailscaled start
- `rex-login-server.service.d/tailnet-listen.conf`: a drop-in for the unit the `rex` package ships, deployed by
  `scripts/rex-login-server-deploy.sh` together with `/etc/rex/accounts.jsonc`, which it renders from
  `config/rex/accounts.jsonc` with the Tailscale login given on its command line; the file also lets in devices tagged
  `tag:devbox`

**Pattern for adding new system-level units:**

1. Create the unit file in `config/systemd/system/`
2. Create or extend a deploy script in `scripts/` that copies and activates the unit
3. Do NOT add to `stow/` or `SHARED_PACKAGES`

### AppArmor Profiles (`config/apparmor.d/`)

System-level AppArmor profiles follow the same "not managed by stow" rationale as systemd units. They live in
`config/apparmor.d/` and are deployed via `scripts/apparmor-deploy.sh`, which copies every file to `/etc/apparmor.d/`
and reloads it with `apparmor_parser -r`. Profiles persist across reboots.

**Current profiles:**

- `playwright` — grants `userns` to Playwright's bundled Chromium binaries so the browse tool works on Ubuntu 24.04.
  Without this, Chromium fails sandbox init under `kernel.apparmor_restrict_unprivileged_userns=1`.

**Pattern for adding new profiles:**

1. Drop the profile file in `config/apparmor.d/` (filename must match the `/etc/apparmor.d/` target exactly)
2. Re-run `sudo scripts/apparmor-deploy.sh` — it copies every file in the directory and reloads each one
3. Do NOT add to `stow/` or `SHARED_PACKAGES`

### Kernel Settings (`config/sysctl.d/`)

Kernel settings follow the same copy rule. They live in `config/sysctl.d/` and are deployed by
`scripts/sysctl-deploy.sh`, which copies every `.conf` file to `/etc/sysctl.d/`, restarts `systemd-sysctl.service`, and
reads each key back from `/proc/sys`. The restart re-applies every drop-in in boot order, so a passing run also shows
the value survives a reboot; the read-back is the real gate, because neither the restart nor `sysctl --system` fails
when a later-sorting file overrides a key. `scripts/sysctl-deploy.sh --check` runs the same read-back without root and
changes nothing. `tests/sysctl-deploy.bats` drives the copy through `--dest DIR` and the read-back through a sandbox
`SYSCTL_PROC_DIR`.

**Current drop-ins:**

- `60-pipe-user-pages.conf` — sets `fs.pipe-user-pages-soft = 0`. Past the stock soft limit, the kernel creates every
  new pipe for that user at 8 KiB instead of 64 KiB, and any tool that writes more than 8 KiB before the reader starts
  blocks forever.

To add a setting, drop a file in `config/sysctl.d/`, run `sudo scripts/sysctl-deploy.sh`, and do not add it to `stow/`.

### /tmp on disk (`scripts/tmp-on-disk-deploy.sh`)

Ubuntu 26.04 mounts a tmpfs on `/tmp` through `tmp.mount`, sized at half of RAM; 24.04 ships the unit inactive. A tmpfs
would turn the agent scratch kept under `/tmp` into memory pressure, and writes past its size fail with `ENOSPC`.
`scripts/tmp-on-disk-deploy.sh` keeps `/tmp` on the root file system by masking the unit: as root it writes the link
`/etc/systemd/system/tmp.mount` to `/dev/null`, which is what `systemctl mask` writes, and runs
`systemctl daemon-reload`. A mask can exist before its unit does, so on 24.04 it changes nothing, and it applies from
the next boot. A `tmp.mount` there that is not the mask is refused and left in place: once read, move it out of
`/etc/systemd/system` and rerun the deploy.

On a host whose `/etc/fstab` mounts a disk on `/tmp`, systemd generates `tmp.mount` from that line and a mask would stop
it, so the script writes no mask there and fails on one it finds, naming `sudo systemctl unmask tmp.mount`. On every
host it also copies `config/tmpfiles.d/tmp.conf` to `/etc/tmpfiles.d/`. That rule empties `/tmp` at boot and keeps files
for 30 days, which is 24.04's default; 26.04's own rule deletes files after 10 days and does not empty `/tmp` at boot.
The copy replaces the vendor's whole `tmp.conf`, so files in `/var/tmp` are not cleaned by age on 26.04 either.

`scripts/tmp-on-disk-deploy.sh --check` runs without root and changes nothing. It exits 0 when the mask is in place (or
absent, where `/etc/fstab` mounts a disk on `/tmp`), the cleaning rule matches the repo's, and `findmnt -T /tmp` names a
file system other than tmpfs. It exits 1 when one of those is wrong, or until the next boot when `/tmp` is still a
tmpfs or `/etc/fstab`'s disk is not mounted there.
Every failure is a `FATAL:` line on stderr followed by the command that resolves it, such as
`sudo …/tmp-on-disk-deploy.sh` or `sudo systemctl reboot`; a host that is not Linux exits 0 with a `NOTE:`, and a usage
error exits 2. `--dest DIR` writes the mask and the rule under `DIR` with no root check and no reload,
`--check --dest DIR` reads them there, and the platform check covers both. `tests/tmp-on-disk-deploy.bats` drives the
script through `--dest DIR`, with stub `findmnt`, `systemctl`, and `uname`.

### NVIDIA apt files (`config/apt/`)

Linux GPU hosts on Ubuntu's `-server` NVIDIA driver only. `config/apt/preferences.d/00-nvidia-server-branch.pref` pins
every package built from the non-server driver source (`src:nvidia-graphics-drivers` and `-NNN`), plus the `nvidia-open`
and `cuda-drivers` metapackages, to -1 from every origin, so a plain name such as `libnvidia-encode-580` or NVIDIA's
unversioned `cuda-drivers` cannot remove the `-server` userspace. apt takes the first matching pin in file order, and
the `00-` prefix keeps the guard ahead of the `nvidia-driver-pin` file NVIDIA's pinning package installs. The guard does
not refuse another branch's `-server` add-ons (`nvidia-fabricmanager-580`), which remove the loaded branch; the
runbook's simulation step catches those. A host moving to the non-server driver removes the guard first.

`config/apt/apt.conf.d/52-nvidia-by-hand` keeps unattended-upgrades off the NVIDIA driver packages and prebuilt modules:
an upgrade replaces the userspace under the loaded module and breaks GPU programs until a restart. The driver is
upgraded by hand and followed by a restart. Security updates for every other package still install on their own.

`scripts/nvidia-deploy.sh` copies both files to the same place under `/etc/apt/` as root; `--check` compares without
root, and `--dest DIR` is the test seam. Whether apt honours the copy is a resolution question: `nvidia-gpu-verify`
(`stow/local/dot-local/bin/`) asks `apt-cache policy`, and runs `--check` for the copies themselves. It also checks the
installed packages against the loaded module: the five add-ons and every other package of a `-server` driver source at
its branch and version, and no installed package matching the guard's `src:` patterns, which it reads from the repo's
guard. An add-on marked auto-installed fails when only another branch's package depends on it, since removing that
package lets autoremove take the add-on, and each removal it prints marks such an add-on manual first. It checks that
DKMS built the module for every kernel in `/boot` and that dpkg configured the `nvidia-dkms` package, and NVENC, NVDEC,
and Vulkan. On the Linux server its user timer runs it daily, and a failed run sets the unit's status text to the number
of FAILs, the first FAIL, and its `next:` line, which the failed-units notice shows at session start.
`tests/nvidia-deploy.bats` resolves the guard with real apt against a sandbox repository of stub packages;
`tests/nvidia-gpu-verify.bats` stubs `dpkg-query`, `apt-cache`, `apt-mark`, `vulkaninfo`, `python3`, `timeout`, `dkms`,
and `systemd-notify`. Runbook: `docs/runbooks/headless-gpu-server-nvidia-driver.md`.

### The Linux server's disks and accounts

The Linux server runs Ubuntu 26.04 from its own system disk and keeps its user data on a second disk, mounted at
`/data`. `/etc/fstab` binds `/data/home/<user>`, `/data/home/linuxbrew`, and `/data/tmp` over `/home/<user>`,
`/home/linuxbrew`, and `/tmp`, and takes swap from `/data/swap.img`; the ollama models are in `/data/ollama`. The system
disk can therefore be reinstalled without touching the user data.

It has two accounts. The admin account has sudo and its home on the system disk, so it works without the data disk. The
everyday account, which owns this checkout and runs the agents, has no general sudo, only a short list of exact
passwordless commands. A `sudo ~/dotfiles/…` line printed here or by a script is run from the admin account with the
checkout's full path in place of `~`. The server has no OpenSSH: Tailscale SSH and the keyboard are the ways in, and
`sshd-locale-deploy.sh` has nothing to edit there.

Docker on the server is rootless: the everyday account runs its own daemon as the user unit `docker.service`, keeps
images in `~/.local/share/docker`, and reaches it through the `rootless` Docker context, so neither the account nor a
container has root on the host. Ubuntu's `uidmap` package and `dockerd-rootless-setuptool.sh install`, run as that
account, set it up. Number 0 in a container is the account; any other number is one of the account's subordinate IDs,
which cannot write to files the account owns. Containers reach the GPU with `--gpus all`.

### SSH Daemon Locale (`scripts/sshd-locale-deploy.sh`)

There is no config file to copy for this one. `AcceptEnv` accumulates across `/etc/ssh/sshd_config` and every
`sshd_config.d/*.conf` drop-in, so a drop-in cannot cancel Ubuntu's stock `AcceptEnv LANG LC_*`; the script edits the
directives in place, validates with `sshd -t`, and reloads sshd. With the client locale no longer accepted, `pam_env`
supplies `LANG` from `/etc/default/locale` (`C.UTF-8`) to each session. The client side of the same fix is the
`SetEnv LANG=C.UTF-8` on the affected host entries in the `ssh` package. `tests/sshd-locale-deploy.bats` exercises the
rewrite through `--config PATH`, which skips the root check, validation, and reload.

### SSH Host Keys (`scripts/hostkey-rotate.sh`)

`scripts/hostkey-rotate.sh` moves one host's sshd to a single RSA-4096 host key, one verb at a time. Brett runs each verb
by hand, and each one resumes from the state it reads off the host: `original`, `staged`, `swapping`, `swapped`,
`rotated`, or `drift`. `check`, `stage`, `swap`, and `empty` act as root on the target. The controller streams
`scripts/hostkey-rotate/host.sh`, `swap.sh`, and `platform.sh` to `bash -s`, through `sudo` for `--host local`
(`sudo -n` for `check`, which never prompts) and through `ssh <alias>` otherwise, with `sudo -n` unless the login is
root. macOS's sudo runs `/bin/bash` 3.2, so those three files use no bash 4 construct. `pin` and `prune`, in
`scripts/hostkey-rotate/client.sh`, run on a client and change only its `known_hosts` and the pin cache under
`$XDG_STATE_HOME/hostkey-rotate`.

- `check` prints the state, what each port serves, tailscaled's own keys, and trash-cli, and exits 0 only once the host
  is `rotated`.
- `stage` saves every old host key to 1Password through `scripts/key-save-1p.sh`, on macOS through `--save-via` and a
  Linux host. It marks each key in `/etc/ssh/hostkey-rotate.saved` and makes `ssh_host_rsa_key.new`.
- `pin` adds `<alias> ssh-rsa` lines for the current and staged keys to the client's `known_hosts`, and caches the old
  keys. The target is the untrusted party here: each key it names must be one `ssh-rsa` line and its current key one
  `ssh-keyscan` reads from the address and port `ssh -G` gives the alias, or `pin` writes nothing, and the cache keeps
  only the keys `ssh-keyscan` returns.
- `swap` moves the staged key into place and writes the `HostKey` line. When sshd does not then serve that key alone,
  it rolls back. Otherwise it records each old key file with its fingerprint in `/etc/ssh/hostkey-rotate.trashed`,
  trashes those files as root, and schedules a tailscaled restart.
- `empty` empties those files from root's trash once `check`'s served test passes.
- `prune` drops the old keys' lines for that alias from the client's `known_hosts`, and never a marker line
  (`@revoked`, `@cert-authority`), since `ssh-keyscan` does not prove the host holds a key it offers.

The line `HostKey /etc/ssh/ssh_host_rsa_key` goes in the drop-in `/etc/ssh/sshd_config.d/10-hostkey-rsa.conf` on Debian
and macOS. On Unraid it goes before the first `Match` in both `/boot/config/ssh/sshd_config` and `/etc/ssh/sshd_config`,
and the served test also requires the flash's `ssh_host_rsa_key` to be `/etc/ssh`'s and its `sshd_config` to hold the
line, since the next boot copies the flash over `/etc/ssh`. With that line in place, sshd serves none of the key files
the OS regenerates (Debian's postinst, macOS's `sshd-keygen-wrapper`, Unraid's `rc.sshd`), so they are harmless: `check`
lists them as `unserved`. `swap`'s rerun and `empty` list a recorded path as `regenerated` when its key's fingerprint
differs from the record's. A path that still holds its recorded key is trashed again by `swap`'s rerun and fails
`empty`. Errors read `ERROR: <reason>: <message>`, then `changed:` and `next:`, from `bad-usage`, `sudo-refused`,
`host-key-unverified`, `unreachable`, `unsupported-platform`, `unsupported-sshd`, `tailscale-own-keys`, `wrong-state`,
`not-staged`, `old-keys-not-saved`, `not-swapped`, `host-output-invalid`, `no-pin-cache`, `trash-missing`,
`sshd-config-invalid`, `extra-hostkey`, `readback-mismatch`, `trash-not-empty`, `save-failed`, and `internal`.
`tests/hostkey-rotate.bats` drives every verb against sandbox roots through `HOSTKEY_ROOT`, `HOSTKEY_KNOWN_HOSTS`, and
`HOSTKEY_STATE_DIR`. It stubs `sudo`, `ssh`, `sshd`, `ssh-keyscan`, trash-cli, and the service managers.

### launchd User PATH (`config/launchd/user-path`)

macOS only. `config/launchd/user-path` holds one line: the PATH launchd hands every GUI application and LaunchAgent. It
lives beside the other system-level config because its target, `/var/db/com.apple.xpc.launchd/config/user.plist`, is
root-owned and written only through `launchctl config user path`, so stow cannot own it. `scripts/launchd-user-path.sh`
reads that plist with `plutil`, exits 0 when it matches, and on drift prints the exact
`sudo launchctl config user path …` command and exits 1; `--apply` runs the command, which prompts for sudo.
`scripts/stow-deploy` runs the check without `--apply` on every macOS deploy to `$HOME`, so a deploy reports drift and
never prompts. launchd reads the plist only at boot, so a change reaches GUI apps and LaunchAgents after the next
reboot. `tests/launchd-user-path.bats` stubs `uname`, `plutil`, `stat`, `sysctl`, and `sudo`, and points
`LAUNCHD_USER_PLIST` at a sandbox file.

### cswap LaunchDaemon (`config/launchd/com.user.cswap-auto.plist`)

macOS only. The cswap rotation check is a LaunchDaemon, because launchd runs a LaunchAgent only while its user is logged
in at the desktop. `sudo scripts/cswap-daemon-deploy.sh` fills in the calling account and its home, copies the plist to
`/Library/LaunchDaemons/`, and loads it. The daemon reads credentials from cswap's files, never the login keychain
(BOOTSTRAP.md § cswap auto-switching (launchd)). `tests/cswap-daemon-deploy.bats` drives the copy through
`CSWAP_DAEMON_DIR`.

### Touch ID for sudo (`config/pam.d/sudo_local`)

macOS only. `config/pam.d/sudo_local` holds one line, the one `/etc/pam.d/sudo_local.template` ships commented out:
`auth       sufficient     pam_tid.so`. It lives beside the other system-level config because its target,
`/etc/pam.d/sudo_local`, is root-owned, so stow cannot own it. macOS keeps that file across OS updates, and nothing here
reads or writes `/etc/pam.d/sudo`. `scripts/pam-sudo-local.sh` compares the repo file with the target, exits 0 when they
match, and on drift (missing or different) prints the exact `sudo /usr/bin/install -S -o … -g … -m …` command and exits
1; `--apply` runs it, which prompts for sudo. The owner, group and mode come from `stat` on the template at run time,
and `install -S` writes a temporary file and renames it, so a partial file never lands. A bad PAM line can lock sudo
out, so both modes refuse, changing nothing, unless the repo file is exactly the known-good line and its newline
(`repo-file-not-known-good`, exit 3), and both stop on drift when the template cannot be read, since then there is no
known file to install (`template-unreadable`, exit 3). The other errors are `bad-usage` (exit 2) and `apply-failed`
(exit 1, also when the target is not the known-good line after the install); an error reads `ERROR: <reason>: <message>`
and drift reads `WARNING: drift: …`. `template-unreadable` names which of three causes it is: no template, an unreadable
one, or a `stat` that returns no owner, group and mode or a mode with a group or other write bit. After `--apply`, keep
the first terminal open and test with `sudo -k; sudo true` from a second terminal before closing the first. If the test
fails, `sudo rm /etc/pam.d/sudo_local` in the first terminal undoes the install, since only that terminal still holds
the sudo credential from it; a second terminal meets the same broken PAM stack. `scripts/stow-deploy` runs the check
without `--apply` on every macOS deploy to `$HOME`, so a deploy reports drift and never prompts.
`tests/pam-sudo-local.bats` stubs `uname`, `stat`, and `sudo`, and points `PAM_SUDO_LOCAL` and `PAM_SUDO_LOCAL_TEMPLATE`
at sandbox files.

### Hex Transforms (`config/hex/hex.config.ts`)

macOS only. `config/hex/hex.config.ts` holds the Hex dictation app's custom transformations. Hex refuses a config whose
real path is outside `~/.config/hex` ("only files inside the config folder can be imported"), so a stow symlink never
loads. `scripts/hex-config.sh` compares it with
`~/.config/hex/hex.config.ts`, exits 0 when they match or when Hex is not installed, and on drift prints the diff and
exits 1; `--apply` copies the repo's file into place, and Hex reloads it within a second. `scripts/stow-deploy` runs the
check without `--apply` on every macOS deploy to `$HOME`, so an edit made in place is reported, never overwritten. Edit
the repo's copy, then run `--apply`. `tests/hex-config.bats` stubs `uname` and points `HEX_CONFIG_DIR` and `HEX_APP` at
sandbox paths.

### Hex Settings (`config/hex/settings.json`)

macOS only. `config/hex/settings.json` is the repo's copy of Hex's settings, git-crypt encrypted. Hex rewrites its own
file, `~/Library/Application Support/hex/settings.json`, on every setting change and when a release adds settings, so
the file is copied, not stowed: a link would send each write into this checkout. `scripts/hex-settings.sh` exits 0 when
the two match or when Hex is not installed, and 1 on drift, naming the commands that settle it either way without
printing a setting; a new Hex release alone causes drift. `--apply` copies the repo's file into place and exits 4 while
Hex is running, since Hex would overwrite the copy. `scripts/stow-deploy` runs the check without `--apply` on every
macOS deploy to `$HOME`. `tests/hex-settings.bats` stubs `uname`, `pgrep`, and `sleep` and points `HEX_SETTINGS_DIR` and
`HEX_APP` at sandbox paths.

### OpenSEO (`config/openseo/`)

The stack runs on the NAS, and its deploy script runs on the Linux server only. `config/openseo/compose.yaml` is
upstream's standalone Compose file, byte for byte; a re-vendor PR copies upstream's `deploy/standalone/compose.yaml` and
nothing else. The app image is `OS_IMAGE` in the header of `scripts/openseo-deploy.sh`: upstream's rolling `0` tag,
which moves to each 0.x release. Following it is a deliberate exception to digest pinning; RustFS and nginx stay pinned
by digest, as upstream's file has them. `scripts/openseo-deploy.sh` (libraries in `scripts/openseo/lib/`) renders
`~/.config/openseo/local.env` from 1Password and `OS_IMAGE`, always writing that image; its `up`, `down`, and
`create-admin` verbs run docker and belong to the operator, while `render`, `serve`, and `status` run no docker. The
script builds the NAS stack and applies secret changes to it; the Compose tab's Update pulls the newest 0.x release with
no script step. `svc:openseo` binds to `127.0.0.1:8946` only once OpenSEO is healthy and has an account;
`scripts/tailscale-serve-setup.sh` applies the same gate (`scripts/openseo/lib/gate.sh`) at every tailscaled start.
`tests/openseo-deploy.bats` stubs `uname`, `tailscale`, `curl`, `docker`, and the 1Password helper. Runbook:
`docs/runbooks/openseo.md`.

### agent-slot (`~/dev/agent-slot`)

agent-slot's commands, its five slot hooks, its Rex Lua, `slots.conf`, its skill, and on Linux its systemd user units
live in a repo of their own, checked out at `~/dev/agent-slot`. That checkout is the live install: its `scripts/install`
links each of them into place, and it moves only by `git -C ~/dev/agent-slot pull --ff-only`, so a change to agent-slot
itself is made in its repo, not here. This repo keeps the operator's settings, `stow/agent-slot-config` (deployed to
`~/.config/agent-slot/`), and the lines that hook agent-slot in: the slot hook entries in `settings.json` and the
`agent-slot-hook.sh` wrapper they run through, which skips them on a host without agent-slot, the two requires in
`init.lua`, `base.conf`, and `config/shell/supply-chain.sh` (README § Parallel Agents). `session-title.sh` and
`statusline.sh` load its libraries from `${AGENT_SLOT_HOME:-$HOME/dev/agent-slot}`, and their suites skip each test that
needs them where that checkout is absent, as on CI, which cannot clone the private repo.

---

## Shell Config Chain

`.profile` is symlinked to `stow/shell/dot-profile` and sets `DOTFILES_SHELL_DIR` pointing to the stow/shell directory.
Helper files are sourced directly from the repo -- no symlink needed for individual shell helpers:

```text
~/.profile (symlink) --> stow/shell/dot-profile
  sources: config/shell/*.sh (telemetry, models, caches, python, paths, etc.)
  sources: ~/.secrets (git-crypt encrypted, tokens + API keys)
  sets up: Homebrew, PATH, Cargo, GPG_TTY

~/.zshenv (symlink) --> stow/zsh/dot-zshenv
  sources: ~/.profile (if not already loaded)
  PURPOSE: ensures non-interactive zsh (SSH commands, cron) has environment
  EXCEPT: a command string opening with ': ssh-match-exec; ' returns before
  .profile. ssh runs every ~/.ssh/config Match exec test through $SHELL on
  every connection, and those tests need nothing the profile sets.

~/.zprofile (symlink) --> stow/zsh/dot-zprofile
  fires AFTER /etc/zprofile in zsh login shells
  PURPOSE: macOS-only — repairs PATH after Apple's /etc/zprofile runs
  /usr/libexec/path_helper -s, which pushes /opt/homebrew/bin behind
  /usr/bin. Re-prepends $HOMEBREW_PREFIX/{bin,sbin}. POSIX-safe,
  idempotent, Darwin-gated (returns 0 on Linux).

~/.bashrc (symlink) --> stow/bash/dot-bashrc
  sources: ~/.profile (if not already loaded)
  INTERACTIVE GUARD: case $- in *i*) ;; *) return;; esac
  sources: $DOTFILES_SHELL_DIR/shell-functions (interactive only)
  sets up: history, completion, prompt, aliases, OSC 7

~/.zshrc (symlink) --> stow/zsh/dot-zshrc
  sources: ~/.profile (redundant with .zshenv, sentinel guard skips)
  INTERACTIVE GUARD: [[ $- == *i* ]] || return
  sources: $DOTFILES_SHELL_DIR/shell-functions (interactive only)
  sets up: oh-my-zsh, history, modules, completions, p10k
```

**Critical:** `.zshenv` is the ONLY file zsh sources for non-interactive invocations. Without it, `ssh host 'command'`
with zsh as default shell gets zero environment. See
`docs/solutions/deployment-issues/post-deployment-shell-config-fixes.md` for the full zsh vs bash startup file
reference.

### Supported invocation shapes

The supported set is `{zsh, bash}` x `{login, non-login}` x `{interactive, non-interactive}`, plus the `dash` login
shape that remote tooling reaches. All but one read at least one startup file and must end with a fully assembled
`PATH`; the exception reads nothing by design.

| Shell  | Login | Interactive | Reads                                    | Reached by                                           |
| ------ | ----- | ----------- | ---------------------------------------- | ---------------------------------------------------- |
| `zsh`  | yes   | yes         | `.zshenv .zprofile .zshrc`               | terminal window, tmux pane, `ssh host`               |
| `zsh`  | yes   | no          | `.zshenv .zprofile`                      | `zsh -lc`                                            |
| `zsh`  | no    | yes         | `.zshenv .zshrc`                         | `zsh -i`, editor subshells                           |
| `zsh`  | no    | no          | `.zshenv`                                | `ssh host cmd`, cron with `SHELL=zsh`                |
| `bash` | yes   | yes         | `.bash_profile` → `.profile` → `.bashrc` | login console, `bash -l`                             |
| `bash` | yes   | no          | `.bash_profile` → `.profile`             | `bash -lc`                                           |
| `bash` | no    | yes         | `.bashrc` → `.profile`                   | `bash -i`                                            |
| `bash` | no    | no          | nothing, or `$BASH_ENV`                  | `bash script.sh`, git hooks, CI, the agent Bash tool |
| `dash` | yes   | no          | `.profile`                               | `sh -lc` from remote tooling                         |

The `bash` non-login non-interactive row is the *bare launcher* case (see [CONCEPTS.md](CONCEPTS.md)): bash has no
all-invocations file, so the shape inherits whatever its launcher handed it. Scripts in that position source the helper
they need explicitly, per the section below. A `bash -c` that counts itself as top-level, as every bash started from
`env -i` does, is the exception: it reads `.bashrc` when its stdin is a socket, or on Debian and Ubuntu when
`SSH_CLIENT` or `SSH2_CLIENT` is set, taking itself for an sshd session (see
[Invocation shape](CONCEPTS.md#invocation-shape)). A heredoc command in the agent Bash tool has a socket on stdin, so an
`env -i ... bash -c` it starts reads `.bashrc`. Claude Code's Bash tool is wired through `CLAUDE_ENV_FILE` by
`stow/claude/dot-claude/bash-env-path.sh`, which sources `config/shell/local-paths.sh` before each command to repair the
order of keg-only Ruby, `~/.npm-global/bin`, and `~/.local/bin`; it assumes an inherited `PATH` rather than assembling
one.

Every directory whose binaries must shadow a same-named Homebrew or system binary is moved to the front of `PATH`, never
added only when absent. A shell started under tmux or agent-slot inherits these directories, and `.profile`'s Homebrew
block prepends itself ahead of the whole inherited `PATH`, so a directory skipped because it was present would stay
behind Homebrew. `~/.local/bin`, whose `gh` wrapper carries the merge guard, ends up ahead of Homebrew in every shape
above, including after macOS `path_helper` in a login zsh.

On macOS, launchd is the launcher for every GUI application and LaunchAgent, and what it hands them is its user PATH,
declared in `config/launchd/user-path` with Homebrew first (see
[launchd User PATH](#launchd-user-path-configlaunchduser-path)). Left unset, it is `/usr/bin:/bin:/usr/sbin:/sbin`, and
`#!/usr/bin/env bash` there runs the system bash 3.2. Each LaunchAgent in `stow/launchagent/` also runs through
`/bin/sh -c` and sets `PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin"` before it `exec`s, so an agent does not
depend on that setting; `tests/launchagents.bats` holds every agent to that shape.

The `dash` row is its opposite and the one easiest to forget. `/bin/sh` is dash on Debian and Ubuntu, and `-l` makes it
a login shell, so a tool that reaches a host with `sh -lc '<cmd>'` reads `.profile` regardless of the account's default
shell. That shape constrains the entry file's syntax, not just its ordering: everything outside a region guarded on
`BASH_VERSION` has to stay POSIX, because a construct dash rejects ends the file where it stands and costs every export
below it.

`tests/shell-path-matrix.bats` exercises every row from an `env -i` launchd-style environment, so a pass means the shape
assembles `PATH` itself rather than inheriting it from a working parent shell.

**Environment variables needed by all contexts** (Claude Code, SSH commands, cron, interactive shells) belong in
`.profile` or `config/shell/*.sh` — never in `.zshrc`/`.bashrc`. Consult the startup file matrix in
`docs/solutions/deployment-issues/post-deployment-shell-config-fixes.md` before choosing a location.

**`config/shell/*.sh` must use functions, not aliases.** `.profile` sources these files in non-interactive shells, where
whether an alias resolves depends on how the shell was invoked rather than on which shell it is. Bash leaves
`expand_aliases` off, so a `bash -lc` caller never sees one; POSIX mode turns it on, so a `sh -lc` caller on macOS —
where `/bin/sh` is bash — does see it; and on Linux `/bin/sh` is dash, which never reaches these files at all because
the sourcing loop is gated on `BASH_VERSION`/`ZSH_VERSION`. One alias therefore resolves, errors, or is never defined
depending on the host and the invocation. A function behaves the same in every shape that sources these files. Aliases
belong in `.zshrc`/`.bashrc` (after the interactive guard) only.

**External scripts that need a helper must source it explicitly.** `.profile`'s auto-source loop in
`stow/shell/dot-profile` runs only for shells that read `.profile` (interactive zsh/bash; non-interactive zsh via the
`.zshenv` → `.profile` chain). A script invoked as `bash scripts/foo.sh` (e.g. from a git pre-push hook, CI runner, or
`gh` action) is **non-login bash** and reads no startup files at all — `DOTFILES_SHELL_DIR` is unset and the helper
functions are not defined. Such scripts must source the file themselves:

```bash
LT_LIB="${DOTFILES_SHELL_DIR:-$HOME/dotfiles/config/shell}/languagetool.sh"
if [[ ! -f "$LT_LIB" ]]; then
  echo "scripts/foo: required helper $LT_LIB not found (install brettdavies/dotfiles)" >&2
  exit 2
fi
# shellcheck disable=SC1090
source "$LT_LIB"
```

The `DOTFILES_SHELL_DIR` fallback to `$HOME/dotfiles/config/shell` works when the script is invoked from any shell —
interactive (var is set by `.profile`) or non-interactive (var is unset; the literal path resolves on both Linux and
macOS since the dotfiles repo lives at `~/dotfiles` on both). See `scripts/prose-check.sh` in any agentnative-* repo for
the live pattern.

### LanguageTool server and exit 2

`config/shell/languagetool.sh` serves the prose-check stage of the agentnative-* repos. Given no `LANGUAGETOOL_URL` and
no `--lt-url`, its functions use the `languagetool` Tailscale Service under the tailnet's full MagicDNS name,
`https://languagetool.<suffix>`. The suffix comes from `tailscale status --json` when a function runs, so the public
repo never holds the tailnet's name and sourcing the file asks `tailscale` for nothing. A Service answers https on 443
only: a short name fails its TLS handshake and an `http://…:8081` URL is refused. The Tailscale CLI therefore has to be
on `PATH` or, on macOS, at the app bundle's path (`LT_TAILSCALE_APP` overrides it), or `LANGUAGETOOL_URL` has to be set.

When the server does not answer, no URL can be worked out, or a file's `/v2/check` request fails, `lt_check` exits 2 (1
when the files it did check have blocking matches) and prints a `WARNING:` notice on stderr: the cause, what did not
run, the command that diagnoses it, and how to name another server. Exit 2 stays the caller's to read: the agentnative-*
scripts continue on Vale's verdict alone, or fail under `--lt-only`. A caller that must not pass without grammar
checking treats exit 2 as a failure. `tests/languagetool.bats` stubs `tailscale` and `curl` to cover both paths.

---

## Git Authentication

All GitHub and Gist access uses SSH. The `.gitconfig` enforces this globally:

```gitconfig
[url "git@github.com:"]
    insteadOf = https://github.com/
[url "git@gist.github.com:"]
    insteadOf = https://gist.github.com/
```

This transparently rewrites HTTPS URLs to SSH at the git transport layer. No HTTPS credential helpers are needed.

**SSH key convention:** The key must be named `~/.ssh/brett_ed25519` on all machines (macOS and Linux). The SSH config
explicitly references this path with `IdentitiesOnly yes`, so no other key name will be tried.

**Ordering constraint:** After stowing the `git` package, all GitHub operations require SSH authentication. The SSH key
must be deployed and authorized on GitHub before stowing.

**Keys in 1Password:** `scripts/key-save-1p.sh` is the one place in this repo that writes to 1Password. It saves the key
on its stdin to the `secrets-dev` vault as a Secure Note, reads the stored copy back, and checks its fingerprint. The
key reaches `op` only through a pipe, never an argv, an environment variable, or a file. It runs on Linux only, because
macOS reports a pipe as mode 0660 and `ssh-keygen` refuses a key it reads that way. A key on another machine reaches it
over SSH from either end: pulled with
`ssh <host> 'sudo cat <path>' | scripts/key-save-1p.sh --role host --machine <host> --path <path>` on the Linux server,
or pushed with `sudo cat <path> | ssh <linux-server> '~/dotfiles/scripts/key-save-1p.sh …'` from the machine that holds
it. `--public` saves an `authorized_keys` line and `--gpg` an armored GPG secret-key export. A retired key is saved with
`--retired`: the title starts `RETIRED -`, the item is tagged `retired`, and its notes carry a purge-after date six
months on. The script deletes nothing; the runbook takes a key off disk only after the script prints its `saved:` line.
Errors read `ERROR: <reason>: <message>`, then `changed:` and `next:`; `--help` lists the reasons.
`tests/key-save-1p.bats` stubs `op`.

## Git Signing

All commits must be signed. The signing infrastructure is cross-platform:

- **macOS:** 1Password SSH agent via `op-ssh-sign-wrapper` → `op-ssh-sign`
- **Ubuntu (headless):** `op-ssh-sign-wrapper` falls back to `ssh-keygen -Y sign` (Linux-only guard prevents macOS
  downgrade)
- **Signing key:** `user.signingkey` in `.gitconfig` is a literal public key (works with 1Password). Headless servers
  override via `~/.config/git/local` to point to the private key file path (avoids `-U`/ssh-agent requirement).

See `docs/solutions/deployment-issues/headless-linux-git-signing-and-hook-guards.md` for the full signing architecture.

---

## Git Hooks

Git hooks live in `.githooks/` and are activated via `core.hooksPath`:

```bash
git config core.hooksPath .githooks
```

This is set during bootstrap (see README) or via `bash .githooks/setup`.

| Hook            | Purpose                                                            |
| --------------- | ------------------------------------------------------------------ |
| `pre-commit`    | Branch + signing policy, then the CI checks scoped to staged files |
| `post-checkout` | Auto-unlocks git-crypt, restows changed packages, chains Git LFS   |
| `post-merge`    | Auto-unlocks git-crypt, restows changed packages, chains Git LFS   |
| `pre-push`      | Full local CI mirror, then chains Git LFS pre-push                 |

### Restow on pull

A pull switches `~/.claude/settings.json` at once, because it is a symlink into the checkout, while a hook script added
in the same pull has no link until a restow. `post-merge` and `post-checkout` therefore run `.githooks/lib/restow.sh`,
which relinks the `claude` and `secrets` packages through `scripts/stow-deploy --headless --only` whenever a merge or a
branch checkout changed `stow/claude/` or `stow/secrets/`, before git returns. Without it, a hook that blocks on failure
blocks every Claude Code tool call on the host until someone restows.

- Only the checkout that the deploy target's links already resolve into restows a package. An agent slot or scratch
  clone runs the same hooks and never touches the live links; a package the host never deployed stays undeployed.
- A failed restow prints `WARNING: restow-failed` (or `restow-internal-error`), ends with the command to rerun, and
  never changes the git command's exit status. By hand: `cd ~/dotfiles && scripts/stow-deploy --headless --only claude`.
- `git reset`, a squash merge, and a merge that stops on conflicts run no restow.
- To review a deploy before applying it: `git fetch`, `git diff HEAD..@{u} -- stow/`, then `git merge`.

`tests/restow-on-pull.bats` drives the hooks through real pulls, checkouts, and a linked worktree against a sandbox
target.

### Local gates mirror CI

The hooks exist so a red pipeline is a surprise rather than a routine. Every check is defined once, in a script that all
three gates call:

| Check      | Definition                  | CI job                             | pre-push    | pre-commit            |
| ---------- | --------------------------- | ---------------------------------- | ----------- | --------------------- |
| ShellCheck | `scripts/lint-shell`        | `.github/workflows/shellcheck.yml` | `--all`     | staged paths          |
| actionlint | `scripts/lint-workflows`    | `.github/workflows/shellcheck.yml` | `--all`     | staged workflow files |
| Bats       | `scripts/run-tests`         | `.github/workflows/bats.yml`       | `--no-perf` | affected suites       |
| Core env   | `scripts/core-env-guard.sh` | `.github/workflows/shellcheck.yml` | sweep       | staged test files     |
| Markdown   | `scripts/lint-markdown`     | `.github/workflows/shellcheck.yml` | `--all`     | staged markdown files |

actionlint, the core-env guard, and the markdown lint share the ShellCheck job rather than getting their own. The job id
`shellcheck` is a required status check in both rulesets under `.github/rulesets/`, so a separate job would need a new
required context registered before it could block anything. It also runs after ShellCheck is on PATH deliberately:
actionlint delegates `run:` bodies to shellcheck, and without it those checks are skipped silently rather than failing.
The core-env guard fails a test that resets `HOME`, `TMPDIR`, an `XDG_*` directory, a tool home, or the whole value of
`PATH`; `scripts/core-env-allowlist.tsv` holds each exception with its reason, and a sweep fails on an entry that
matches nothing. The script is a verbatim copy of the github-repo-setup skill's `templates/core-env-guard.sh`, whose own
suite covers it. `scripts/lint-workflows` also runs `scripts/check-workflow-concurrency.sh`, a verbatim copy of the same
skill's `templates/check-workflow-concurrency.sh`, whenever a workflow is in scope. It fails a `concurrency.group` that
starts with an expression rather than a literal token naming its workflow: inside a called workflow `github.workflow` is
the caller's name, so an unprefixed group collides with the caller's own and cancels it.

The bats workflow is a matrix of shards, each running `scripts/run-tests --all --shard I/N` on its own runner, and a job
named `bats` that passes only when every shard did. One 4-vCPU runner runs the suite CPU-bound, so more runners are what
shorten it; `run-tests` decides which files each shard gets, and the `bats` job keeps the required context the rulesets
name. Locally the suite runs whole, with no `--shard`. A suite whose tests share no state, each keeping its own under
its own `BATS_TEST_TMPDIR`, declares `# run-tests: parallel` on a line of its own, and `run-tests` then runs its tests
concurrently as well, so no single long file paces a shard. Every run starts its largest files first. The shard jobs
install their tools through `.github/actions/setup-bats-suite`, and `.github/workflows/cache-seed.yml` runs that same
action on every push to `dev`: a pull request's run can restore caches saved on its base branch but not those of another
pull request, so without the seed every pull request's first run would start cold. The seed checks nothing, so it has no
`pre-push` counterpart.

The shell-startup perf suite in `tests/perf/` is the one local gate that CI does not exercise: a CI runner has no
deployed dotfiles, so each of its tests skips there. Locally it times the startup files of the checkout it runs from,
never the config installed under `$HOME`. Run it by hand from the checkout with `scripts/run-tests --perf-only`; a hand
run ignores the list below and times the checkout whatever it changed.`tests/lib/startup-home.bash` builds a HOME whose
startup files link to the checkout's and whose other entries link to the installed home, so oh-my-zsh, the plugins, and
the caches are the ones a real shell finds. It leaves out `dotfiles`, because `config/shell/gogcli.sh` runs
`stow --adopt` on `$HOME/dotfiles/stow`, and gives the HOME its own `.zsh/cache`, because oh-my-zsh rebuilds a
completion dump built for other paths. A startup file the checkout deleted is absent from that HOME, and one still
encrypted by git-crypt stays the installed copy.

A run needs a changed path on `SHELL_STARTUP_PATHS` in `.githooks/lib/push-scope.sh`, the one list of what the six timed
shells read from the checkout; when none changes, the suite neither runs nor times anything. `pre-push` judges the paths
the push delivers, renames and deletions included, and runs the suite first and alone when one is on the list or the
scope cannot be resolved. `pre-commit` runs it only when a `tests/perf/*.bats` file and a path on the list are both
staged, alone before its other gates, and prints that the timing runs at `pre-push` when only a startup file is staged,
or when a commit only deletes or moves one. Each hook prints the first path on the list that made the suite run, and a
run in which every test skipped is reported as skipped, not passed.The list also names the files the HOME links from the
checkout, so it cannot drift from what is timed; `tests/pre-push-scope.bats` starts the six shells under -x and fails
when one reads a file of the checkout that the list omits, or when the checkout holds a file the shells look for under a
package the list leaves out.

`pre-push` is the repo-wide mirror: its steps map one-to-one onto CI jobs, and passing it should mean passing the
pipeline. `pre-commit` runs the same scripts over staged paths only, so it stays fast enough for every commit while
catching the same class of failure. Its bats step runs the suites `scripts/run-tests --affected-by <staged path>...`
prints: each staged suite, and each suite whose text, or the text of a `tests/lib` helper it names, holds a staged path,
a staged helper's name, or a staged file's basename when that has a dot or a hyphen; a staged file in a tool's `lib/`
also matches the folder that holds `lib/`. A moved or deleted path counts as staged, under both names of a move. A
staged path no suite names runs no bats there, and `pre-push` still runs every suite. The two policy checks in
`pre-commit` (protected branch, signing) have no CI equivalent because they govern how a commit is made rather than what
is in it.

`scripts/lint-markdown` is the one gate that reads markdown, and the markdown hooks run only on Claude Code's file-edit
tools, so it is what checks an edit made through Bash. The repo's markdownlint config sets `fix: true`, which makes
markdownlint-cli2 rewrite every file it reads and report only what it cannot fix, so the script lints copies in a
scratch tree whose configs have `fix` turned off: it never writes the checkout, and a fixable finding still fails. It
reads the working tree, as the other gates do, since the index holds the root config as link text. The config's
`ignores` (`docs/solutions/**`, `CHANGELOG.md`) decide what is skipped, and so does the `filter=git-crypt` attribute: CI
checks out ciphertext for those files while an unlocked machine holds plaintext, so a lint of them would pass on one and
fail on the other. A push that delivers only markdown skips every other `pre-push` check and still runs it. CI installs
markdownlint-cli2 through `.github/actions/setup-markdownlint-cli2`, whose lockfile pins the release and every
dependency; bump it with the Homebrew formula.

**Adding a CI job means adding a step to `pre-push` that calls the same script.** Put the target list and per-tool flags
in the script, never in a hook or a workflow, so the three cannot drift. `tests/lint-shell.bats`,
`tests/run-tests.bats`, `tests/lint-workflows.bats`, and `tests/lint-markdown.bats` cover the dispatchers themselves.

A missing tool skips its step with an install hint instead of failing, so a machine without the full toolchain can still
commit and push; CI stays the backstop. `.githooks/lib/report.sh` holds the shared pass/skip/fail output helpers.

Every platform decision a suite makes goes through `tests/lib/platform.bash`. A suite whose code under test can run only
on Linux skips itself elsewhere, so `pre-push` on the Mac and CI on Linux each pass on what they can run: its
`setup_file` loads the helper and calls `require_linux "<why>"`, and a single test can call it to skip only itself.
`mac-open.bats` and `tailscale-serve-deploy.bats` are gated this way. No gate skips a whole suite on Linux, because CI
runs only on Linux and such a suite would never run there. Mac-side code is tested on Linux through `stub_uname <dir>`,
which writes a `uname` answering `STUB_UNAME` for `-s`, `STUB_UNAME_R` for `-r`, and `STUB_UNAME_M` for `-m`, each the
real value when unset. A test that needs the real macOS calls `require_macos "<why>"`, which skips that test alone, and
a check that needs a real Mac tool skips just that test when the tool is missing (`command -v plutil || skip`).
`tests/platform.bats` fails when any other suite writes its own `uname` stub or skips on the host's OS name inline.

A suite whose tests start background processes loads `tests/lib/processes.bash`, starts each one with `spawn`, and ends
`teardown` with `stop_spawned` and then `assert_no_leaks`. `spawn` gives the process a session of its own, so
`stop_spawned` kills everything it started, including children that a dead parent left to init. `assert_no_leaks` fails
the test when any process carrying that test's `BATS_TEST_TMPDIR` outlives teardown, names it, and kills it. It does the
same for a process outside the test's own session whose working directory is in `BATS_TEST_TMPDIR`, since a process
started from an empty environment, such as a tmux pane on a server started through `env -i`, carries no
`BATS_TEST_TMPDIR`. A leaked process keeps the working directory bats ran from, so a leak in a run inside an agent slot
holds the slot against teardown until someone kills it by hand. `spawn` works on macOS too, so a suite that runs on both
platforms uses it the same way. A process the code under test detaches is no job of the test's, so the suite records its
pid from a stub and kills it in `teardown` before the guard, as `tests/mac-open-here.bats` does for its VS Code stub.

`scripts/run-tests` covers every suite, guard or not: each bats process it starts carries a `RUN_TESTS_RUN` value of its
own, and once bats exits, any process still carrying it fails the run, named and killed after 3 s. A leak that exits
before its suite ends gets past this scan, which is what the per-test guard is for. `tests/leak-guard.bats` covers both
guards.

Every test runs under a time limit: `scripts/run-tests` hands bats `BATS_TEST_TIMEOUT`, 60 s unless the environment sets
it. A test that outlives it fails as `not ok N <name> # in <ms> ms # timeout after 60 s`: bats sends SIGTERM to it and
to every process below it, then runs its `teardown`, so both guards still stop whatever it left. A suite with a
deliberately longer test sets `BATS_TEST_TIMEOUT` at its top level. bats 1.14 leaves a failed test's watchdog running
out the limit ([bats-core/bats-core#1206](https://github.com/bats-core/bats-core/issues/1206)), which `run-tests` avoids
through `BATS_killer_pid`; a test that starts bats itself passes the same value, `BATS_WATCHDOG_JOB` from
`tests/lib/processes.bash`. bats 1.14 can also leave a passing test's watchdog running: its shell forks the `sleep` and
only then sets the trap that stops it, so a test that ends inside that window on a loaded host leaves the `sleep`
running under a new parent. Both guards kill that `sleep` without failing anything, recognised by its environment:
`sleep <limit>` with `BATS_TEST_TIMEOUT=<limit>` and the `BATS_killer_pid` job spec `run-tests` hands bats, which every
process a test starts carries as the watchdog's pid instead (`is_detached_watchdog`).

Every bats run also gets git's `gpg.ssh.program` pointed at `tests/lib/signing-guard` through `GIT_CONFIG_COUNT`, which
outranks every config file and follows any entries the caller's own `GIT_CONFIG_COUNT` already holds. A test whose
repository signs a commit or tag with an SSH key, the format the stowed gitconfig sets, fails at once with
`run-tests: a test tried to sign …`, instead of signing with the real key (through 1Password on the Mac,
`ssh-keygen -Y sign` on a server). A repository that signs with openpgp or x509 goes through `gpg.program` or
`gpg.x509.program`, which the guard leaves alone. Verifying a signature runs the same program, so the guard hands every
call but `-Y sign` to `ssh-keygen`. A test repository turns off `commit.gpgsign` and `tag.gpgsign`; a test that needs a
signature passes `-c gpg.ssh.program=<stub>`, which outranks the guard.

### Test cost

`scripts/run-tests` checks what each test costs by two rules that `scripts/test-cost-guard.sh` holds:

- Each test is timed against a budget. With `RUN_TESTS_BUDGET_MS` unset the budget is 3000 ms and report-only: a test
  over it is named and the run's exit status is unchanged. With it set, a test over it fails the run unless
  `tests/slow-tests.tsv` lists it with the reason it must take that long; 0 turns the check off. A test over the budget
  in a loaded run runs again alone once every suite has finished, and counts only when it is over the budget alone too,
  as `run-tests: over-budget: <file>: "<name>" took <ms> ms alone`. A test the rerun cannot time, because it fails or
  skips alone or its name defeats bats's `--filter`, is named with its time in the loaded run instead, and a process the
  rerun leaves running fails the run as any leak does. The perf suite is exempt. bats prints each test's time on its
  line, `ok N <name> # in <ms> ms`.
- A suite whose `setup()` runs `git clone`, `git commit`, `git push`, `fixture_repo`, or `fixture_git <dir> commit` or
  `push` fails, unless `tests/slow-tests.tsv` lists its `setup()` with the reason. The check reads `setup()` itself, not
  the helpers it calls. A full run also fails an allowlist entry that matches nothing, each named on a
  `test-cost-guard:` line.

`tests/slow-tests.tsv` holds one entry per line: the suite's file name, a tab, the test's name as bats prints it or
`setup()`, a tab, and the reason.

A suite's time is set by how many processes it starts more than by CPU: on the Mac, process launches top out at about
900 a second across the machine. Write a suite so that each test pays only for what differs between tests:

- Build what every test needs alike once, in `setup_file` under `BATS_FILE_TMPDIR`. Tests that only read it share it;
  tests that write to it each get a `cp -R` copy. A copy keeps every absolute path its template recorded, such as a
  clone's origin URL, a linked worktree's two `gitdir` links, or links into a deployed tree, so rewrite each one after
  the copy and check once that the copy holds no path of the template.
- Write stubs that are the same for every test once in `setup_file` and `chmod 555` them, with a per-test stubs
  directory ahead of them on `PATH` for a test that overrides one. A stub that needs the test's directory reads it from
  an exported variable instead of having it written in.
- Stub an external tool or a network call unless the test is about that tool, and drop a test that repeats a check a
  gate already runs.
- In the code under test as in the suite, use a builtin where one does the job: `read` over `$(cat file)`, `printf -v`
  over `$(printf …)`, parameter expansion over `cut`, `sed`, or `basename`, and one `uname -s` per run rather than one
  per loop pass.

---

## Branch Workflow

- **`main`** -- stable release branch, deployed to all machines. Protected by GitHub ruleset: requires PR to merge,
  squash-only, signed commits.
- **`dev`** -- integration branch. Protected by GitHub ruleset: signed commits required. Never deleted.
- **Feature branches** -- created from `dev` (e.g., `feat/user-auth`, `fix/shell-startup`). Merged to `dev` via PR.
- **`release/YYYY.MM.DD`** -- cut from `main`, carries `dev`'s tree as a forward diff, and is the only permitted head of
  a PR to `main` (`guard-release-branch.yml` enforces the pattern).

`dev` is never merged into `main` and `main` is never merged into `dev`. The two branches share no common ancestor, so
either merge produces conflicts on every file both sides touched. Releases go through the overlay recipe in
[RELEASES.md](RELEASES.md#releasing-dev-to-main), and the released `CHANGELOG.md`, with any other path the release
changed, returns to `dev` by PR through `scripts/sync-dev-after-release.sh`.

Never commit directly to `main`. All work goes through feature branches and PRs.

### Enforcement

- **Remote (GitHub):** Rulesets exported to `.github/rulesets/`. Main requires PR + squash merge + signed commits.
  Development requires signed commits.
- **Local (git hooks):** `.githooks/pre-commit` blocks commits on `main` and verifies `commit.gpgsign = true`, then runs
  the CI checks over staged paths; `.githooks/pre-push` runs the full CI mirror. Activated via `core.hooksPath`. See
  [Local gates mirror CI](#local-gates-mirror-ci).

---

## Cross-Platform Considerations

When adding or modifying configuration:

- Use `$HOME`, never hardcoded user-home paths like `/Users/<you>/` or `/home/<you>/`
- Gate macOS-only features behind `[[ "$OSTYPE" == darwin* ]]` or `uname -s` checks
- Gate Homebrew paths: check both `/opt/homebrew` (macOS) and `/home/linuxbrew/.linuxbrew` (Linux)
- SSH config uses `Match exec` for platform-conditional 1Password agent paths
- All GitHub/Gist URLs are forced through SSH via `url.insteadOf` in `.gitconfig`
- SSH key must be `~/.ssh/brett_ed25519` on all machines (standardized name)
- Assume no GUI, no desktop app, no interactive prompts on Ubuntu servers
- Default shell is zsh everywhere -- `.zshenv` is the non-interactive entry point

---

## Shell Script Conventions

All shell scripts and hooks in this repo follow these conventions:

- **Error prefixes:** Use UPPERCASE severity — `ERROR:`, `WARNING:`, `NOTE:`, `FATAL:` — followed by a space and the
  message. Always output to stderr via `>&2`.
- **Binary wrappers** (e.g., `op-ssh-sign-wrapper`) use `programname: message` format instead, which is the standard
  Unix convention for utilities identifying themselves.
- **Shebang:** `#!/usr/bin/env bash`, never `#!/bin/bash`, which pins macOS to its system bash 3.2.
- **bash >= 4.4 guard:** a script under `.githooks/`, `scripts/` or `stow/` that uses a bash 4 construct
  (`declare -A`/`local -A`, `mapfile`/`readarray`, `${x,,}`, `&>>`, `|&`, `wait -n`, and the rest listed in
  `tests/bash-version-guard.bats`) opens with the guard block from that suite as its first command, before `set`.
  Started by a bash older than 4.4, it re-execs the script under `/opt/homebrew/bin/bash` or `/usr/local/bin/bash` with
  the same arguments, or exits 1 with `brew install bash` when neither exists. The floor is 4.4 because below it an
  empty array expanded under `set -u` is an unbound-variable error. The block is inline rather than sourced, because
  stowed scripts run through symlinks outside the repo where a repo-relative source cannot reach;
  `tests/bash-version-guard.bats` holds every copy identical to its `GUARD`, fails a bash 4 script that lacks it, and on
  macOS runs it under `/bin/bash`.

---

## GitHub Actions

All workflows live in `.github/workflows/`. When adding or modifying actions:

- **Node.js 24:** GitHub runs JavaScript actions on Node.js 24, so workflows do not set
  `FORCE_JAVASCRIPT_ACTIONS_TO_NODE24`; remove it where one still does.
- **Commit signing:** The release bot (`github-actions[bot]`) creates unsigned commits, and the `dev` ruleset requires
  signed commits, so nothing from `main` can be merged into `dev`. This is one of the reasons the post-release backport
  is a surgical copy of the released files on a fresh branch (`scripts/sync-dev-after-release.sh`) rather than a branch
  merge.
- **Guard workflows:** `guard-main-docs.yml`, `guard-main-provenance.yml`, and `guard-release-branch.yml` run only on
  PRs to `main` and are required checks there. They call first-party reusables in `brettdavies/.github`, which are
  pinned to `@main` deliberately; third-party actions still require commit SHAs.

---

## Reference

- `CONCEPTS.md` — shared domain vocabulary (entities, named processes, status concepts) with project-specific meaning.
  Relevant when orienting to the codebase or discussing domain concepts.
- `docs/solutions/` (symlink to `~/dev/solutions-docs`) — documented solutions organized by category
  (`deployment-issues/`, `integration-issues/`, `configuration-fixes/`, etc.) with YAML frontmatter (`module`, `tags`,
  `problem_type`, `applies_when`). Relevant when debugging or implementing in documented areas; search with
  the qmd MCP server's `query` tool with `collections: ["solutions"]`.
- Signing architecture: `docs/solutions/deployment-issues/headless-linux-git-signing-and-hook-guards.md`
- Shell config fixes: `docs/solutions/deployment-issues/post-deployment-shell-config-fixes.md`
- Cross-platform deployment: `docs/solutions/deployment-issues/cross-platform-stow-dotfiles-deployment.md`
- Cross-platform stow package gating (file-level `--ignore` for scattered OS-specific content):
  `docs/solutions/architecture-patterns/cross-platform-stow-package-gating-2026-05-17.md`
- Headless Cloudflare wrangler + scoped API token in 1P:
  `docs/solutions/developer-experience/cloudflare-api-token-headless-wrangler-1password-2026-04-13.md`
