---
title: Ubuntu 26.04 Upgrade of the Linux Server - Plan
type: feat
date: 2026-12-06
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Ubuntu 26.04 Upgrade of the Linux Server - Plan

## Goal Capsule

- **Objective:** SSH to and from the Linux server, GitHub included, negotiates the ML-KEM hybrid key exchange
  (`mlkem768x25519-sha256`) through the system OpenSSH, and every service and check the server ran on Ubuntu 24.04 works
  again on 26.04, while the 24.04 hosts that run the same dotfiles see no change.
- **Means:** an in-place `do-release-upgrade` to 26.04.1 LTS (KTD1), preceded by one version-neutral dotfiles PR (U1,
  U2) and a two-level backup to the NAS (KTD5), run by Brett from the [Runbook](#runbook).
- **Authority:** Brett runs every `sudo` step, picks the window, and answers the [Open Questions](#open-questions). The
  slot's brief sets scope and limits; this plan decides mechanism within them. Evidence measured on the server on
  2026-12-06 is marked as such.
- **Execution profile:** three parts.
  - PR 1 to `dev` (U1, U2): repository changes, no root, merged and pulled into `~/dotfiles` before the window.
  - The runbook (U3 to U6): Brett at a terminal on the server; nothing in it runs unattended.
  - PR 2 to `dev` (U7): docs brought to present truth, opened only after the upgrade, because only then are its facts
    true.
- **Stop conditions:**
  - Any pre-flight gate in [Phase 1](#phase-1-the-day-before) fails, or the level-0 backup does not verify: do not start
    the window.
  - The upgrader's removal list names a package from the keep list in KTD9: answer `N` and stop.
  - After the upgrade and before the reboot, `dpkg --audit` reports anything or DKMS has not built the nvidia module for
    the new kernel: do not reboot; go to [Rollback and recovery](#rollback-and-recovery).

---

## Product Contract

### Summary

Upgrade the Linux server in place from Ubuntu 24.04.5 to 26.04.1 LTS so its system OpenSSH becomes 10.2p1, which
negotiates `mlkem768x25519-sha256` by default. Before the window, one dotfiles PR makes two host behaviours
version-neutral: Playwright's WebKit archive follows the Ubuntu release, and `/tmp` stays on disk. The window itself is
a runbook Brett runs: quiesce, incremental backup, upgrade, gated reboot, verification. The NVIDIA `-server` 580 branch
carries through unchanged, since 26.04 ships the same driver version.

### Problem Frame

The server's OpenSSH is `1:9.6p1-3ubuntu13.20`, and apt has no newer candidate on 24.04. Brett wants the ML-KEM hybrid
key exchange that GitHub offers first, from the system OpenSSH rather than Homebrew's, after this week's advisories
about 256-bit elliptic curves
([how to find and upgrade 256-bit curve keys](https://sethmlarson.dev/how-to-find-and-upgrade-256-bit-curve-keys)).
Ubuntu 26.04 ships OpenSSH 10.2p1, which offers `mlkem768x25519-sha256` by default. Today the server's session with
GitHub negotiates `sntrup761x25519-sha512@openssh.com` (measured 2026-12-06), a hybrid of its own, but not the ML-KEM
one.

A release upgrade touches everything this host runs: a DKMS-built NVIDIA driver, system units and config deployed from
this repo, an always-on Rex server hosting the agent slots, GPU services (qmd, ollama), and sync timers. The server is
reached only over WiFi, has no LVM space for a snapshot, and boots with a hidden GRUB menu, so a failed boot needs
someone at its console. The same dotfiles run on every host, and the fleet stays on 24.04, so no repository change may
assume one release.

### Requirements

**Access and cryptography**

- R1. After the upgrade, the server's session with GitHub negotiates `mlkem768x25519-sha256` through `/usr/bin/ssh` from
  Ubuntu's `openssh-client`.
- R2. SSH logins to the server keep working through the upgrade and after it, and a new session takes `LANG` from the
  server, as `scripts/sshd-locale-deploy.sh` arranges today.

**GPU**

- R3. The NVIDIA `-server` driver loads on the 26.04 kernel from a DKMS build, and `nvidia-gpu-verify` passes every
  check, the apt guard included.
- R4. The `nvidia-gpu-verify` and `nvidia-lts-watch` user timers run daily on the server after the upgrade.

**System configuration**

- R5. The Playwright AppArmor profile, the sysctl drop-in, the NAS mount, `tailscale-serve-setup.service`, and the
  `rex-login-server` drop-in are each in effect after the reboot.
- R6. `/tmp` stays on the root file system, as on 24.04 (KTD6).

**Services and tools**

- R7. Agent slots, the Rex server and its restored tabs, `qmd-serve` on the GPU, ollama behind its Caddy proxy, the
  rclone timer, and every other enabled user unit come back after the reboot.
- R8. Linuxbrew formulas, and the Playwright browsers (Chromium with its sandbox, WebKit), run on 26.04.

**The fleet**

- R9. Every repository change is version-neutral: a 24.04 host behaves as before, and CI and the `pre-push` gate stay
  green.

**Safety and procedure**

- R10. A verified backup of the server is on the NAS before the upgrade starts, and each failure class has a documented
  way back.
- R11. Every `sudo` step is Brett's and appears in the runbook, which states the order of steps and the downtime.

### Scope Boundaries

- SSH keys stay as they are; another slot plans their move to RSA-4096.
- No driver branch change in the window. Procedure E of `docs/runbooks/headless-gpu-server-nvidia-driver.md` (the 620
  move) stays a separate decision.
- No other host is upgraded. The fleet's 24.04 hosts upgrade later under their own plan.
- No Homebrew `openssh`.

#### Deferred to Follow-Up Work

- Remove the obsolete 24.04 packages the upgrader leaves (KTD8), once the server has run a week on 26.04: the 6.8
  fallback kernel, `libicu74`, `python3.12`, and the rest `apt autoremove` lists.
- Recreate the one virtualenv built on the system Python 3.12 (`~/dev/personaplex/venv`) on a uv-managed interpreter;
  every uv tool already runs on uv-managed or Homebrew Python (measured 2026-12-06).
- Decide whether CUDA comes from Ubuntu's archive, which carries the toolkit from 26.04 on, or from NVIDIA's repository;
  the 12.8 toolkit from NVIDIA's `ubuntu2404` repository stays installed through the upgrade (KTD9).
- Move time sync to chrony, which 26.04 installs on new systems only and leaves to the operator on an upgrade.
- The 620 driver move (Procedure E of the GPU runbook). `nvidia-lts-watch` already exits 1 on 24.04, naming
  `620.70.06-0ubuntu0.24.04.1` in `noble-updates`, and `resolute-updates` carries `620.70.06-0ubuntu0.26.04.1` (measured
  2026-12-06). It is a branch change, so it runs on its own after the server has settled on 26.04 (Q4).
- Write a reusable fleet runbook from this one once the server has run on 26.04.

#### Considered and not built

- **An LVM snapshot as the rollback point.** The root LV fills the whole volume group (1997117849600 of 1997122043904
  bytes), so there is nothing to snapshot into without shrinking ext4 offline.
- **A remote GRUB fallback** (`GRUB_DEFAULT=saved` with `grub-reboot`). It would let a failed first boot fall back
  without a console, but it changes the host's GRUB config for one boot, and the console is within reach (Open Question
  Q1). It becomes worth building if the window has to run without anyone at the server.
- **A full rehearsal in a VM or container.** The rootless resolution rehearsal (KTD3) covers what a container could show
  about packages, and no container reproduces DKMS, the GPU, or WiFi.
- **Switching to dracut or to the amd64v3 variants.** The upgrade keeps `initramfs-tools` (rehearsal), and neither
  change serves the objective.
- **Switching `sudo` back to `sudo.ws` or coreutils back to GNU.** Nothing here needs it (KTD11).

### Sources

- Brief: the slot's `.git/agent-slot-prompt.md`; the coordinating session's notes from the
  [26.04 summary for LTS users](https://documentation.ubuntu.com/release-notes/26.04/summary-for-lts-users/).
- Measured on the server, 2026-12-06: package state (`dpkg-query`), `do-release-upgrade -c`, a rootless
  `apt-get -s dist-upgrade` against `resolute` (KTD3), the resolute `.deb` contents of `apparmor`, `openssh-server`,
  `sudo-rs`, and `sudo`, `nvidia-gpu-verify`, NAS read throughput, and `/tmp` and disk usage.
- External, read 2026-12-06: the 26.04 upgrader's source (`git.launchpad.net/ubuntu/+source/ubuntu-release-upgrader`,
  `DistUpgradeController.py`) for the source rewriting and the obsolete-package rule; the resolute `Packages` indexes
  for the NVIDIA branches and the prebuilt `linux-modules-nvidia-580-server-open-7.0.0-48-generic`;
  `developer.download.nvidia.com/compute/cuda/repos/ubuntu2604/`; the `dists/resolute` trees of `download.docker.com`
  and `pkgs.tailscale.com`; the [Docker 29 release notes](https://docs.docker.com/engine/release-notes/29/) (29.10.1);
  Playwright's `packages/utils/hostPlatform.ts` at `v1.61.0`.
- Repo: `docs/runbooks/headless-gpu-server-nvidia-driver.md`, `docs/runbooks/playwright-browser-launch.md`,
  `scripts/sshd-locale-deploy.sh`, `scripts/sysctl-deploy.sh`, `scripts/host-jobs-enable.sh`,
  `scripts/playwright-browsers/lib/plan.sh`, `config/playwright/browsers.pin`,
  `config/apt/preferences.d/00-nvidia-server-branch.pref`, README § Parallel Agents.
- Solutions: `docs/solutions/test-failures/ubuntu-26-04-runner-breaks-signal-trap-and-symlink-tests.md` (the suite
  already passes on `ubuntu-26.04` runner images);
  `docs/solutions/configuration-fixes/nvidia-driver-dkms-headless-gpu-server-2026-05-18.md`;
  `docs/solutions/configuration-fixes/nvidia-addon-userspace-packages-match-driver-branch-and-version.md`;
  `docs/solutions/runtime-errors/playwright-chromium-sandbox-ubuntu-2404-2026-04-17.md`;
  `docs/solutions/configuration-fixes/ssh-forwarded-locale-missing-on-minimal-server-drops-glibc-to-c.md`.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Upgrade in place with `do-release-upgrade`, without `-d`.** `do-release-upgrade -c` on the server prints "New
  release '26.04.1 LTS' available", and `meta-release-lts` lists `resolute` as supported (both 2026-12-06), so the
  LTS-to-LTS path is open now. A fresh install would mean re-provisioning slots, keys, services, and caches over days;
  the in-place path keeps them.
- KTD2. **Keep the 580 `-server` branch.** `resolute-updates` and `resolute-security` carry
  `580.196.07-0ubuntu0.26.04.1` for every package `nvidia-gpu-verify` checks: the headless metapackage,
  `nvidia-dkms-580-server-open`, `nvidia-utils`, `libnvidia-compute`, `-gl`, `-encode`, `-decode`, the firmware, and the
  common packages (rehearsal). The upstream version matches the loaded module, so the upgrade rebuilds the same driver
  for kernel `7.0.0-48-generic` and nothing else about the GPU changes. The apt guard's `src:` pattern names no release
  and stays as it is. The release notes' `ubuntu-drivers install nvidia:595` path is the non-server family the guard
  refuses, and is not taken.
- KTD3. **Rehearse the package resolution without root.** `apt-get -s dist-upgrade` against `resolute` indexes kept in a
  scratch directory (`Dir::State::Lists`, `Dir::Cache`, `Debug::NoLocking`) reads the real dpkg status, the apt
  preferences, and the guard, and changes nothing. On 2026-12-06 it showed 969 upgrades, 183 new packages, about 2067 MB
  to download, and five removals: `keyboxd`, `libgstreamer-plugins-good1.0-0`, `libgusb2`, `libimobiledevice6`,
  `packagekit-tools`. It ends `Conf Broken` on `coreutils-from-uutils` and `sudo-common`, the essential-package swaps
  that a plain apt simulation cannot resolve and the release upgrader handles itself. `resolute-updates` moves, so Phase
  1 runs it again the day before.
- KTD4. **At the `sshd_config` prompt, take 26.04's file, then rerun `scripts/sshd-locale-deploy.sh`.** The only
  difference between the server's `/etc/ssh/sshd_config` and its packaged stock copy is the commented
  `AcceptEnv LANG LC_*`. The file is ucf-managed, not a dpkg conffile, and ucf's three-way merge meets a conflict on
  exactly that line, so it asks. 26.04's stock file carries `AcceptEnv LANG LC_* COLORTERM NO_COLOR`, and the script,
  run with `--config` on a copy of it, leaves `AcceptEnv COLORTERM NO_COLOR` and exits 0. So the server ends on 26.04's
  stock config plus the one known edit. The script reloads `ssh`, which 26.04 still names (`sshd.service` becomes an
  alias of it).
- KTD5. **Back up with GNU tar in two levels to the NAS.** Level 0 runs online the day before; level 1, after quiescing,
  holds only what changed since. Both are `zstd` streams written through `/mnt/nas`, and a restore extracts level 0 then
  level 1 with `--listed-incremental=/dev/null`, which also replays deletions (checked on a scratch tree, 2026-12-06).
  The archive keeps ownership, ACLs, and xattrs whatever the CIFS mount does. Level 0 holds about 430 GB: the root file
  system's 583 GB less `/tmp`, `~/.cache`, and `/swap.img`. At the 43.8 MB/s measured reading the NAS over WiFi, that is
  about three hours, so it runs the evening before. The NAS share has 14 TB free.
- KTD6. **Keep `/tmp` on disk by masking `tmp.mount`.** 26.04 mounts a tmpfs on `/tmp` by default: on 24.04 the unit
  sits inactive in `/usr/share/systemd/`, and `/etc/fstab` has no `/tmp` line. The server's `/tmp` holds 110 GB, 81 GB
  of it agent scratch under `/tmp/claude-1000`, while a default tmpfs is half of 93 GB of RAM, with 8 GB of swap behind
  it. A tmpfs would turn that working set into memory pressure on a host whose GPU services already hold RAM, and writes
  past the cap into `ENOSPC`. The mask keeps the 24.04 behaviour, including the existing boot-time and 30-day cleanup
  (`D /tmp 1777 root root 30d`). It is deployed from the repo (U2), since the repo owns machine-level config.
- KTD7. **Run the upgrade from a Linuxbrew `tmux` session in a direct SSH login, never from a Rex tab or a slot.** Rex
  and the slots stop during the window; `tmux` comes from Linuxbrew, which apt does not touch, so the session survives
  every package change. Two other ways in stay open: Tailscale SSH, which is on (`RunSSH` true, measured 2026-12-06) and
  does not use `sshd`, and the Rex login server's tailnet listener. The upgrader's own extra `sshd` on port 1022 is
  accepted when it offers one.
- KTD8. **Answer `N` to "Remove obsolete packages?"**, and remove them in a follow-up once the server is stable. Keeping
  them keeps the 24.04 fallback kernel bootable from GRUB, `libicu74` for the 24.04 WebKit build until U1 replaces it,
  and `python3.12` for the one virtualenv built on it.
- KTD9. **Leave third-party sources disabled through the upgrade and re-enable them after the reboot, one at a time,
  from a copy taken in Phase 1.** Their packages stay installed: the rehearsal removes none of `docker-ce`,
  `containerd.io`, `tailscale`, `rex`, `cursor`, `obsidian`, `nodejs`, `nvidia-container-toolkit`, or the CUDA 12.8
  toolkit, and the upgrader's obsolete-package step skips every package that came from a source enabled before the
  upgrade (its `isRemoveCandidate`). That list is also the keep list for the upgrader's removal prompt (stop condition).
  The upgrader treats the two file formats differently (`DistUpgradeController.py`, `migrateToDeb822Sources` and
  `rewriteDeb822Sources`):
  - A deb822 `.sources` file gets `Enabled: no` and keeps its old suite: `docker.sources`, `cursor.sources`,
    `rex.sources`.
  - A legacy `.list` entry with a `signed-by` option does not parse as valid, so the upgrader deletes the file and
    leaves `<name>.list.disabled` with the entries commented out. All four `.list` files here have one:
    `tailscale.list`, `nodesource.list`, `nvidia-container-toolkit.list`, `cuda-ubuntu2404-x86_64.list`.

  Each comes back with the suite its vendor publishes for `resolute` (Docker and Tailscale both publish one, probed
  2026-12-06), or unchanged when its suite names no release (NodeSource `nodistro`, the NVIDIA container toolkit's flat
  repository, Cursor `stable`, Rex `preview`). NVIDIA's CUDA repository stays disabled: its `ubuntu2604` tree carries
  only CUDA 13.3 to 13.5, so 12.8 stays as installed until the CUDA follow-up. `--allow-third-party` would rewrite
  Docker and Tailscale to `resolute` during the upgrade itself; it is not used, so Tailscale, the second way in (KTD7),
  stays on its running build until the server is verified.
- KTD10. **Pick Playwright's WebKit archive by Ubuntu release (U1).** Playwright 1.61.1, the pin's `library-version`,
  maps an Ubuntu 26.x host to `ubuntu26.04-x64` and downloads `webkit-ubuntu-26.04.zip`, but the browser set hard-codes
  `webkit-ubuntu-24.04.zip`. That build's MiniBrowser links `libicu74`, which `resolute` replaces with `libicu78`.
  Chromium and ffmpeg come from distribution-neutral archives and are unaffected. The set reads `/etc/os-release` the
  way Playwright does and the pin hashes both archives, so a 24.04 host keeps its archive (R9). Playwright knows 26.04
  only from 1.61.0 on; every repo on the server pins 1.61.1 or later (measured 2026-12-06), so none needs a bump.
- KTD11. **Keep 26.04's defaults for `sudo` (sudo-rs) and coreutils (uutils).** After the upgrade `/usr/bin/sudo` is
  sudo-rs, and the original is `sudo.ws` (from the `.deb` contents). The runbooks' `sudo NEEDRESTART_MODE=l apt-get …`
  lines keep working, because sudo-rs lets a user whose rule matches `ALL` set variables on the command line (its man
  page). The repo's suite already runs green on `ubuntu-26.04` runner images under uutils, after the fixes recorded in
  the 26.04 runner solution.
- KTD12. **Take each dpkg conffile prompt by evidence.** Three dpkg conffiles readable without root differ from their
  packaged copies (2026-12-06). `/etc/apparmor.d/obsidian` differs from 26.04's only in quoting, a trailing newline, and
  `abi <abi/5.0>`, so take the maintainer's version. `/etc/rex/accounts.jsonc` and `/etc/ld.so.conf.d/gds-12-8.conf`
  belong to packages whose sources are disabled, so they raise no prompt. Any other prompt: keep the local version and
  note it for U6.

### High-Level Technical Design

```mermaid
flowchart TD
  P0[Phase 0: PR 1 merged, ~/dotfiles pulled, console and live USB at hand] --> P1
  P1[Phase 1, day before: baseline, reboot rehearsal onto 6.8.0-151, kernel cleanup, resolution rehearsal, level-0 backup] --> G1{level 0 verified and every gate green?}
  G1 -- no --> STOP[stop: fix or reschedule]
  G1 -- yes --> W1[Phase 2: quiesce, level-1 backup]
  W1 --> W2[sudo do-release-upgrade in tmux]
  W2 --> G2{removal list free of the keep list?}
  G2 -- no --> STOP
  G2 -- yes --> W3[upgrade runs; sshd_config: maintainer's; obsolete removal: N; restart: N]
  W3 --> G3{dpkg --audit empty, DKMS built for 7.0, netplan generates?}
  G3 -- no --> RC[Rollback and recovery, before any reboot]
  G3 -- yes --> W4[sshd-locale-deploy, tmp-on-disk-deploy, reboot]
  W4 --> V[Phase 3: verification list]
  V --> G4{every check passes or matches the baseline?}
  G4 -- no --> RC
  G4 -- yes --> A[Phase 4: re-enable third-party sources, resume slots, PR 2]
```

### Assumptions

- Brett can reach the server's console, a keyboard and monitor, during the window and the reboot rehearsal (Q1).
- An Ubuntu 24.04 desktop live USB exists before the window, for a full restore (Q2).
- The window is about three hours on one day, with the level-0 backup the evening before (Q3).
- Agent slots are finished, released, or acceptable to interrupt when the window starts; each slot's clone and
  conversation persist on disk, and `agent-slot resume` brings it back.

### Risks

| Risk                                                                              | Signal                                                                                                    | Response                                                                                                                                                                                                                          |
| --------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| DKMS cannot build 580 for kernel 7.0                                              | the `nvidia-dkms-580-server-open` postinst fails; `/usr/sbin/dkms status nvidia` lacks `7.0.0-48-generic` | Stop condition: no reboot. Procedure C of the GPU runbook; if unresolved, reboot and run the GPU services on CPU, or boot 6.8.0-151 at the console.                                                                               |
| WiFi does not come up on 26.04                                                    | no ping after the reboot                                                                                  | Console: `networkctl`, `journalctl -u netplan-wpa-wlp8s0`; boot 6.8.0-151 if the kernel is at fault. Gate G3 runs `netplan generate` first.                                                                                       |
| `sshd` refuses the merged config                                                  | `sudo sshd -t` fails                                                                                      | Tailscale SSH, then restore the file from the upgrader's `.ucf-old` copy and rerun the script.                                                                                                                                    |
| A third-party package breaks on 26.04 libraries                                   | its service fails in Phase 3                                                                              | Re-enable its source with the `resolute` suite and upgrade it; otherwise it waits. None is on the critical path for SSH or the GPU.                                                                                               |
| 26.04's new `kernel.apparmor_restrict_unprivileged_unconfined=1` breaks a sandbox | Chromium's sandbox, Obsidian, or a container fails in Phase 3                                             | Docker 29.10.1, in Docker's `resolute` suite, fixes its default profile for this setting (Docker release notes); Phase 4 upgrades to it. For Chromium or Obsidian, read `journalctl -k --grep apparmor` before changing anything. |
| The upgrade stops partway                                                         | the upgrader reports an error                                                                             | `sudo dpkg --configure -a`, then `sudo apt-get -f install`; no reboot until `dpkg --audit` is empty.                                                                                                                              |
| Nothing recovers                                                                  | the server cannot boot or serve                                                                           | Full restore from the NAS (Rollback R5), about four to five hours.                                                                                                                                                                |

---

## Implementation Units

### PR 1: before the window

Ships U1 and U2 to `dev` in one PR. Both are version-neutral (R9) and must be in `~/dotfiles` before Phase 2.

### U1. Playwright WebKit archive per Ubuntu release

**Goal:** the system browser set provisions the WebKit build Playwright asks for on the host's Ubuntu release.

**Requirements:** R8, R9.

**Dependencies:** none.

**Files:**

- `scripts/playwright-browsers/lib/plan.sh`
- `config/playwright/browsers.pin`
- `scripts/playwright-browsers/lib/pin.sh`, if the required-archive rule needs a per-release case
- `tests/playwright-browsers-pin.bats`, `tests/playwright-browsers-deploy.bats`, `tests/playwright-browsers-check.bats`,
  `tests/lib/browser-set.bash`
- `docs/runbooks/playwright-browser-launch.md`

**Approach:**

1. Add a `webkit-ubuntu-26.04.zip` row for `linux-x64` beside the 24.04 row in `PW_TABLE`.
2. On Linux, choose between the two WebKit rows by the `ID` and `VERSION_ID` of `/etc/os-release`, mirroring the pinned
   library's own mapping: Ubuntu 26.x and 27.x take the 26.04 archive, and every other host takes the 24.04 archive,
   which is what the library itself falls back to.
3. Read the file from a path a test can replace, defaulting to `/etc/os-release`.
4. Hash `webkit-ubuntu-26.04.zip` at WebKit revision 2311 in the pin, so every host's pin carries both Linux WebKit
   archives. Playwright's CDN serves both at that revision (HTTP 200, checked 2026-12-06), so the pin's revision stays.

**Patterns to follow:** the macOS WebKit choice in `plan.sh` (`pw_mac_webkit`), which already picks one archive per OS
release from the same table.

**Test scenarios:**

- An os-release with `ID=ubuntu`, `VERSION_ID="24.04"` provisions `webkit-ubuntu-24.04.zip`, exactly as today.
- An os-release with `VERSION_ID="26.04"` provisions `webkit-ubuntu-26.04.zip` into `webkit-2311`.
- A `webkit-2311` whose `.dotfiles-record` names the 24.04 archive, on a 26.04 host, is re-provisioned from the 26.04
  archive, and `--check` reports it before the deploy runs.
- A non-Ubuntu Linux os-release takes the 24.04 archive.
- A pin without the 26.04 WebKit sha256 fails as `pin-incomplete`, naming the archive.

**Verification:** on the server after the upgrade, `scripts/playwright-browsers-deploy.sh --check` names the 26.04
WebKit archive until the deploy runs and passes after it. A WebKit page opens through Playwright, and the full suite
passes on CI.

### U2. Keep `/tmp` on disk

**Goal:** one command keeps `/tmp` on the root file system on 26.04, and a check without root says whether it is.

**Requirements:** R6, R9.

**Dependencies:** none.

**Files:**

- `scripts/tmp-on-disk-deploy.sh` (new)
- `tests/tmp-on-disk-deploy.bats` (new)
- `AGENTS.md`, under the system-level configuration sections
- `README.md`, in the paragraph listing the other system-level configs

**Approach:**

1. As root, mask `tmp.mount` and run `systemctl daemon-reload`. A mask exists before the unit does, so on 24.04 it
   changes nothing (KTD6).
2. `--check` runs without root: exit 0 when the mask is in place and `/tmp` is not a tmpfs; on drift, print the command
   that fixes it and exit 1. When the mask is in place but `/tmp` is still a tmpfs, say a reboot is pending.
3. `--dest DIR` writes the mask's link under `DIR` and skips the root check and the reload; the suite drives the script
   through it, with a stub `findmnt` first on `PATH` to report the file system type of `/tmp`.

**Patterns to follow:** `scripts/sysctl-deploy.sh` for the `--check` and `--dest` shape and its error prefixes, and
`tests/sysctl-deploy.bats`.

**Test scenarios:**

- `--dest DIR` creates `DIR/tmp.mount` as a link to `/dev/null`; a second run changes nothing and exits 0.
- `--check` against a sandbox with the mask and a non-tmpfs `/tmp` exits 0.
- `--check` with no mask exits 1 and prints the `sudo` command.
- `--check` with the mask while `/tmp` reports `tmpfs` exits 1 and names the pending reboot.
- Run live without root, the script exits 1 before changing anything.

**Verification:** on the server after the reboot, `findmnt -n -o FSTYPE /tmp` prints `ext4` and
`scripts/tmp-on-disk-deploy.sh --check` exits 0.

### The runbook: no PR

U3 to U6 are Brett's, and their commands are in the [Runbook](#runbook). They change the host, not the repository.

### U3. Pre-flight, the day before

**Goal:** the server enters the window rebooted onto its newest 24.04 kernel, with one fallback kernel, a recorded
baseline, a fresh resolution rehearsal, and the GPU timers on.

**Requirements:** R3, R4, R7, R10.

**Dependencies:** U1, U2 merged and pulled.

**Files:** none.

**Approach:** [Phase 1](#phase-1-the-day-before), steps 1.1 to 1.6. The reboot onto `6.8.0-151-generic` is already
pending (the server runs `6.8.0-146`), and doing it a day early proves a plain reboot brings every service back, so a
failure after the upgrade is the upgrade's. Purging `6.8.0-146` and the image-less `6.8.0-111` headers leaves DKMS one
24.04 kernel to rebuild for during the upgrade, as Procedure A.1 step 3 of the GPU runbook does for a driver change.
`scripts/host-jobs-enable.sh` turns on the two GPU timers, which are linked but not enabled on the server (measured
2026-12-06).

**Test scenarios:** Test expectation: none -- operator procedure; its checks are the gates in Phase 1.

**Verification:** every Phase 1 gate holds.

### U4. Backup

**Goal:** the server's state at the start of the window can be restored from the NAS.

**Requirements:** R10.

**Dependencies:** U3.

**Files:** none.

**Approach:** KTD5. Level 0 is Phase 1 step 1.6; level 1 is Phase 2 step 2.2. Both write to
`/mnt/nas/backups/ubuntu-26-04/`, with the incremental snapshot files beside them.

**Test scenarios:** Test expectation: none -- the archive's verification is the gate.

**Verification:** `zstd -t` passes on both archives, and a listing of level 0 holds `./etc/ssh/sshd_config` and
`./boot/grub/grub.cfg`.

### U5. The window

**Goal:** the server runs 26.04.1 with every pre-reboot gate green, then reboots onto `7.0.0-48-generic`.

**Requirements:** R1, R2, R3, R6, R11.

**Dependencies:** U4.

**Files:** none.

**Approach:** [Phase 2](#phase-2-the-window), with the prompt answers from KTD4, KTD8, and KTD12.

**Test scenarios:** Test expectation: none -- the G2 and G3 gates decide.

**Verification:** G3 passes, and the server is reachable after the reboot.

### U6. Verification and return to service

**Goal:** every check in the baseline passes again on 26.04, and the third-party sources and the agent slots are back.

**Requirements:** R1 to R8.

**Dependencies:** U5.

**Files:** none.

**Approach:** [Phase 3](#phase-3-verification) then [Phase 4](#phase-4-after-the-window). A result that matches the
Phase 1 baseline, such as a unit that already failed before, is not a regression.

**Test scenarios:** Test expectation: none -- Phase 3 is the test list.

**Verification:** Phase 3 passes, and the full suite passes on the upgraded server.

### PR 2: after the upgrade

Waits on: the upgrade (U6) having run, since every fact it writes is true only afterwards. PR 1 merges first, in merge
order only.

### U7. Docs to present truth on 26.04

**Goal:** the repo's docs describe the server as it runs on 26.04 and stay true for 24.04 hosts.

**Requirements:** R9.

**Dependencies:** U6.

**Files:**

- `docs/runbooks/headless-gpu-server-nvidia-driver.md`: the server's release in the title and canonical state, the
  kernel list, and the Debian version suffix in its examples; Procedure E's "noble-updates or noble-security" becomes
  the running release's `-updates` or `-security` pocket.
- `stow/local/dot-local/bin/nvidia-lts-watch`: the header comment names `noble-proposed`; the logic already matches any
  release.
- `AGENTS.md` and `README.md`, only where a sentence states this server's release.

**Approach:** edit only statements the upgrade made false; leave statements about 24.04 that stay true for the fleet.

**Test scenarios:** Test expectation: none -- prose only; the existing suites for `nvidia-lts-watch` and the docs gates
run unchanged.

**Verification:** `rg -n 'noble|24\.04'` over the changed files finds only statements still true on the fleet's 24.04
hosts.

---

## Runbook

### Conventions

- Run every step from a direct SSH login to the server (from the Mac: `ssh <server>`), inside `tmux new -s upgrade`.
  Never from a Rex tab or an agent slot (KTD7). Reattach after a drop with `tmux attach -t upgrade`.
- Lines starting `sudo` are Brett's. Unprefixed lines run as Brett's user and change nothing unless marked.
- `BK=/mnt/nas/backups/ubuntu-26-04` in every shell the steps use.
- Each step's expected result follows it. When the result differs, stop at that step.

### Phase 0: prerequisites

0.1. PR 1 (U1, U2) is merged to `dev`, then pulled:

```bash
git -C ~/dotfiles pull --ff-only
```

0.2. A 24.04 desktop live USB is written and next to the server, and a keyboard and monitor can reach it (Q1, Q2).

0.3. Agent work is wound down: `agent-slot list --output json` shows no slot mid-task that cannot be interrupted.

### Phase 1: the day before

Downtime: one reboot, about 5 minutes unreachable and 15 minutes until the slots are back.

1.1. Record the baseline on disk, never in `/tmp`, which every boot empties. The copy of `/etc/apt` is what Phase 4
restores the third-party sources from (KTD9):

```bash
mkdir -p ~/upgrade-26-04/baseline && cd ~/upgrade-26-04/baseline
nvidia-gpu-verify > gpu.txt 2>&1; ~/.local/bin/qmd-gpu-verify > qmd-gpu.txt 2>&1
systemctl --failed --no-legend > failed-system.txt; systemctl --user --failed --no-legend > failed-user.txt
systemctl --user list-timers --all --no-legend > timers.txt
agent-slot doctor --output json > agent-slot-doctor.json
ssh -v -T git@github.com 2>&1 | grep 'kex: algorithm' > kex-github.txt
dpkg --get-selections > selections.txt; apt-mark showmanual > manual.txt
cp -r /etc/apt/sources.list.d /etc/apt/preferences.d .
tailscale serve status > tailscale-serve.txt
sudo docker ps --format '{{.Names}} {{.Image}} {{.Status}}' > docker.txt
```

Expected: `gpu.txt` ends `all checks passed`. Measured 2026-12-06, the failed units were `nvidia-cdi-refresh.path`
(system) and `box-bisync.service` (user), and the GitHub key exchange was `sntrup761x25519-sha512@openssh.com`.

1.2. Turn on the GPU timers, linked but not enabled on the server:

```bash
bash ~/dotfiles/scripts/host-jobs-enable.sh
systemctl --user list-timers nvidia-gpu-verify.timer nvidia-lts-watch.timer
```

Expected: both timers list a next run. `nvidia-lts-watch.service` then fails at once with "NVIDIA 620-server-open
620.70.06-0ubuntu0.24.04.1 is in noble-updates", as it would have since that release: the watch working, not a fault
(Q4).

1.3. Reboot rehearsal onto `6.8.0-151-generic`. Stopping the Rex server first lets it save the tab layout, which a
shutdown's five-second limit does not:

```bash
systemctl --user stop rex-server.service
sudo systemctl reboot
```

After it: `uname -r` prints `6.8.0-151-generic`, `nvidia-gpu-verify` passes, and the [Phase 3](#phase-3-verification)
checks V4 to V6 match the baseline. Resume any slot with `agent-slot resume`.

1.4. Drop the older kernel and the stale headers. Simulate first; the `Remv` lines must name only these packages:

```bash
P="linux-image-6.8.0-146-generic linux-modules-6.8.0-146-generic linux-modules-extra-6.8.0-146-generic \
linux-headers-6.8.0-146 linux-headers-6.8.0-146-generic linux-tools-6.8.0-146 linux-tools-6.8.0-146-generic \
linux-headers-6.8.0-111 linux-headers-6.8.0-111-generic"
apt-get -s purge ${=P} | grep -E '^(Remv|Purg)'
sudo apt-get purge ${=P}
/usr/sbin/dkms status nvidia
nvidia-gpu-verify
```

Expected: DKMS lists `6.8.0-151-generic` only, and the check passes. `${=P}` splits the list in zsh.

1.5. Rehearse the resolution again (KTD3). Nothing here needs root or changes the host's apt state:

```bash
R=~/upgrade-26-04/aptsim; mkdir -p $R/lists/partial $R/cache/archives/partial $R/sources
sed -n '/^Types/,$p' /etc/apt/sources.list.d/ubuntu.sources | sed 's/noble/resolute/g' > $R/sources/ubuntu.sources
O=(-o Dir::Etc::SourceList=/dev/null -o Dir::Etc::SourceParts=$R/sources -o Dir::State::Lists=$R/lists
   -o Dir::Cache=$R/cache -o Debug::NoLocking=1 -o APT::Sandbox::User=$USER)
apt-get $O update -qq
apt-get $O -s dist-upgrade > $R/dist-upgrade.txt
grep -E '^Remv' $R/dist-upgrade.txt
grep -E '^Inst nvidia-dkms-580-server-open|^Inst openssh-server|^Inst linux-image-[0-9]' $R/dist-upgrade.txt
```

Expected: `Remv` names only the five packages in KTD3 (and the purged kernel no longer appears);
`nvidia-dkms-580-server-open` resolves to a `580.*-0ubuntu0.26.04.*` version whose upstream part matches the loaded
module (`cat /sys/module/nvidia/version`); `openssh-server` to `1:10.2p1-*`. A newer 580 point release is fine. A
different branch, or a missing `-server` package, means stop.

1.6. Level-0 backup, online, about three hours (KTD5):

```bash
BK=/mnt/nas/backups/ubuntu-26-04; mkdir -p $BK
sudo tar --create --file=- --listed-incremental=/var/backups/ubuntu-26-04-level0.snar \
  --one-file-system --numeric-owner --acls --xattrs --sparse --anchored \
  --exclude='./tmp/*' --exclude='./var/tmp/*' --exclude='./swap.img' --exclude="./${HOME#/}/.cache/*" \
  -C / . boot boot/efi | zstd -T0 -3 > $BK/level0.tar.zst
sudo cp /var/backups/ubuntu-26-04-level0.snar $BK/
zstd -t $BK/level0.tar.zst && zstd -dc $BK/level0.tar.zst | tar -tf - | grep -cE '^\./(etc/ssh/sshd_config|boot/grub/grub\.cfg)$'
```

Expected: `zstd -t` reports OK and the count is 2. The read-back runs over WiFi too; start it overnight. Quote every
pattern: unquoted, zsh expands `./tmp/*` itself.

### Phase 2: the window

Downtime: about two and a half hours for slots, Rex, qmd, and ollama. SSH stays up except across the reboot.

2.1. Quiesce. Stopping the Rex server saves its tabs:

```bash
systemctl --user stop rex-server.service
systemctl --user stop '*.timer'
systemctl --user stop qmd-serve.service caddy.service codex-proxy.service obsidian.service
sudo systemctl stop ollama.service
sudo systemctl stop docker.service docker.socket
```

2.2. Level-1 backup, minutes (KTD5):

```bash
BK=/mnt/nas/backups/ubuntu-26-04
sudo cp /var/backups/ubuntu-26-04-level0.snar /var/backups/ubuntu-26-04-level1.snar
sudo tar --create --file=- --listed-incremental=/var/backups/ubuntu-26-04-level1.snar \
  --one-file-system --numeric-owner --acls --xattrs --sparse --anchored \
  --exclude='./tmp/*' --exclude='./var/tmp/*' --exclude='./swap.img' --exclude="./${HOME#/}/.cache/*" \
  -C / . boot boot/efi | zstd -T0 -3 > $BK/level1.tar.zst
zstd -t $BK/level1.tar.zst
```

2.3. Upgrade, 60 to 90 minutes:

```bash
sudo do-release-upgrade
```

Answer the upgrader as follows.

| Prompt                                                       | Answer                                                                                                             | Why                                           |
| ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------ | --------------------------------------------- |
| Continue running under SSH; start an extra sshd on port 1022 | `y`, `y`                                                                                                           | KTD7                                          |
| Third-party sources disabled                                 | continue                                                                                                           | KTD9                                          |
| Packages from no remaining source ("foreign"), continue?     | `y` once the list holds only KTD9's third-party packages and old kernels                                           | KTD9: they stay installed                     |
| "Do you want to start the upgrade?"                          | `d` first: the removal list must name none of the KTD9 keep list or any `nvidia-*`/`libnvidia-*` package; then `y` | G2                                            |
| Restart services during package upgrades without asking      | Yes                                                                                                                | the services are already stopped or stateless |
| `/etc/ssh/sshd_config` (ucf)                                 | install the package maintainer's version                                                                           | KTD4                                          |
| `/etc/apparmor.d/obsidian`                                   | `Y` (maintainer's)                                                                                                 | KTD12                                         |
| Any other conffile                                           | `N` (keep local), and note the file                                                                                | KTD12                                         |
| "Remove obsolete packages?"                                  | `N`                                                                                                                | KTD8                                          |
| "Restart required … Continue?"                               | `N`                                                                                                                | the G3 gate runs first                        |

2.4. Pre-reboot gate G3, every line must hold:

```bash
sudo dpkg --audit                                   # prints nothing
/usr/sbin/dkms status nvidia                        # installed for 7.0.0-48-generic and 6.8.0-151-generic
ls /boot/vmlinuz-7.0.* /boot/initrd.img-7.0.*       # both present
sudo netplan generate                               # exits 0
sudo sshd -t                                        # exits 0
```

2.5. Fix-ups before the reboot:

```bash
sudo ~/dotfiles/scripts/sshd-locale-deploy.sh       # KTD4: AcceptEnv COLORTERM NO_COLOR
sudo ~/dotfiles/scripts/tmp-on-disk-deploy.sh       # KTD6
~/dotfiles/scripts/tmp-on-disk-deploy.sh --check    # mask in place
```

2.6. Reboot, then reconnect over SSH, or over Tailscale SSH if `sshd` does not answer:

```bash
sudo systemctl reboot
```

### Phase 3: verification

Compare each result with the Phase 1 baseline.

- V1. Release and kernel: `grep VERSION= /etc/os-release` names 26.04.1, and `uname -r` prints `7.0.0-48-generic` or
  later.
- V2. SSH (R1, R2):
  - `ssh -V` prints `OpenSSH_10.2p1`.
  - `ssh -v -T git@github.com 2>&1 | grep 'kex: algorithm'` prints `mlkem768x25519-sha256`.
  - From the Mac, a new `ssh <server>` session works and `echo $LANG` prints `C.UTF-8`. Its `ssh -v` names the key
    exchange the Mac's OpenSSH negotiates; `mlkem768x25519-sha256` needs 9.9 or later on the Mac.
  - `grep -n AcceptEnv /etc/ssh/sshd_config` shows `AcceptEnv COLORTERM NO_COLOR`.
- V3. GPU (R3, R4):
  - `nvidia-gpu-verify` passes every check. Expect `0ubuntu0.26.04.1` versions and DKMS builds for `7.0.0-48-generic`
    and `6.8.0-151-generic`.
  - `~/dotfiles/scripts/nvidia-deploy.sh --check` reports the guard deployed.
  - `nvidia-lts-watch` exits 1 naming `620.70.06-0ubuntu0.26.04.1` in `resolute-updates` or `resolute-security`, as the
    rehearsal's package lists show. That is the expected state, not a failure of the upgrade; the 620 move is Q4.
  - `systemctl --user list-timers nvidia-gpu-verify.timer nvidia-lts-watch.timer` lists both.
- V4. System config (R5, R6):
  - `systemctl is-active apparmor-playwright.service` prints `active`, and `sudo aa-status | grep playwright` lists both
    profiles.
  - `~/dotfiles/scripts/sysctl-deploy.sh --check` exits 0.
  - `findmnt -n -o FSTYPE /tmp` prints `ext4`, and `~/dotfiles/scripts/tmp-on-disk-deploy.sh --check` exits 0.
  - `ls /mnt/nas` lists the share.
  - `systemctl is-active tailscaled tailscale-serve-setup.service rex-login-server.service` prints `active` three times,
    and `tailscale serve status` lists the Services the baseline had.
- V5. Services (R7):
  - `systemctl --failed` and `systemctl --user --failed` list nothing beyond the baseline.
  - `systemctl --user is-active rex-server.service qmd-serve.service caddy.service codex-proxy.service obsidian.service`
    and `systemctl is-active ollama.service` print `active`. Obsidian's Electron runs under the AppArmor profile whose
    conffile the upgrade replaces (KTD12); if it is not active, read `journalctl -k --grep apparmor` first.
  - Docker's containers are checked in Phase 4.1, after Docker's own `resolute` build is installed.
  - Rex.app on the Mac connects and shows the restored tabs.
  - `agent-slot doctor --output json` reports `ok`; `agent-slot resume` brings back each slot that was live.
  - `~/.local/bin/qmd-gpu-verify` passes, and a `qmd query` returns results.
  - `curl -s 127.0.0.1:11500/api/version` answers through Caddy, and a short `ollama run` shows `size_vram` above 0 (GPU
    runbook A.3 step 4).
  - `journalctl --user -u box-bisync -n 20` shows runs at least as healthy as the baseline.
- V6. Tools (R8):
  - `brew config` prints `Host glibc: 2.43`; `brew doctor` raises nothing new; `tmux -V`, `caddy version`,
    `gh --version`, `bun --version`, and `uv --version` run.
  - `sudo --version` names sudo-rs, and `sudo -k; sudo true` prompts and succeeds.
  - `~/dotfiles/scripts/playwright-browsers-deploy.sh --check` names the 26.04 WebKit archive; run the deploy, and the
    check passes.
  - A Chromium launch through `browse` keeps its sandbox.
- V7. The repo on 26.04 (R9): from `~/dotfiles`, `scripts/run-tests --all` passes, run in the background, and
  `scripts/run-tests --perf-only` passes.

### Phase 4: after the window

4.1. Re-enable the third-party sources from the Phase 1 copy (KTD9). Copying a baseline file back undoes both of the
upgrader's changes: it drops `Enabled: no` from a `.sources` file and recreates a deleted `.list` file. Docker and
Tailscale move to `resolute` on the way; the CUDA list stays out.

```bash
B=~/upgrade-26-04/baseline/sources.list.d D=/etc/apt/sources.list.d
mkdir -p ~/upgrade-26-04/after
sudo find /etc/apt -maxdepth 2 \( -name '*.list.disabled' -o -name '*.distUpgrade' \) -exec mv -t ~/upgrade-26-04/after/ {} +
for f in cursor.sources rex.sources nodesource.list nvidia-container-toolkit.list; do
  sudo install -m 644 "$B/$f" "$D/$f"
done
sed 's/^Suites: noble$/Suites: resolute/' "$B/docker.sources" | sudo tee "$D/docker.sources" >/dev/null
sed 's| noble main$| resolute main|' "$B/tailscale.list" | sudo tee "$D/tailscale.list" >/dev/null
grep -h -E '^(Suites|deb |Enabled)' "$D"/*.sources "$D"/*.list   # no Enabled: no, no noble
sudo apt-get update
apt-cache policy docker-ce tailscale rex cursor nodejs nvidia-container-toolkit | grep -E '^[a-z]|Candidate'
sudo apt-get -s upgrade | grep -E '^(Inst|Remv)'
```

Expected: `apt-get update` reports no source error, each package has a candidate, `docker-ce` is offered 29.10.1 or
later from `resolute`, and the simulation lists no `Remv`. Then upgrade and check the containers against the baseline:

```bash
sudo apt-get upgrade
sudo systemctl start docker.socket docker.service
sudo docker ps --format '{{.Names}}' | sort | diff <(cut -d' ' -f1 ~/upgrade-26-04/baseline/docker.txt | sort) - # prints nothing
```

`~/upgrade-26-04/after/` keeps the upgrader's leftovers, the disabled CUDA list among them, for the CUDA follow-up.

4.2. Start the stopped timers if a unit did not start at boot (`systemctl --user start <unit>.timer`), and resume slots.

4.3. Open PR 2 (U7). After a week on 26.04, run the follow-ups under
[Deferred to Follow-Up Work](#deferred-to-follow-up-work).

### Rollback and recovery

Canonical does not support downgrading a release, so the way back to 24.04 is a full restore (R5). Every other failure
is fixed forward on 26.04.

- R1 GPU. **Before the reboot,** DKMS failed for 7.0: follow Procedure C of the GPU runbook on the running 6.8.0-151
  kernel. If the build still fails, install Ubuntu's prebuilt module for the new kernel, built from the same 580.196.07
  source and not in conflict with `nvidia-dkms-580-server-open`:

  ```bash
  sudo apt-get -s install linux-modules-nvidia-580-server-open-7.0.0-48-generic | grep -E '^(Inst|Remv)'  # one Inst, no Remv
  sudo apt-get install linux-modules-nvidia-580-server-open-7.0.0-48-generic
  ```

  `nvidia-gpu-verify` keeps failing its DKMS check while the prebuilt module stands in; purge the prebuilt module once
  DKMS builds for 7.0.
  **After the reboot,** the module does not load: install the prebuilt module the same way, or at the console hold `Esc`
  during boot and pick "Advanced options for Ubuntu", then `6.8.0-151-generic`, where DKMS built 580 during the upgrade.
- R2 SSH. Connect with Tailscale SSH (`tailscale ssh <user>@<server>` from the Mac), or a Rex.app tab through the login
  server. Then `sudo sshd -t`, restore from `/etc/ssh/sshd_config.ucf-old` if the merge is at fault, and rerun
  `scripts/sshd-locale-deploy.sh`.
- R3 Network. At the console: `networkctl`, `journalctl -b -u netplan-wpa-wlp8s0`, `sudo netplan apply`. If the 7.0
  kernel's WiFi driver is at fault, boot 6.8.0-151 as in R1.
- R4 Upgrade stopped partway. `sudo dpkg --configure -a`, `sudo apt-get -f install`, then `sudo apt-get dist-upgrade`;
  the upgrader's logs are in `/var/log/dist-upgrade/`. No reboot until `dpkg --audit` is empty.
- R5 Full restore, about four to five hours. Boot the live USB, join the WiFi, mount the NAS share, and open a root
  shell, then:

```bash
vgchange -ay ubuntu-vg
mkfs.ext4 -F /dev/ubuntu-vg/ubuntu-lv && mount /dev/ubuntu-vg/ubuntu-lv /mnt/t
mkfs.ext4 -F -U <uuid of /boot from the backup's /etc/fstab> /dev/nvme0n1p2
mkdir -p /mnt/t/boot && mount /dev/nvme0n1p2 /mnt/t/boot && mkdir -p /mnt/t/boot/efi && mount /dev/nvme0n1p1 /mnt/t/boot/efi
zstd -dc <share>/backups/ubuntu-26-04/level0.tar.zst | tar --listed-incremental=/dev/null -xpf - --numeric-owner --acls --xattrs -C /mnt/t
zstd -dc <share>/backups/ubuntu-26-04/level1.tar.zst | tar --listed-incremental=/dev/null -xpf - --numeric-owner --acls --xattrs -C /mnt/t
for d in dev proc sys run; do mount --rbind /$d /mnt/t/$d; done
chroot /mnt/t sh -c 'grub-install /dev/nvme0n1 && update-grub && update-initramfs -u -k all'
```

`/etc/fstab` names the root LV by its LVM UUID, which `mkfs` does not change, and `/boot` by its file-system UUID, which
`mkfs -U` restores. The EFI partition is extracted over in place, not reformatted.

### Downtime

| Phase                      | Wall clock           | Unreachable             | Services down                             |
| -------------------------- | -------------------- | ----------------------- | ----------------------------------------- |
| Phase 1, reboot rehearsal  | 15 min               | about 5 min             | slots and Rex, 15 min                     |
| Phase 1, level-0 backup    | about 3 h, overnight | none                    | none                                      |
| Phase 2 and 3, the window  | about 2.5 h          | about 5 min, the reboot | slots, Rex, qmd, ollama: the whole window |
| R5 full restore, if needed | 4 to 5 h             | throughout              | everything                                |

---

## Verification Contract

| Gate                   | Command                                                                            | Where              |
| ---------------------- | ---------------------------------------------------------------------------------- | ------------------ |
| PR 1 suites            | `scripts/run-tests tests/playwright-browsers-*.bats tests/tmp-on-disk-deploy.bats` | slot, `pre-commit` |
| Full mirror            | `pre-push` (ShellCheck, actionlint, bats, core-env guard)                          | slot               |
| CI                     | the `shellcheck` and `bats` jobs, on `ubuntu-26.04` runners                        | PR 1, PR 2         |
| Host before the window | Phase 1 gates                                                                      | server, Brett      |
| Host after the window  | Phase 3, V1 to V7                                                                  | server, Brett      |

## Definition of Done

- PR 1 is merged to `dev` with green CI, and `~/dotfiles` holds it.
- The level-0 and level-1 archives are on the NAS and pass `zstd -t`.
- The server runs 26.04.1 and Phase 3 passes, with every remaining failure present in the Phase 1 baseline.
- `ssh -v -T git@github.com` from the server negotiates `mlkem768x25519-sha256`.
- The third-party sources are re-enabled, and nothing they hold was removed.
- PR 2 is open with U7.
- `~/upgrade-26-04/aptsim` is deleted; the baseline and the backups are kept until the follow-ups are done.

## Open Questions

- Q1. Can Brett reach the server's console during Phase 1's reboot and the window? If not, build the remote GRUB
  fallback listed under "Considered and not built" before the window.
- Q2. Is there a 24.04 live USB, and is the NAS reachable from it over WiFi? Without one, the full restore (R5) waits on
  making one.
- Q3. Which day for the window, with the level-0 backup the evening before?
- Q4. When does the server move to the 620-server driver? `resolute-updates` and `resolute-security` already carry
  `620.70.06-0ubuntu0.26.04.1`, so `nvidia-lts-watch` fails from the first boot on 26.04. Recommendation: after a week
  settled on 26.04 with 580 (KTD2), as its own window under Procedure E of the GPU runbook, so a GPU fault is never
  confounded with the release upgrade.

## Review log

- 2026-12-06 23:50 CST: plan written.
- 2026-12-07 00:00 CST: `/plan-devex-review` started.
