---
title: Ubuntu 26.04 Upgrade of the Linux Server - Plan
type: feat
date: 2026-12-06
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
status: deprecated
---

# Ubuntu 26.04 Upgrade of the Linux Server - Plan

**Deprecated.** The server moves to 26.04 by a fresh install on a new disk:
[2026-12-28-0030-feat-ubuntu-26-04-fresh-install-plan.md](2026-12-28-0030-feat-ubuntu-26-04-fresh-install-plan.md).
U7 and U9 below stay in force through that plan's U5.

## Goal Capsule

- **Objective:** SSH to and from the Linux server, GitHub included, negotiates the ML-KEM hybrid key exchange
  (`mlkem768x25519-sha256`) through the system OpenSSH; the server runs the NVIDIA 620 `-server` driver with every GPU
  consumer passing the smoke list; and every service and check the server ran on Ubuntu 24.04 works again on 26.04,
  while the 24.04 hosts that run the same dotfiles see no change.
- **Means:** an in-place `do-release-upgrade` to 26.04.1 LTS on the 580 driver (KTD1), then, in the same window and only
  once the upgraded server passes its checks on 580, the move to 620 (KTD2). One version-neutral dotfiles PR (U1, U2)
  and a two-level backup to the NAS (KTD5) come first. Brett runs it all from the [Runbook](#runbook).
- **Authority:** Brett runs every `sudo` step. His answers to Q1 to Q4 are under
  [Decisions by Brett](#decisions-by-brett): the window is Saturday 2026-12-12, with the level-0 backup on the evening
  of Friday 2026-12-11. The slot's brief sets scope and limits; this plan decides mechanism within them. Evidence
  measured on the server on 2026-12-06 is marked as such.
- **Execution profile:** three parts.
  - PR 1 to `dev` (U1, U2): repository changes, no root, merged and pulled into `~/dotfiles` before Friday 2026-12-11.
  - The runbook (U3 to U6, U8): Brett at a terminal on the server; nothing in it runs unattended.
  - PR 2 to `dev` (U7, U9): docs brought to present truth and `nvidia-lts-watch` retired, opened only after the window,
    because only then are its facts true.
- **Stop conditions:**
  - Any pre-flight gate in [Phase 1](#phase-1-the-day-before) fails, or the level-0 backup does not verify: do not start
    the window.
  - The upgrader's removal list names a package from the keep list in KTD9: answer `N` and stop.
  - After the upgrade and before the reboot, `dpkg --audit` reports anything or DKMS has not built the nvidia module for
    the new kernel: do not reboot; go to [Rollback and recovery](#rollback-and-recovery).
  - A smoke line that passed on 24.04 fails on 26.04 with 580: the 620 move waits until it passes, so a GPU fault is
    never mixed up with a release fault. A `docker-*` line is the exception (provisional, E-D1): Docker runs its 24.04
    build until Phase 5.1, so that line is rechecked there.

---

## Product Contract

### Summary

Upgrade the Linux server in place from Ubuntu 24.04.5 to 26.04.1 LTS so its system OpenSSH becomes 10.2p1, which
negotiates `mlkem768x25519-sha256` by default. Before the window, one dotfiles PR makes two host behaviours
version-neutral: Playwright's WebKit archive follows the Ubuntu release, and `/tmp` stays on disk. The window itself is
a runbook Brett runs: quiesce, incremental backup, upgrade, gated reboot, verification. The NVIDIA `-server` 580 branch
carries through the release upgrade unchanged, since 26.04 ships the same driver version; once the upgraded server
passes its checks and the GPU smoke list on 580, the same window moves it to 620 and runs the smoke list again.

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

- R3. The NVIDIA `-server` driver loads on the 26.04 kernel from a DKMS build, 580 after the release upgrade and 620
  after the branch move, and `nvidia-gpu-verify` passes every check on each, the apt guard included.
- R4. The `nvidia-gpu-verify` user timer runs daily on the server after the window. `nvidia-lts-watch`, whose job ends
  once the server runs 620, is retired as Procedure E of the GPU runbook directs.
- R12. Every GPU consumer on the server passes the [GPU smoke list](#gpu-smoke-list) on 24.04, on 26.04 with 580, and on
  26.04 with 620: CUDA compute, NVENC and NVDEC through ffmpeg, Vulkan, ollama, whisper.cpp, mineru, qmd, the
  personaplex virtualenv, and every Docker container that uses the GPU.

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
- One driver branch change, 580 to 620, in the window and after the release upgrade has passed its checks (KTD2). No
  move to the non-server family.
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
- Write a reusable fleet runbook from this one once the server has run on 26.04.

#### Considered and not built

- **An LVM snapshot as the rollback point.** The root LV fills the whole volume group (1997117849600 of 1997122043904
  bytes), so there is nothing to snapshot into without shrinking ext4 offline.
- **A remote GRUB fallback** (`GRUB_DEFAULT=saved` with `grub-reboot`). It would let a failed first boot fall back
  without a console, but it changes the host's GRUB config for one boot, and Brett can reach the console (Q1). It
  becomes worth building if the window has to run without anyone at the server.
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
- KTD2. **Carry 580 through the release upgrade, then move to 620 in the same window** (Brett's answer to Q4).
  `resolute-updates` and `resolute-security` carry `580.196.07-0ubuntu0.26.04.1` for every package `nvidia-gpu-verify`
  checks: the headless metapackage, `nvidia-dkms-580-server-open`, `nvidia-utils`, `libnvidia-compute`, `-gl`,
  `-encode`, `-decode`, the firmware, and the common packages (rehearsal). The upstream version matches the loaded
  module, so the release upgrade rebuilds the same driver for kernel `7.0.0-48-generic` and nothing else about the GPU
  changes. Phase 3 verifies the release on 580, the GPU smoke list included. Phase 4 then runs Procedure E of the GPU
  runbook with `B=620`, whose packages both pockets carry at `620.70.06-0ubuntu0.26.04.1`, and runs the smoke list
  again, so a fault after the move is the branch's and a fault before it the release's. Nothing in the repo changes
  for 620. The guard's `src:` pattern is anchored, `^nvidia-graphics-drivers(-[0-9]+)?$`, so it refuses the non-server
  620 family as it does 580's and leaves `nvidia-graphics-drivers-620-server` installable. No other file in
  `/etc/apt/preferences.d` names a branch (it holds the guard, `cuda-repository-pin-600`, `nodejs`, `nsolid`, and
  `rex`), and `nvidia-gpu-verify` reads the loaded branch at run time. Driver 620's NVENC API 13.1 serves every encoder
  built for 13.0 or older (GPU runbook). The way back is Procedure E with `B=580` and a reboot (R6); the prebuilt 580
  module stays the rollback for a failed DKMS build (R1). The release notes' `ubuntu-drivers install nvidia:595` path is
  the non-server family the guard refuses, and is not taken. 620-server is in `multiverse`, which Canonical does not
  support, while 580-server is in `restricted`, supported to June 2028; Brett confirmed the 620 move with that known on
  2026-12-10.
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
- KTD13. **One GPU smoke list, run at three points** ([GPU smoke list](#gpu-smoke-list)): on 24.04 in Phase 1, which
  proves the commands before the window, then on 26.04 with 580, then with 620. Each run writes
  `~/upgrade-26-04/smoke-<stage>/summary.txt`, one `ok` or `FAIL` line per check, so two stages compare with one `diff`.
  It drives each GPU path a consumer here uses (measured 2026-12-06):
  - CUDA: mineru's torch 2.15 on the CUDA 13.2 runtime runs a matrix multiply; ollama's bundled `cuda_v12` and
    `cuda_v13` runners load a model; qmd's node-llama-cpp is pinned to CUDA (`NODE_LLAMA_CPP_GPU=cuda`); the personaplex
    virtualenv's torch 2.4.1+cu124 reports the device. CUDA 13 needs driver 580 or later, which both branches meet.
  - NVENC and NVDEC: Homebrew's ffmpeg has neither (0 `nvenc` encoders, 0 `cuvid` decoders), so the smoke uses BtbN's
    static ffmpeg 8.1 build from the dated release `autobuild-2026-12-06-12-40`, checked against that release's
    `checksums.sha256`. Its NVENC headers are 13.0, which 580 supports and 620 exceeds, so one build serves every stage.
    The RTX 3090 Ti has no AV1 encoder, so the smoke encodes H.264 and HEVC and decodes both through CUDA;
    `nvidia-gpu-verify` covers the AV1 decode capability.
  - Vulkan: whisper.cpp reaches the GPU only through Homebrew ggml's Vulkan backend (`libggml-vulkan.so`; there is no
    CUDA backend), so its transcription of `jfk.wav` with `~/.cache/whisper.cpp/ggml-medium.en.bin` is the Vulkan
    workload, beside `vulkaninfo`.
  - Docker: step 1.1 lists each running container whose runtime, device requests, or devices name the GPU, and the smoke
    list runs `nvidia-smi -L` inside each one. Docker is enabled at boot (measured 2026-12-07), so at `580` and `620` it
    runs its 24.04 build, until Phase 5.1 installs Docker's `resolute` build and reruns those lines.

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
  G3 -- yes --> W4[sshd-locale-deploy, tmp mask check, reboot]
  W4 --> V[Phase 3: verification on 580, GPU smoke list]
  V --> G4{every check passes or matches the baseline?}
  G4 -- no --> RC
  G4 -- yes --> B1[Phase 4: Procedure E with B=620, reboot, smoke list]
  B1 --> G5{smoke on 620 matches smoke on 580?}
  G5 -- no --> RB[R6: Procedure E with B=580, reboot]
  G5 -- yes --> A[Phase 5: re-enable third-party sources, resume slots, PR 2]
  RB --> A
```

### Assumptions

- Brett can reach the server's console, a keyboard and monitor, during the window and the reboot rehearsal (Q1).
- An Ubuntu 24.04 desktop live USB exists before the window, for a full restore (Q2).
- The window is about three hours on one day, with the level-0 backup the evening before (Q3).
- Agent slots are finished, released, or acceptable to interrupt when the window starts; each slot's clone and
  conversation persist on disk, and `agent-slot resume` brings it back.

### Risks

| Risk                                                                              | Signal                                                                                                                 | Response                                                                                                                                                                                                                          |
| --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| DKMS cannot build 580 for kernel 7.0                                              | the `nvidia-dkms-580-server-open` postinst fails; `/usr/sbin/dkms status nvidia` lacks `7.0.0-48-generic`              | Stop condition: no reboot. Procedure C of the GPU runbook; if unresolved, reboot and run the GPU services on CPU, or boot 6.8.0-151 at the console.                                                                               |
| The 620 module does not build or load on kernel 7.0                               | `/usr/sbin/dkms status nvidia` lacks 620 for `7.0.0-48-generic`, or `nvidia-gpu-verify` fails after the Phase 4 reboot | R6: back to 580, already verified on this release. Ubuntu also publishes the prebuilt `linux-modules-nvidia-620-server-open-7.0.0-48-generic`.                                                                                    |
| A GPU consumer regresses on 620                                                   | a line of `smoke-620/summary.txt` reads `FAIL` where `smoke-580` read `ok`                                             | qmd: `~/dotfiles/scripts/qmd-llama-rebuild.sh` (Procedure E step 5) and a rerun. Anything else: R6.                                                                                                                               |
| WiFi does not come up on 26.04                                                    | no ping after the reboot                                                                                               | Console: `networkctl`, `journalctl -u netplan-wpa-wlp8s0`; boot 6.8.0-151 if the kernel is at fault. Gate G3 runs `netplan generate` first.                                                                                       |
| `sshd` refuses the merged config                                                  | `sudo sshd -t` fails                                                                                                   | Tailscale SSH, then restore the file from the upgrader's `.ucf-old` copy and rerun the script.                                                                                                                                    |
| A third-party package breaks on 26.04 libraries                                   | its service fails in Phase 3                                                                                           | Re-enable its source with the `resolute` suite and upgrade it; otherwise it waits. None is on the critical path for SSH or the GPU.                                                                                               |
| 26.04's new `kernel.apparmor_restrict_unprivileged_unconfined=1` breaks a sandbox | Chromium's sandbox, Obsidian, or a container fails in Phase 3                                                          | Docker 29.10.1, in Docker's `resolute` suite, fixes its default profile for this setting (Docker release notes); Phase 5 upgrades to it. For Chromium or Obsidian, read `journalctl -k --grep apparmor` before changing anything. |
| The upgrade stops partway                                                         | the upgrader reports an error                                                                                          | `sudo dpkg --configure -a`, then `sudo apt-get -f install`; no reboot until `dpkg --audit` is empty.                                                                                                                              |
| Nothing recovers                                                                  | the server cannot boot or serve                                                                                        | Full restore from the NAS (Rollback R5), about four to five hours.                                                                                                                                                                |

---

## Implementation Units

### PR 1: before the window

Ships U1 and U2 to `dev` in one PR. Both are version-neutral (R9) and must be in `~/dotfiles` before Phase 2. A slot the
coordinating session launches builds it from this section alone, on a `feat/` branch cut from `dev`:

- Touches: `scripts/playwright-browsers/lib/plan.sh`, `config/playwright/browsers.pin`,
  `tests/playwright-browsers-pin.bats`, `tests/playwright-browsers-deploy.bats`, `tests/playwright-browsers-check.bats`,
  `tests/lib/browser-set.bash`, `docs/runbooks/playwright-browser-launch.md`, `AGENTS.md`, `README.md`.
- Adds: `scripts/tmp-on-disk-deploy.sh`, `tests/tmp-on-disk-deploy.bats`.
- Gates: `scripts/run-tests tests/playwright-browsers-*.bats tests/tmp-on-disk-deploy.bats`, then `pre-push`. Each new
  test is seen failing before its code is written, as each unit's test list marks.
- Reviews: `ce-code-review`, plus `/devex-review` for the new command.

### U1. Playwright WebKit archive per Ubuntu release

**Goal:** the system browser set provisions the WebKit build Playwright asks for on the host's Ubuntu release.

**Requirements:** R8, R9.

**Dependencies:** none.

**Files (U1's part of PR 1's Touches):**

- `scripts/playwright-browsers/lib/plan.sh`
- `config/playwright/browsers.pin`
- `tests/playwright-browsers-pin.bats`, `tests/playwright-browsers-deploy.bats`, `tests/playwright-browsers-check.bats`,
  `tests/lib/browser-set.bash`
- `docs/runbooks/playwright-browser-launch.md`

`scripts/playwright-browsers/lib/pin.sh` needs no change: `PW_REQUIRED` in `plan.sh` takes every table row that is not
`webkit-mac-*`, so the new row is a required archive and a pin without its hash already fails `pin-incomplete`.

**Approach:**

1. Add `'webkit-ubuntu-26.04.zip|linux-x64|webkit|webkit|pw_run.sh'` to `PW_TABLE` in `plan.sh`, after the 24.04 row.
2. Add `pw_linux_webkit`, beside `pw_mac_webkit`, setting `PW_WEBKIT_ARCHIVE` from the `ID` and `VERSION_ID` of the file
   `PW_OS_RELEASE` names (provisional name, E-D3; default `/etc/os-release`), read with a `while read` loop rather than
   by sourcing it. `ID=ubuntu` with a `VERSION_ID` major of 26 or 27 takes `webkit-ubuntu-26.04.zip`; every other value,
   and an unreadable file, takes `webkit-ubuntu-24.04.zip`, as the pinned library does.
3. In `pw_plan`, call `pw_linux_webkit` on `linux-x64` and `pw_mac_webkit` otherwise, and widen the row filter
   `[[ $archive != webkit-mac-* || … ]]` to every `webkit-*` row. Left at `webkit-mac-*`, both Linux WebKit rows pass it
   and both provision into `webkit-2311` (eng review, A1).
4. Hash `webkit-ubuntu-26.04.zip` at WebKit revision 2311 in the pin, beside the 24.04 line:
   `curl -fsSL https://cdn.playwright.dev/builds/webkit/2311/webkit-ubuntu-26.04.zip | sha256sum`. The CDN served both
   Linux archives at that revision (HTTP 200, checked 2026-12-06), so the revision stays.
5. Add the archive to the fixture map in `tests/lib/browser-set.bash` (`webkit-ubuntu-26.04.zip=pw_run.sh`), and name
   the per-release choice in `docs/runbooks/playwright-browser-launch.md`.

**Patterns to follow:** `pw_mac_webkit` in `plan.sh`, which picks one Mac archive per OS release from the same table;
`stub_uname` and `bs_as_mac` in `tests/lib/browser-set.bash` for the host seams.

**Test scenarios** (red first: run each new test against the unchanged `plan.sh` and see it fail before writing the
code; the two marked "regression" pass before and after):

- Regression: an os-release with `ID=ubuntu`, `VERSION_ID="24.04"` provisions `webkit-ubuntu-24.04.zip`, exactly as
  today.
- `VERSION_ID="26.04"` provisions `webkit-ubuntu-26.04.zip` into `webkit-2311`, and no other WebKit archive is fetched.
  Rows of the same test: `27.04` takes the 26.04 archive; `25.10` takes the 24.04 archive.
- A `webkit-2311` whose `.dotfiles-record` names the 24.04 archive, on a 26.04 host, is re-provisioned from the 26.04
  archive, and `--check` reports it before the deploy runs.
- Regression: a non-Ubuntu Linux os-release (`ID=debian`), or no file at `PW_OS_RELEASE`, takes the 24.04 archive.
- A pin without the 26.04 WebKit sha256 fails as `pin-incomplete` naming `webkit-ubuntu-26.04.zip`, beside the 24.04
  case at `tests/playwright-browsers-pin.bats:95`.
- The existing Mac cases (`bs_as_mac`, `tests/playwright-browsers-deploy.bats:359` to `:393`) pass unchanged; they are
  the regression contract for the widened filter.

**Verification:** on the server after the upgrade, `scripts/playwright-browsers-deploy.sh --check` reports `webkit-2311`
as `provenance-mismatch` until the deploy runs, the deploy prints `fetching webkit-ubuntu-26.04.zip for webkit-2311`,
and the check passes after it. A WebKit page opens through Playwright, and the full suite passes on CI.

### U2. Keep `/tmp` on disk

**Goal:** one command keeps `/tmp` on the root file system on 26.04, and a check without root says whether it is.

**Requirements:** R6, R9.

**Dependencies:** none.

**Files (U2's part of PR 1's Touches and Adds):**

- `scripts/tmp-on-disk-deploy.sh` (new, executable, `#!/usr/bin/env bash`)
- `tests/tmp-on-disk-deploy.bats` (new)
- `AGENTS.md`: a `### /tmp on disk (scripts/tmp-on-disk-deploy.sh)` subsection after "Kernel Settings", in the same
  shape
- `README.md`, in the paragraph listing the other system-level configs

**Approach:**

1. As root, write the mask, the link `/etc/systemd/system/tmp.mount` to `/dev/null` (what `systemctl mask` writes), and
   run `systemctl daemon-reload`. The link is the one way the script writes the mask, live and under `--dest`. A mask
   exists before the unit does, so on 24.04 it changes nothing (KTD6).
2. `--check` runs without root: exit 0 when the mask is in place and `/tmp` is not a tmpfs; on drift, print the command
   that fixes it and exit 1. When the mask is in place but `/tmp` is still a tmpfs, say a reboot is pending.
3. Exit codes and messages follow `sysctl-deploy.sh`: 0 on success, including on a non-Linux host with a `NOTE:`; 1 on
   drift, a pending reboot, or a failed pre-flight; 2 on a usage error, with the `usage:` line. Every failure goes to
   stderr as `FATAL: <what>` and is followed by the exact command that fixes it: `sudo <path>/tmp-on-disk-deploy.sh` for
   a missing mask, `sudo systemctl reboot` for a pending one, `sudo` itself when run without root.
4. `--dest DIR` writes the mask's link under `DIR` and skips the root check and the reload, and `--check --dest DIR`
   reads the link there. The suite drives the script through it, with a stub `findmnt` written once in `setup_file` and
   placed first on `PATH` (prepended, never replacing `PATH`, for the core-env guard) to report the file system type of
   `/tmp`, and `stub_uname` from `tests/lib/platform.bash` for the non-Linux case.

**Patterns to follow:** `scripts/sysctl-deploy.sh` for the `--check` and `--dest` shape and its error prefixes, and
`tests/sysctl-deploy.bats`.

**Test scenarios** (red first: the suite is written before the script, and every case is seen failing because the script
is missing):

- `--dest DIR` creates `DIR/tmp.mount` as a link to `/dev/null`; a second run changes nothing and exits 0.
- `--check` against a sandbox with the mask and a non-tmpfs `/tmp` exits 0.
- `--check` with no mask exits 1 and prints the `sudo` command.
- `--check` with the mask while `/tmp` reports `tmpfs` exits 1 and names the pending reboot.
- Run live without root, the script exits 1 before changing anything, and its last stderr line is the `sudo` command.
- An unknown flag exits 2 with the `usage:` line.
- With `stub_uname` answering `Darwin`, the script exits 0 with a `NOTE:` and writes nothing.

**Verification:** on the server after the reboot, `findmnt -n -o FSTYPE -T /tmp` prints `ext4` and
`scripts/tmp-on-disk-deploy.sh --check` exits 0.

### The runbook: no PR

U3 to U6 are Brett's, and their commands are in the [Runbook](#runbook). They change the host, not the repository.

### U3. Pre-flight, the day before

**Goal:** the server enters the window rebooted onto its newest 24.04 kernel, with one fallback kernel, a recorded
baseline, a fresh resolution rehearsal, and the GPU timers on.

**Requirements:** R3, R4, R7, R10, R12.

**Dependencies:** U1, U2 merged and pulled.

**Files:** none.

**Approach:** [Phase 1](#phase-1-the-day-before), steps 1.1 to 1.6. The reboot onto `6.8.0-151-generic` is already
pending (the server runs `6.8.0-146`), and doing it a day early proves a plain reboot brings every service back, so a
failure after the upgrade is the upgrade's. Purging `6.8.0-146` and the image-less `6.8.0-111` headers leaves DKMS one
24.04 kernel to rebuild for during the upgrade, as Procedure A.1 step 3 of the GPU runbook does for a driver change.
`scripts/host-jobs-enable.sh` turns on the two GPU timers, which are linked but not enabled on the server (measured
2026-12-06). The live USB is made and tested on the rehearsal reboot (Q2), and the GPU smoke list runs once on 24.04, so
its commands are proven before the window (KTD13).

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
`boot/grub/grub.cfg` (tar names the members of the `boot` and `boot/efi` arguments without `./`).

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

**Requirements:** R1 to R8, R12.

**Dependencies:** U5.

**Files:** none.

**Approach:** [Phase 3](#phase-3-verification), the GPU smoke list on 580 included, then
[Phase 5](#phase-5-after-the-window) once U8 is done. A result that matches the Phase 1 baseline, such as a unit that
already failed before, is not a regression.

**Test scenarios:** Test expectation: none -- Phase 3 is the test list.

**Verification:** Phase 3 passes, and the full suite passes on the upgraded server.

### U8. The 620 move

**Goal:** the server runs the 620 `-server` driver on kernel `7.0.0-48-generic`, every smoke line that passed on 580
passes on 620, and the `nvidia-lts-watch` timer is off.

**Requirements:** R3, R4, R12.

**Dependencies:** U6's Phase 3, the smoke list on 580 included.

**Files:** none.

**Approach:** [Phase 4](#phase-4-the-620-move): Procedure E of the GPU runbook with `B=620` (KTD2), then the smoke list
(KTD13).

**Test scenarios:** Test expectation: none -- operator procedure; the smoke list decides.

**Verification:** `nvidia-gpu-verify` passes at 620, and `diff smoke-580/summary.txt smoke-620/summary.txt` prints
nothing.

### PR 2: after the upgrade

Waits on: the window (U6, U8) having run, since every fact it writes is true only afterwards. PR 1 merges first, in
merge order only.

### U7. Docs to present truth on 26.04

**Goal:** the repo's docs describe the server as it runs on 26.04 and stay true for 24.04 hosts.

**Requirements:** R9.

**Dependencies:** U6.

**Files:**

- `docs/runbooks/headless-gpu-server-nvidia-driver.md`: the server's release in the title and canonical state, the
  kernel list, and the Debian version suffix in its examples; Procedure E's "noble-updates or noble-security" becomes
  the running release's `-updates` or `-security` pocket; and the canonical branch becomes 620.
- `AGENTS.md` and `README.md`, only where a sentence states this server's release.

**Approach:** edit only statements the upgrade made false; leave statements about 24.04 that stay true for the fleet.

**Test scenarios:** Test expectation: none -- prose only; the existing suites for `nvidia-lts-watch` and the docs gates
run unchanged.

**Verification:** `rg -n 'noble|24\.04'` over the changed files finds only statements still true on the fleet's 24.04
hosts.

### U9. Retire `nvidia-lts-watch`

**Goal:** the watch whose job ended when the server moved to 620 leaves the repo, as Procedure E of the GPU runbook
directs.

**Requirements:** R4, R9.

**Dependencies:** U8.

**Files:**

- Deleted: `stow/local/dot-local/bin/nvidia-lts-watch`, `stow/local/dot-config/systemd/user/nvidia-lts-watch.service`,
  `stow/local/dot-config/systemd/user/nvidia-lts-watch.timer`, `tests/nvidia-lts-watch.bats`
- `scripts/host-jobs-enable.sh` and `tests/host-scheduled-jobs.bats`: the timer's lines
- `docs/runbooks/headless-gpu-server-nvidia-driver.md`: Procedure E's paragraph on the watch
- `AGENTS.md` and `README.md`: the lines naming it

**Approach:** delete what Procedure E lists. Only the Linux server enables the timer (`scripts/host-jobs-enable.sh`), so
no other host changes (R9). After the merge, `scripts/stow-deploy --headless --only local` on the server drops the links
to the deleted files.

**Test scenarios:** Test expectation: none -- a removal; the suite going green with `tests/host-scheduled-jobs.bats`
updated is the check.

**Verification:** `rg -n nvidia-lts-watch` finds nothing outside `docs/plans/`, the suite passes, and
`find ~/.local/bin ~/.config/systemd/user -xtype l` on the server prints nothing.

---

## Runbook

### Conventions

- Run every step from a direct SSH login to the server (from the Mac: `ssh <server>`), inside `tmux new -s upgrade`.
  Never from a Rex tab or an agent slot (KTD7). Reattach after a drop with `tmux attach -t upgrade`.
- Lines starting `sudo` are Brett's. Unprefixed lines run as Brett's user and change nothing unless marked.
- `BK=/mnt/nas/backups/ubuntu-26-04` in every shell the steps use.
- Each step's expected result follows it. When the result differs, stop at that step.
- Phase 1 runs on Friday 2026-12-11, the level-0 backup that evening, and Phases 2 to 4 on Saturday 2026-12-12 (Q3).

### GPU smoke list

Run with `S` set to the stage: `noble` in Phase 1, `580` in Phase 3, `620` in Phase 4 (KTD13). Each check writes its
output to `<check>.log` and one line to `summary.txt`; a run takes a few minutes.

```bash
S=noble
D=~/upgrade-26-04/smoke-$S; mkdir -p $D && cd $D && : > summary.txt
ck() { local n=$1; shift; if "$@" > $n.log 2>&1; then echo "$n ok"; else echo "$n FAIL"; fi | tee -a summary.txt; }
FF=~/upgrade-26-04/ffmpeg/bin/ffmpeg
ck verify nvidia-gpu-verify
ck cuda "$(head -1 ~/.local/bin/mineru | cut -c3-)" -c 'import torch; x = torch.randn(8192, 8192, device="cuda"); y = x @ x; torch.cuda.synchronize(); print(torch.cuda.get_device_name(), float(y.abs().mean()))'
for c in h264 hevc; do
  ck nvenc-$c $FF -hide_banner -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 10 -c:v ${c}_nvenc -y $c.mp4
  ck nvdec-$c $FF -hide_banner -hwaccel cuda -hwaccel_output_format cuda -i $c.mp4 -f null -
done
ck vulkan sh -c 'vulkaninfo --summary | grep "deviceName *= NVIDIA"'
ck whisper sh -c 'whisper-cli -m ~/.cache/whisper.cpp/ggml-medium.en.bin -f "$(brew --prefix whisper-cpp)/share/whisper.cpp/jfk.wav" > whisper.out 2>&1 && grep "ggml_vulkan: 0 = NVIDIA" whisper.out && grep "fellow Americans" whisper.out'
ck ollama sh -c 'ollama run qwen3:1.7b "Reply with one word: ok" && ollama ps | grep "100% GPU"'
ck mineru env MINERU_DEVICE_MODE=cuda mineru -p ~/dev/pdf-eval-corpus/pdfs/chart-04.pdf -o $D/mineru-out
ck qmd ~/.local/bin/qmd-gpu-verify
ck personaplex ~/dev/personaplex/venv/bin/python -c 'import torch; assert torch.cuda.is_available(); print(torch.cuda.get_device_name())'
for n in $(<~/upgrade-26-04/baseline/docker-gpu.txt); do ck docker-$n sudo docker exec $n nvidia-smi -L; done
```

Expected: every line of `summary.txt` ends `ok`. A check that fails at `noble` is a command to fix before the window,
not a GPU fault; a `docker-<name>` line that fails there because the image has no `nvidia-smi` gets a check of that
container's own GPU work in its place. A `docker-*` line that fails at `580` while every other line passes is Docker's
24.04 build on 26.04 (see Risks), not the driver: Phase 4 goes ahead, and Phase 5.1 reruns it (provisional, E-D1). At a
later stage, `diff ~/upgrade-26-04/smoke-<earlier>/summary.txt summary.txt` prints nothing, and a `FAIL` line's
`<check>.log` holds the reason.

### Phase 0: prerequisites

0.1. PR 1 (U1, U2) is merged to `dev`, then pulled:

```bash
git -C ~/dotfiles pull --ff-only
```

0.2. The live USB (Q2). The image stays on the NAS, so the stick can be made again without a download. The newest 24.04
desktop image is 24.04.4 (checked 2026-12-07). Brett can reach the server's console (Q1).

```bash
I=/mnt/nas/backups/ubuntu-26-04/iso; mkdir -p $I && cd $I
U=https://releases.ubuntu.com/24.04
curl -fLO $U/ubuntu-24.04.4-desktop-amd64.iso -O $U/SHA256SUMS -O $U/SHA256SUMS.gpg
gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys 843938DF228D22F7B3742BC0D94AA3F0EFE21092
gpg --verify SHA256SUMS.gpg SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS
lsblk -d -o NAME,TRAN,SIZE,MODEL
sudo dd if=ubuntu-24.04.4-desktop-amd64.iso of=/dev/<stick> bs=4M conv=fsync status=progress
```

Expected: `gpg` reports a good signature from the Ubuntu CD Image Automatic Signing Key, and `sha256sum` prints `OK` for
the image. `<stick>` is the one `lsblk` line whose `TRAN` is `usb`; `dd` overwrites it. Step 1.3 boots it.

0.3. Agent work is wound down: `agent-slot list --output json` shows no slot mid-task that cannot be interrupted.

0.4. The smoke list's ffmpeg (KTD13), in user space:

```bash
F=ffmpeg-n8.1.4-4-g49be4137df-linux64-gpl-8.1.tar.xz
U=https://github.com/BtbN/FFmpeg-Builds/releases/download/autobuild-2026-12-06-12-40
mkdir -p ~/upgrade-26-04/ffmpeg && cd ~/upgrade-26-04
curl -fLO $U/$F -O $U/checksums.sha256
grep "  $F\$" checksums.sha256 | sha256sum -c -
tar -xf $F -C ffmpeg --strip-components=1
ffmpeg/bin/ffmpeg -hide_banner -encoders | grep -c _nvenc
```

Expected: `OK`, then a count above 0.

### Phase 1: the day before

Downtime: one reboot, about 5 minutes unreachable and 15 minutes until the slots are back.

1.1. Record the baseline on disk, never in `/tmp`, which every boot empties. The copy of `/etc/apt` is what Phase 5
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
sudo docker ps -q | xargs -r sudo docker inspect --format '{{.Name}} {{.HostConfig.Runtime}} {{json .HostConfig.DeviceRequests}} {{json .HostConfig.Devices}}' > docker-inspect.txt
grep -iE '^[^ ]+ .*(nvidia|gpu)' docker-inspect.txt | cut -d' ' -f1 | tr -d / > docker-gpu.txt
```

Expected: `gpu.txt` ends `all checks passed`. Measured 2026-12-06, the failed units were `nvidia-cdi-refresh.path`
(system) and `box-bisync.service` (user), and the GitHub key exchange was `sntrup761x25519-sha512@openssh.com`.

Then run the [GPU smoke list](#gpu-smoke-list) with `S=noble`.

1.2. Turn on the GPU timers, linked but not enabled on the server:

```bash
bash ~/dotfiles/scripts/host-jobs-enable.sh
systemctl --user list-timers nvidia-gpu-verify.timer nvidia-lts-watch.timer
```

Expected: both timers list a next run, after midnight. Neither runs now: the server has no stamp file for either timer
(measured 2026-12-07), and a `Persistent=true` timer with no stamp waits for its first `OnCalendar` slot. The watch's
first run, overnight, fails with "NVIDIA 620-server-open 620.70.06-0ubuntu0.24.04.1 is in noble-updates": the watch
working, not a fault. The Phase 2 reboot clears that failed state, and Phase 4.4 retires the timer.

1.3. Reboot rehearsal onto `6.8.0-151-generic`, with the live USB tested on the way (Q2). The `/tmp` mask is deployed
first: on 24.04 it changes nothing (KTD6), and this reboot proves the server boots with it in place. Stopping the Rex
server lets it save the tab layout, which a shutdown's five-second limit does not:

```bash
sudo ~/dotfiles/scripts/tmp-on-disk-deploy.sh       # KTD6
systemctl --user stop rex-server.service
sudo systemctl reboot
```

At the console, pick the stick from the firmware's one-time boot menu. In the live session, join the WiFi and open a
terminal. `<nas>` is the host in the `What=` line of `config/systemd/system/mnt-nas.mount`, and `mount` asks for the
password of the `Pool - BigDaddy` item in 1Password:

```bash
sudo apt-get update && sudo apt-get install -y cifs-utils zstd
sudo mkdir -p /mnt/nas && sudo mount -t cifs -o username=bigdaddy,vers=3.1.1 //<nas>/bigdaddy_data /mnt/nas
ls /mnt/nas/backups/ubuntu-26-04/iso
sudo reboot
```

Expected: the listing shows the image, and with the stick out the server boots from disk. Then `uname -r` prints
`6.8.0-151-generic`, `nvidia-gpu-verify` passes, and these match the baseline in `~/upgrade-26-04/baseline`:
`systemctl --failed --no-legend` and `systemctl --user --failed --no-legend` against `failed-system.txt` and
`failed-user.txt`, `tailscale serve status` against `tailscale-serve.txt`, the `is-active` lines of V5, and
`ls /mnt/nas`. `~/dotfiles/scripts/tmp-on-disk-deploy.sh --check` exits 0. The rest of Phase 3 checks 26.04 and does not
apply yet. Resume any slot with `agent-slot resume`.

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

1.6. Level-0 backup, online, about three hours, on the evening of Friday 2026-12-11 (KTD5):

```bash
BK=/mnt/nas/backups/ubuntu-26-04; mkdir -p $BK
sudo tar --create --file=- --listed-incremental=/var/backups/ubuntu-26-04-level0.snar \
  --one-file-system --numeric-owner --acls --xattrs --sparse --anchored \
  --exclude='./tmp/*' --exclude='./var/tmp/*' --exclude='./swap.img' --exclude="./${HOME#/}/.cache/*" \
  -C / . boot boot/efi | zstd -T0 -3 > $BK/level0.tar.zst
sudo cp /var/backups/ubuntu-26-04-level0.snar $BK/
zstd -t $BK/level0.tar.zst && zstd -dc $BK/level0.tar.zst | tar -tf - | grep -cE '^(\./etc/ssh/sshd_config|boot/grub/grub\.cfg)$'
```

Expected: `zstd -t` reports OK and the count is 2. tar names what it finds under `.` with a leading `./` and the members
of the `boot` and `boot/efi` arguments without one (tested on a mount point, 2026-12-07), hence the pattern. The
read-back reads the archive again over WiFi, about two more hours [estimated]; start it overnight. Quote every pattern:
unquoted, zsh expands `./tmp/*` itself.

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

2.3. Upgrade, 60 to 90 minutes. First open a second tmux window (`C-Space c`) with `sudo -i`, and leave it open until
the reboot: the upgrade replaces `sudo` with sudo-rs partway through (KTD11), and the root shell keeps root at hand for
G3 and the fix-ups if the new `sudo` refuses. That shell's `~` is `/root`, so a command run there drops `sudo` and
spells the checkout's path through the invoking user's home: `D=$(getent passwd "$SUDO_USER" | cut -d: -f6)/dotfiles`,
then `$D/scripts/sshd-locale-deploy.sh`. `C-Space n` switches windows. Then, in the first window:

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
sudo dpkg --audit                                   # prints nothing; else R4
/usr/sbin/dkms status nvidia                        # installed for 7.0.0-48-generic and 6.8.0-151-generic; else R1
ls /boot/vmlinuz-7.0.* /boot/initrd.img-7.0.*       # both present; else R4
sudo netplan generate                               # exits 0; else R3
sudo sshd -t                                        # exits 0; else R2
```

2.5. Fix-ups before the reboot:

```bash
sudo ~/dotfiles/scripts/sshd-locale-deploy.sh       # KTD4: AcceptEnv COLORTERM NO_COLOR
~/dotfiles/scripts/tmp-on-disk-deploy.sh --check    # KTD6: exits 0, step 1.3's mask still in place
```

A `--check` that exits 1 names the missing mask and the `sudo` command that deploys it; run that command before the
reboot.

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
- V3. GPU on 580 (R3, R12):
  - `nvidia-gpu-verify` passes every check. Expect `0ubuntu0.26.04.1` versions and DKMS builds for `7.0.0-48-generic`
    and `6.8.0-151-generic`.
  - `~/dotfiles/scripts/nvidia-deploy.sh --check` reports the guard deployed.
  - The [GPU smoke list](#gpu-smoke-list) with `S=580`, and `diff ~/upgrade-26-04/smoke-noble/summary.txt summary.txt`
    prints nothing.
  - `nvidia-lts-watch` exits 1 naming `620.70.06-0ubuntu0.26.04.1`, as it did on 24.04, until Phase 4 retires it.
  - `systemctl --user list-timers nvidia-gpu-verify.timer` lists a next run.
- V4. System config (R5, R6):
  - `systemctl is-active apparmor-playwright.service` prints `active`, and `sudo aa-status | grep playwright` lists both
    profiles.
  - `~/dotfiles/scripts/sysctl-deploy.sh --check` exits 0.
  - `findmnt -n -o FSTYPE -T /tmp` prints `ext4`, and `~/dotfiles/scripts/tmp-on-disk-deploy.sh --check` exits 0.
    Without `-T`, `findmnt` prints nothing and exits 1 whenever `/tmp` is not a mount point of its own.
  - `ls /mnt/nas` lists the share.
  - `systemctl is-active tailscaled tailscale-serve-setup.service rex-login-server.service` prints `active` three times,
    and `tailscale serve status` lists the Services the baseline had.
- V5. Services (R7):
  - `systemctl --failed` and `systemctl --user --failed` list nothing beyond the baseline.
  - `systemctl --user is-active rex-server.service qmd-serve.service caddy.service codex-proxy.service obsidian.service`
    and `systemctl is-active ollama.service` print `active`. Obsidian's Electron runs under the AppArmor profile whose
    conffile the upgrade replaces (KTD12); if it is not active, read `journalctl -k --grep apparmor` first.
  - Docker's containers are checked in Phase 5.1, after Docker's own `resolute` build is installed.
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
  - `~/dotfiles/scripts/playwright-browsers-deploy.sh --check` reports `webkit-2311` as `provenance-mismatch`; run the
    deploy, which prints `fetching webkit-ubuntu-26.04.zip for webkit-2311`, and the check passes.
  - WebKit's libraries resolve. A missing one, such as `libicu74`, shows only at launch. With the library path the
    bundle's own `MiniBrowser` wrapper sets, this prints nothing (run 2026-12-10 on 24.04, empty):

    ```bash
    for d in "$PLAYWRIGHT_BROWSERS_PATH"/webkit-2311/minibrowser-*; do
      LD_LIBRARY_PATH="$d/lib:$d/sys/lib" ldd "$d/bin/MiniBrowser"
    done | grep 'not found'
    ```

  - A Chromium launch through `browse` keeps its sandbox.
- V7. The repo on 26.04 (R9): from `~/dotfiles`, `scripts/run-tests --all` passes, run in the background, and
  `scripts/run-tests --perf-only` passes.

### Phase 4: the 620 move

Downtime: about 45 minutes more for the GPU services, with one reboot. Start only once Phase 3 has passed, the smoke
list included (KTD2). The steps are Procedure E of the GPU runbook with `B=620`.

4.1. Check the candidate and simulate:

```bash
B=620
P="nvidia-headless-$B-server-open libnvidia-gl-$B-server libnvidia-encode-$B-server libnvidia-decode-$B-server nvidia-utils-$B-server"
apt-cache policy nvidia-headless-$B-server-open | grep -E 'Candidate|resolute'
apt-get install -s ${=P} | grep -E '^(Inst|Remv)|upgraded'
```

Expected: the candidate is `620.70.06-0ubuntu0.26.04.1` or a later 620 from `resolute-updates` or `resolute-security`;
`Remv` names only 580 `-server` packages, and no package without `-server` appears under `Inst`. Anything else: stop,
and the server stays on 580.

4.2. Install without restarting services, then confirm DKMS built 620 for both kernels:

```bash
sudo NEEDRESTART_MODE=l apt-get install -y ${=P}
/usr/sbin/dkms status nvidia
nvidia-gpu-verify
```

Expected: DKMS lists 620 `installed` for `7.0.0-48-generic` and `6.8.0-151-generic`. `nvidia-gpu-verify` reports the
pending reboot; run any `next:` line it prints for a 580 package left behind (GPU runbook A.5). A failed build: R6.

4.3. Reboot onto 620, rebuild qmd's bindings, and run the smoke list again:

```bash
sudo systemctl reboot
nvidia-gpu-verify
~/dotfiles/scripts/qmd-llama-rebuild.sh && systemctl --user restart qmd-serve.service
```

Then the [GPU smoke list](#gpu-smoke-list) with `S=620`, and `diff ~/upgrade-26-04/smoke-580/summary.txt summary.txt`
prints nothing. A difference: R6.

4.4. Retire the watch's timer, and confirm the guard still refuses the non-server build of the new branch:

```bash
systemctl --user disable --now nvidia-lts-watch.timer
systemctl --user reset-failed nvidia-lts-watch.service
apt-cache policy libnvidia-encode-620 | grep Candidate
```

Expected: `Candidate: (none)`. U9 removes the watch from the repo in PR 2.

### Phase 5: after the window

5.1. Re-enable the third-party sources from the Phase 1 copy (KTD9). Copying a baseline file back undoes both of the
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
for n in $(<~/upgrade-26-04/baseline/docker-gpu.txt); do sudo docker exec $n nvidia-smi -L; done   # each lists the GPU
```

`~/upgrade-26-04/after/` keeps the upgrader's leftovers, the disabled CUDA list among them, for the CUDA follow-up.

5.2. Start the stopped timers if a unit did not start at boot (`systemctl --user start <unit>.timer`), and resume slots.

5.3. Open PR 2 (U7, U9). After a week on 26.04, run the follow-ups under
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
- R5 Full restore, about four to five hours. Boot the live USB, join the WiFi, install `cifs-utils` and `zstd` and mount
  the share as step 1.3 does, and open a root shell (`sudo -i`), then:

```bash
vgchange -ay ubuntu-vg
mkfs.ext4 -F /dev/ubuntu-vg/ubuntu-lv && mkdir -p /mnt/t && mount /dev/ubuntu-vg/ubuntu-lv /mnt/t
mkfs.ext4 -F -U <uuid of /boot from the backup's /etc/fstab> /dev/nvme0n1p2
mkdir -p /mnt/t/boot && mount /dev/nvme0n1p2 /mnt/t/boot && mkdir -p /mnt/t/boot/efi && mount /dev/nvme0n1p1 /mnt/t/boot/efi
zstd -dc /mnt/nas/backups/ubuntu-26-04/level0.tar.zst | tar --listed-incremental=/dev/null -xpf - --numeric-owner --acls --xattrs --xattrs-include='*' -C /mnt/t
zstd -dc /mnt/nas/backups/ubuntu-26-04/level1.tar.zst | tar --listed-incremental=/dev/null -xpf - --numeric-owner --acls --xattrs --xattrs-include='*' -C /mnt/t
for d in dev proc sys run; do mount --rbind /$d /mnt/t/$d; done
chroot /mnt/t sh -c 'grub-install /dev/nvme0n1 && update-grub && update-initramfs -u -k all'
chroot /mnt/t /usr/sbin/getcap /usr/bin/ping /usr/lib/snapd/snap-confine
```

Expected: `getcap` prints `cap_net_raw=ep` for `ping` and a capability set for `snap-confine`. Without
`--xattrs-include='*'`, tar restores only `user.*` extended attributes, and these file capabilities would be lost
without an error (eng review, A3).

`/etc/fstab` names the root LV by its LVM UUID, which `mkfs` does not change, and `/boot` by its file-system UUID, which
`mkfs -U` restores. The EFI partition is extracted over in place, not reformatted.

- R6 The 620 move. A step of Phase 4 fails, or a smoke line that passed on 580 fails on 620: run Phase 4.1 to 4.3 with
  `B=580`, whose packages stay in `resolute-updates` at `580.196.07-0ubuntu0.26.04.1`; their expectations then read with
  the branches swapped. Run the smoke list with `S=580-back` and compare it with `smoke-580`. If DKMS cannot build 580
  either, install the prebuilt 580 module as in R1. The release upgrade stands either way.

### Downtime

| Phase                                       | Wall clock           | Unreachable             | Services down                             |
| ------------------------------------------- | -------------------- | ----------------------- | ----------------------------------------- |
| Phase 1, reboot rehearsal and live USB test | 30 min               | about 20 min            | slots and Rex, 30 min                     |
| Phase 1, level-0 backup                     | about 3 h, overnight | none                    | none                                      |
| Phase 2 and 3, the window                   | about 2.5 h          | about 5 min, the reboot | slots, Rex, qmd, ollama: the whole window |
| Phase 4, the 620 move                       | about 45 min         | about 5 min, the reboot | ollama, qmd, and the other GPU consumers  |
| R5 full restore, if needed                  | 4 to 5 h             | throughout              | everything                                |

---

## Verification Contract

| Gate                   | Command                                                                            | Where              |
| ---------------------- | ---------------------------------------------------------------------------------- | ------------------ |
| PR 1 suites            | `scripts/run-tests tests/playwright-browsers-*.bats tests/tmp-on-disk-deploy.bats` | slot, `pre-commit` |
| Full mirror            | `pre-push` (ShellCheck, actionlint, bats, core-env guard)                          | slot               |
| CI                     | the `shellcheck` and `bats` jobs, on `ubuntu-latest`, which is the 26.04 image     | PR 1, PR 2         |
| Host before the window | Phase 1 gates                                                                      | server, Brett      |
| Host after the window  | Phase 3, V1 to V7, and Phase 4 with the smoke list at `S=620`                      | server, Brett      |

## Definition of Done

- PR 1 is merged to `dev` with green CI, and `~/dotfiles` holds it.
- The level-0 and level-1 archives are on the NAS and pass `zstd -t`.
- The server runs 26.04.1 and Phase 3 passes, with every remaining failure present in the Phase 1 baseline.
- `ssh -v -T git@github.com` from the server negotiates `mlkem768x25519-sha256`.
- The third-party sources are re-enabled, and nothing they hold was removed.
- The server runs 620, `smoke-620/summary.txt` matches `smoke-580/summary.txt`, and the `nvidia-lts-watch` timer is
  disabled.
- PR 2 is open with U7 and U9.
- `~/upgrade-26-04/aptsim` is deleted; the baseline and the backups are kept until the follow-ups are done.

## Decisions by Brett

Answered 2026-12-07 through the coordinating session.

- Q1. Console: Brett can reach the server's screen and keyboard, so a failed boot falls back at the console (R1, R3),
  and the remote GRUB fallback stays under "Considered and not built".
- Q2. Live USB: one is made before the window, tested reaching the NAS over WiFi, and its image kept on the NAS (Phase
  0.2, step 1.3).
- Q3. Window: Saturday 2026-12-12, with Phase 1 and the level-0 backup on Friday 2026-12-11; PR 1 is merged and pulled
  before then.
- Q4. NVIDIA: the move to 620 runs in the same window, after the release upgrade has passed its checks on 580, with the
  GPU smoke list before and after (KTD2, KTD13, Phase 4). The prebuilt 580 module stays the rollback for a failed build.
- Q5. `nvidia-lts-watch` (2026-12-07): removed after the move. Phase 4.4 disables its timer, and U9 deletes it in PR 2.
- From the coordinating session's note of 2026-12-07: Brett runs `docker ps` himself, and every container that uses the
  GPU joins the smoke list (step 1.1 lists them; KTD13).

## Appendix: Developer Experience Review (plan-devex-review, 2026-12-07)

DX POLISH, one round. The slot runs unattended, so each review question was answered from evidence on the server and in
the repo, and recorded here; Brett's own answers (Q1 to Q4) came through the coordinating session.

### Developer persona

```text
TARGET DEVELOPER PERSONA
========================
Who:       Brett, the operator, at a terminal on the Linux server over SSH, in tmux; second reader, the agent that
           builds PR 1 (U1, U2) without root
Context:   one Friday of preparation and one Saturday window, with the GPU services and the agent slots down
Tolerance: stops at the first step whose result differs from the plan; will not improvise root commands mid-window
Expects:   copy-paste commands for zsh, the expected output beside each, and the way back for every failure
```

### Developer perspective

I open the plan on Friday morning and jump to the Runbook. Phase 0 tells me to merge PR 1, make the live USB, and fetch
an ffmpeg I did not know I needed; each has a command and an `Expected:` line, so I can tell whether it worked. The
baseline in 1.1 runs in a minute, and the smoke list at `S=noble` shows me every GPU path passing before anything
changes. On the rehearsal reboot I boot the stick, mount the NAS, and see the image listed, so I trust R5 if it comes to
that. Saturday, the upgrader's prompts match the answer table. Before the reboot, G3 tells me which rollback entry each
failed line leads to. After it, the smoke list on 580 diffs clean against Friday's, and only then do I start the 620
move, whose own smoke run diffs against 580. What would still slow me down: the window is long (about four hours of
downtime for the GPU services), and nothing makes that shorter.

### Competitive DX benchmark

| Tool                                          | Start to result                                  | Time and evidence     | DX choice                                    | Source                                                                                               |
| --------------------------------------------- | ------------------------------------------------ | --------------------- | -------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| Ubuntu's release-upgrade guide                | backup to upgraded server                        | not stated [reported] | one command, prompts answered live           | [Ubuntu upgrade docs](https://documentation.ubuntu.com/server/how-to/software/upgrade-your-release/) |
| This plan's earlier GPU runbook (Procedure E) | branch change to verified driver                 | ~30 min [estimated]   | simulate, install, reboot, one check command | `docs/runbooks/headless-gpu-server-nvidia-driver.md`                                                 |
| This runbook                                  | opening the runbook to a verified 24.04 baseline | ~20 min [estimated]   | every step paired with its expected result   | this plan                                                                                            |

The comparison is of DX choices, not times: Ubuntu's guide states no duration, and neither number here is measured.

### Magical moment

`ssh -v -T git@github.com 2>&1 | grep 'kex: algorithm'` printing `mlkem768x25519-sha256` (V2): the objective, visible in
one line. The vehicle is the existing V2 check; nothing new is built for it.

### Developer journey

| Stage       | Developer does                                   | Friction points                                               | Status |
| ----------- | ------------------------------------------------ | ------------------------------------------------------------- | ------ |
| Discover    | opens the plan, jumps to the Runbook             | none                                                          | ok     |
| Install     | Phase 0: PR 1 pulled, live USB, ffmpeg           | no live USB step, no NVENC-capable ffmpeg on the host         | fixed  |
| Hello world | 1.1 baseline and the smoke list at `S=noble`     | no GPU smoke list to prove the paths before the window        | fixed  |
| Real usage  | Phases 2 to 4                                    | 1.3 pointed at 26.04-only checks; the sudo swap mid-window    | fixed  |
| Debug       | G3, Phase 3, rollback R1 to R6                   | G3 lines did not name their rollback; R5 had no mount command | fixed  |
| Upgrade     | Phase 5 restores sources; PR 2 retires the watch | none                                                          | ok     |

### First-time developer confusion report

```text
FIRST-TIME DEVELOPER REPORT
============================
Persona: Brett, operator at the Linux server
Attempting: the Phase 1 rehearsal and the window

CONFUSION LOG:
T+0:00  1.3 says "V4 to V6 match the baseline". V4 wants /tmp on ext4 with the mask, V6 wants glibc 2.43 and
        sudo-rs: none can hold on 24.04. [fixed: 1.3 names the checks that apply]
T+0:20  R5 says "mount the NAS share" from a live USB that has no mount unit and maybe no cifs-utils.
        [fixed: 1.3 and R5 give the install and mount commands, tested on the rehearsal reboot]
T+3:10  G3's `dkms status` lacks 7.0. "Stop at that step", but stop and do what? [fixed: each G3 line names R1 to R4]
T+3:15  `sudo` is now sudo-rs, swapped in mid-upgrade. If it refuses, G3 and the fix-ups have no root.
        [fixed: a root shell held open in a second tmux window from 2.3 to the reboot]
T+4:00  "NVENC through ffmpeg": Homebrew's ffmpeg has 0 nvenc encoders. [fixed: a checksummed BtbN 8.1 build in 0.4]
```

### Decision ledger

| #  | Source and evidence                                                               | Was                                | Now                                                                        | Approval                      |
| -- | --------------------------------------------------------------------------------- | ---------------------------------- | -------------------------------------------------------------------------- | ----------------------------- |
| D1 | plan content: a runbook plus two scripts                                          | none                               | product type: CLI and docs                                                 | evidence, unattended          |
| D2 | brief: "Every sudo step is Brett's, written as a runbook"                         | none                               | persona: the operator; the PR 1 agent second                               | evidence, unattended          |
| D3 | brief fixes scope; a reviewer suggestion goes under Not in scope                  | none                               | mode: DX POLISH                                                            | evidence, unattended          |
| D4 | a release upgrade has no two-minute path                                          | none                               | clock: runbook opened to verified baseline; target: current trajectory     | evidence, unattended          |
| D5 | V2 already prints the objective                                                   | V2                                 | magical moment: V2, unchanged                                              | evidence, unattended          |
| F1 | V4's `/tmp` line and V6's glibc, sudo-rs, and WebKit lines only hold on 26.04     | 1.3: "V4 to V6 match the baseline" | 1.3 names the baseline checks that apply on 24.04                          | factual correction            |
| F2 | stop conditions without a next step                                               | G3 lines: expected result only     | each G3 line names its rollback entry                                      | routine, rollback in brief    |
| F3 | `sudo` becomes sudo-rs during 2.3 (KTD11); `/etc/sudoers.d` holds only its README | none                               | a `sudo -i` shell in a second tmux window (`C-Space c`) until the reboot   | routine, rollback in brief    |
| F4 | `/mnt/nas` is CIFS, `sec=none` (measured); the live session has no mount unit     | R5: "mount the NAS share"          | install and mount commands, tested in 1.3                                  | routine, Q2 asks for the test |
| F5 | `sysctl-deploy.sh` exits 0, 1, 2 with `FATAL:`/`NOTE:` lines                      | U2: drift exit 1 only              | U2 states the full exit and message contract, with two more test scenarios | routine, error contract       |
| F6 | Playwright falls back to the 24.04 build                                          | U1: other hosts take 24.04         | a missing os-release is named and tested                                   | routine                       |
| F7 | workflows run `ubuntu-latest`, the 26.04 image (solutions doc)                    | "`ubuntu-26.04` runners"           | "`ubuntu-latest`, which is the 26.04 image"                                | factual correction            |
| F8 | the whisper smoke's one alternation grep passes on either line                    | one alternation grep               | two greps, Vulkan device and transcript both required                      | correctness fix               |
| B1 | Brett, Q1 to Q4 (2026-12-07)                                                      | open questions                     | Decisions by Brett; Phase 4; smoke list (KTD13); live USB steps            | Brett                         |

### Passes

| Pass              | Before | After | Evidence and change                                                                                      |
| ----------------- | ------ | ----- | -------------------------------------------------------------------------------------------------------- |
| 1 Getting started | 6      | 8     | Phase 0 gains the live USB and ffmpeg steps; the smoke list at `S=noble` proves the GPU paths on day one |
| 2 CLI design      | 7      | 8     | `tmp-on-disk-deploy.sh` mirrors `sysctl-deploy.sh` (`--check`, `--dest`); no new flags                   |
| 3 Error messages  | 5      | 8     | G3 lines name their rollback; U2's exit and message contract; every smoke `FAIL` keeps a `<check>.log`   |
| 4 Documentation   | 7      | 8     | each step keeps an `Expected:` line; 1.3 and R5 gain the commands they lacked                            |
| 5 Upgrade path    | 7      | 8     | staged 580 then 620 with a diffable smoke at each stage; R6 for the branch                               |
| 6 Dev environment | 7      | 8     | U1 and U2 test through seams (os-release path, `--dest`, `stub_uname`); CI wording corrected             |
| 7 Community       | 3      | 3     | a private operator runbook; nothing in scope to add                                                      |
| 8 DX measurement  | 5      | 7     | `summary.txt` per stage turns each comparison into one `diff`; the upgrader's logs time the phases       |

### Error path matrix (agent-ready-v1)

```text
Path                                   | Class      | what | fix  | recovery | code | context | trace | redaction | channel | Cap
tmp-on-disk-deploy --check, no mask    | drift      | pass | pass | pass     | pass | pass    | N/A   | pass      | pass    | -
tmp-on-disk-deploy, run without root   | pre-flight | pass | pass | pass     | pass | N/A     | N/A   | pass      | pass    | -
playwright pin missing the 26.04 hash  | validation | pass | pass | N/A      | pass | pass    | N/A   | pass      | pass    | -
do-release-upgrade stops partway       | unexpected | pass | pass | pass     | N/A  | pass    | pass  | pass      | pass    | -
```

`code` for the two script paths is the exit status with a `FATAL:` line, as in `sysctl-deploy.sh`; the pin path keeps
its existing `pin-incomplete` reason. The upgrader's trace is `/var/log/dist-upgrade/`, which R4 names. Fixed in this
review: before, G3 named no recovery for a failed line (CAP6:G3:recovery) and U2 named no exit contract
(CAP6:tmp-on-disk-deploy:code).

### Outside voice

Disabled by configuration (`codex_reviews` is `disabled`), so this review is native only; the disabled state is logged.

### NOT in scope

- A JSON mode for `tmp-on-disk-deploy.sh`: no caller branches on its failures; `sysctl-deploy.sh` has none either.
- A timing log for each phase: `/var/log/dist-upgrade/` and the backup files' times give the durations the fleet runbook
  will want.
- Shortening the window: the 620 move runs in it by Brett's choice (Q4).

### What already exists

- `scripts/sysctl-deploy.sh` and its suite: the shape for U2.
- `pw_mac_webkit` in `scripts/playwright-browsers/lib/plan.sh`: the per-release WebKit choice U1 extends to Linux.
- Procedure E of the GPU runbook: Phase 4 runs it unchanged, with `B=620`, and R6 with `B=580`.
- `nvidia-gpu-verify`, `qmd-gpu-verify`, and `qmd-llama-rebuild.sh`: the smoke list calls them rather than repeating
  their checks.

### TODOS.md updates

None. The repo keeps no tracked TODO file, and the follow-ups live under "Deferred to Follow-Up Work".

### DX implementation checklist

```text
DX IMPLEMENTATION CHECKLIST
============================
[x] Time to a verified baseline about 20 min (current trajectory, D4)
[x] Every step has one copy-paste block for zsh
[x] Every step states its expected result
[x] Magical moment delivered via V2
[x] Every new error path meets the agent-ready error contract (Pass 3)
[x] Script flags match sysctl-deploy.sh
[x] Works in CI without special configuration (seams, not the runner's /etc/os-release)
[x] Upgrade path: staged, diffable, with rollback per failure class
[ ] Not applicable: free tier, community channel, search, changelog, TypeScript types
```

### Implementation tasks (DX review)

- [ ] **U26-T1 (P1, human: ~1h / CC: ~10min)** — `tmp-on-disk-deploy.sh` — exit and message contract from
  `sysctl-deploy.sh`
  - Surfaced by: Pass 3, F5.
  - Files: `scripts/tmp-on-disk-deploy.sh`, `tests/tmp-on-disk-deploy.bats`
  - Verify: `scripts/run-tests tests/tmp-on-disk-deploy.bats`
- [ ] **U26-T2 (P2, human: ~30min / CC: ~5min)** — Playwright browser set — a missing os-release takes the 24.04 archive
  - Surfaced by: Pass 6, F6.
  - Files: `scripts/playwright-browsers/lib/plan.sh`, `tests/playwright-browsers-deploy.bats`
  - Verify: `scripts/run-tests tests/playwright-browsers-deploy.bats`

The tasks listed earlier on `dev` belong to other plans and are carried forward unchanged.

### Unresolved decisions

None.

## DX Review Scorecard

```text
+====================================================================+
|              DX PLAN REVIEW — SCORECARD                            |
+====================================================================+
| Dimension            | Score  | Prior  | Trend  |
|----------------------|--------|--------|--------|
| Getting Started      |  8/10  |  6/10  |   ↑    |
| API/CLI/SDK          |  8/10  |  7/10  |   ↑    |
| Error Messages       |  8/10  |  5/10  |   ↑    |
| Documentation        |  8/10  |  7/10  |   ↑    |
| Upgrade Path         |  8/10  |  7/10  |   ↑    |
| Dev Environment      |  8/10  |  7/10  |   ↑    |
| Community            |  3/10  |  3/10  |   =    |
| DX Measurement       |  7/10  |  5/10  |   ↑    |
+--------------------------------------------------------------------+
| TTHW                 | ~20 min to a verified baseline [estimated]  |
| Competitive Rank     | current trajectory (D4)                     |
| Magical Moment       | designed via V2                             |
| Product Type         | CLI and docs                                |
| Mode                 | POLISH                                      |
| Overall DX           |  8/10  |  6/10  |   ↑    |
+====================================================================+
| DX PRINCIPLE COVERAGE                                              |
| Zero Friction                | covered                             |
| Learn by Doing               | covered (smoke list on 24.04 first) |
| Fight Uncertainty            | covered (G3 and R1 to R6)           |
| Opinionated + Escape Hatches | covered (root shell, R6)            |
| Code in Context              | covered                             |
| Magical Moments              | covered (V2)                        |
| Agents Are Users             | covered (U2 contract, seams)        |
+====================================================================+
```

Community stays at 3: a private operator runbook has no community surface, and none is in scope. Every other dimension
is at 7 or above.

Unresolved decisions: none.

## Appendix: Engineering Review (plan-eng-review, 2026-12-07)

FULL_REVIEW, one round. The slot runs unattended, so each question was answered from evidence on the server and in the
repo. Choices that are more than a correction are marked provisional (pending Brett) and went to the coordinating
session, as it asked on 2026-12-07; corrections are applied.

### Scope Challenge

- What exists: Procedure E of the GPU runbook, `nvidia-gpu-verify`, `qmd-gpu-verify`, `qmd-llama-rebuild.sh`,
  `sysctl-deploy.sh` and its suite, `pw_mac_webkit`. The plan reuses each; nothing is rebuilt.
- Minimum change: PR 1 is two units the window needs (WebKit for `libicu78`, `/tmp` on disk); PR 2 is docs and a
  retirement that are true only afterwards. Nothing defers cleanly without breaking a requirement.
- Complexity gate: PR 1 touches nine files and adds two, so the structure question applied
  (`plan-eng-review-structure`). Auto-decided, Original arrangement, provisional (E-D2): one PR for U1 and U2. Splitting
  them adds a PR, a review round, and a CI run without removing a file, and no smaller arrangement keeps the tests and
  the docs AGENTS.md requires for a system-level deploy script. Scope record: feature answers none; structure: A
  (Original arrangement, E-D2); accepted scope: U1, U2, and the runbook as written; pending remedies: none.
- Search: both patterns are tools' own documented mechanisms, `systemctl mask` (U2 writes the same link) and GNU tar's
  `--listed-incremental` [Layer 1]. Each was checked against the tool itself rather than the web: tar on a real mount
  point, and the mask against `systemctl` behaviour in KTD6.
- TODOS: the repo keeps no tracked TODO file; follow-ups stay under "Deferred to Follow-Up Work".
- Distribution: no new artifact; the scripts ship by `git pull` like every other.
- Result: scope accepted as-is.

### Reality rows

Premise table (`unverified=2`):

| Premise                                                        | Receipt                                                                                  | Verdict    |
| -------------------------------------------------------------- | ---------------------------------------------------------------------------------------- | ---------- |
| gcc-13 stays through the upgrade, so DKMS still builds for 6.8 | rehearsal log: `Inst gcc-13 [13.3.0-6ubuntu2~24.04.1] (13.4.0-10ubuntu1 …)`              | verified   |
| The guard refuses `libnvidia-encode-620`                       | `apt-cache policy libnvidia-encode-620`: `Candidate: (none)`, 2026-12-07                 | verified   |
| 620 `-server` is a candidate today                             | `nvidia-headless-620-server-open` candidate `620.70.06-0ubuntu0.24.04.1`                 | verified   |
| Docker and ollama start at boot                                | `systemctl is-enabled docker.service docker.socket ollama.service`: enabled ×3           | verified   |
| Level 0's check counts 2 on a good archive                     | tar test, 2026-12-07: `boot` members are `boot/…`, not `./boot/…`                        | false (A2) |
| Two-level restore across a mount point replays correctly       | tar test on `/run/user/1000` (own tmpfs): L0 then L1 keeps, changes, adds                | verified   |
| Extraction restores `security.capability` without an include   | GNU tar's extract default is `user.*` only; not run, setting it needs root               | unverified |
| A new `Persistent=true` timer fires at enable                  | no stamp files under `~/.local/share/systemd/timers/`; systemd schedules from activation | unverified |
| `/mnt/t` exists in the live session                            | R5 never creates it                                                                      | false (A4) |
| Phase 4.1's package set is Procedure E's                       | `docs/runbooks/headless-gpu-server-nvidia-driver.md:420`                                 | verified   |
| `host-jobs-enable.sh` enables both GPU timers and `rex-server` | `scripts/host-jobs-enable.sh` `TIMERS` and `SERVICES`                                    | verified   |
| `pin.sh` needs no change for a new Linux row                   | `scripts/playwright-browsers/lib/plan.sh:26` (`PW_REQUIRED` takes every non-Mac row)     | verified   |
| Both Linux WebKit rows pass today's filter                     | `scripts/playwright-browsers/lib/plan.sh:86` filters `webkit-mac-*` only                 | verified   |
| The Mac WebKit choice has regression tests                     | `tests/playwright-browsers-deploy.bats:359` to `:393`                                    | verified   |
| `ping` and `snap-confine` carry file capabilities              | `getcap`: `cap_net_raw=ep`; `snap-confine` a ten-capability set                          | verified   |

```text
REALITY: premise-table finding 15 premises, 2 false (A2, A4), unverified=2 docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:793
REALITY: already-done pass origin/dev since 2026-12-05 touches no named file but #545 (gh wrapper); no tmp.mount or webkit-ubuntu-26 work git:874828c
REALITY: surface-check pass agent-slot doctor/resume/list, run-tests --perf-only, nvidia-deploy.sh --check, qmd-llama-rebuild.sh, qmd-gpu-verify exist scripts/run-tests:12
REALITY: binding-decisions pass Decisions by Brett Q1 to Q5 kept; branch decisions are other plans' and none is reintroduced docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:1110
REALITY: numbers finding level 0 is 430 GB [measured: docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:210]; 43.8 MB/s NAS read [measured: docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:210]; read-back time was unstated, now [estimated] docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:798
REALITY: deferred-asks pass no linked issue; every brief item and the coordinator's container ask are covered docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:84
REALITY: pr-count pass no ship policy, so one PR per wave; PR 2 is a second wave whose facts hold only after the window docs/plans/2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md:548
```

`PLAN_REALITY: phase=eng rows=7/7 missing=none unverified=2 verdict=complete`

### Architecture

Two shapes, for the one new public surface (`tmp-on-disk-deploy.sh`):

- Shape A, the plan's: a script with apply, `--check`, and `--dest`, the `sysctl-deploy.sh` shape.
- Shape B: no script; a runbook line `sudo systemctl mask tmp.mount`, and a sentence in AGENTS.md.
- Pick: A. It hides the mask, the reload, and the pending-reboot reading behind one command and one rootless check, and
  the global rule puts machine config in the repo, where the fleet's 24.04 hosts find it when they upgrade. B is smaller
  but leaves drift invisible.

Red flags screened: one owner for the WebKit choice (`PW_WEBKIT_ARCHIVE`, set per platform); the release mapping copies
the pinned library's rule, a dependency boundary the pin test and the 26.04 row already watch; no pass-through, split
ownership, or second way to write the mask (A1, U2 step 1).

Findings, most severe first:

- A3 (P1, confidence 8/10, GNU tar's extract defaults): R5 extracted with `--xattrs` alone, and tar then restores only
  `user.*` attributes. A full restore would drop `ping`'s `cap_net_raw` and `snap-confine`'s capabilities with no error.
  Applied: `--xattrs-include='*'` on both extracts, and a `getcap` check after the chroot. Critical gap until fixed.
- A2 (P1, 9/10, tested): step 1.6's check expected `./boot/grub/grub.cfg`, which tar never writes, so a good level 0
  counted 1 and the runbook said stop. Applied: the pattern takes `boot/…` without `./`, and U4 says why.
- A1 (P2, 9/10, `plan.sh:86`): the row filter covers `webkit-mac-*` only, so both Linux WebKit rows would provision into
  `webkit-2311`. Applied: U1 step 3 widens it, with the Mac cases as its regression contract.
- A4 (P2, 9/10): R5 mounted on `/mnt/t` without creating it. Applied: `mkdir -p /mnt/t`.
- A5 (P2, 7/10): step 1.2 expected the watch to fail at once; with no stamp file the timers wait for midnight. Applied:
  the expected line says when each runs and what the overnight failure is.
- A6 (P2, from the coordinating session): no GPU container was in the smoke list. Applied: step 1.1 lists them, the
  smoke list runs `nvidia-smi -L` in each, and Phase 5.1 reruns them on Docker's `resolute` build. Docker runs its 24.04
  build at `580` and `620`, so a `docker-*` failure there does not hold the 620 move (provisional, E-D1).

Failure per new path: U1, a 26.04 host holding the 24.04 build (re-provisioned, tested); U2, a 24.04 host given the mask
(inert, KTD6); the smoke's container loop on an empty list (runs nothing, checked in zsh).

### Code quality

- Shared code: `sysctl-deploy.sh` and `tmp-on-disk-deploy.sh` share a root check and the `--check`/`--dest` shape, but
  one copies files and reads `/proc/sys`, the other writes one link and reads `findmnt`. A shared helper would save
  about 10 lines and couple two deploy contracts; rejected.
- U2 names one way to write the mask (the link, live and under `--dest`), so the suite tests the live path's code.
- No other finding beyond A1.

### Tests

```text
CODE PATHS                                                   USER FLOWS
[+] plan.sh pw_plan / pw_linux_webkit (U1)                   [+] Brett on the server
  ├── [GAP→planned] 26.04 → 26.04 archive                      ├── [MANUAL] smoke at noble, 580, 620 (summary diff)
  ├── [GAP→planned] 27.04 → 26.04; 25.10 → 24.04               ├── [MANUAL] docker-* lines, rerun in 5.1
  ├── [GAP→planned] debian / no file → 24.04                   ├── [MANUAL] level-0 check counts 2 (A2 fixed)
  ├── [★★★ TESTED] 24.04 → 24.04 (today's behaviour)           └── [MANUAL] R5 getcap after restore (A3 fixed)
  ├── [GAP→planned] 24.04 record on 26.04 → re-provision
  └── [★★★ TESTED] Mac rows, deploy.bats:359-393
[+] pin.sh required archives
  └── [GAP→planned] no 26.04 hash → pin-incomplete
[+] tmp-on-disk-deploy.sh (U2), all planned
  ├── apply --dest, idempotent; --check ok / no mask / tmpfs pending
  └── no root → exit 1, usage → 2, Darwin → 0 NOTE

COVERAGE: 2/14 paths tested today; 14/14 once PR 1's planned tests land
QUALITY:  ★★★:2  |  GAPS: 12 planned in U1 and U2, 4 manual on the server
```

Every planned test carries a value card in the test plan artifact
(`~/.gstack/projects/brettdavies-dotfiles/brett-dev-eng-review-test-plan-20261207-002804.md`). Added to U1: the `27.04`
and `25.10` rows (boundary of the mapping). Regression contract: the 24.04 case and the Mac cases pass before and after
PR 1. Tests made obsolete: `tests/nvidia-lts-watch.bats`, in U9.

### Performance

- Level 0: 430 GB at the 43.8 MB/s measured read is 2.7 h; the write to the NAS was not measured, and the read-back pass
  costs about two hours more [estimated]. Both run overnight, so the window does not move. Applied: 1.6 says so.
- The smoke list runs ten to a dozen checks of seconds to a minute each; nothing loops over data.
- No other finding.

### NOT in scope

- An automated GPU smoke test in the repo: it runs only on this host, by hand, at three points.
- Restoring xattrs in other namespaces than the archive holds: `--xattrs-include='*'` restores what tar stored.

### What already exists

Procedure E (Phase 4, R6), `sysctl-deploy.sh` (U2's shape), `pw_mac_webkit` (U1's), `nvidia-gpu-verify` and
`qmd-gpu-verify` (the smoke list calls them).

### Failure modes

| Path                    | Failure                              | Covered by                    | Seen as       |
| ----------------------- | ------------------------------------ | ----------------------------- | ------------- |
| R5 restore              | file capabilities dropped            | A3: include flag, `getcap`    | was silent    |
| 1.6 backup check        | a good archive fails the check       | A2: pattern                   | false stop    |
| U1 on 26.04             | two WebKit builds in one directory   | A1: filter, re-provision test | broken WebKit |
| Smoke `docker-*` at 580 | Docker's 24.04 build, not the driver | E-D1, Phase 5.1 rerun         | `FAIL` line   |
| U2 on a 24.04 host      | none; the mask is inert              | KTD6                          | none          |

Critical gaps flagged: 1 (A3), fixed in the plan.

### Worktree parallelization strategy

| Step | Modules touched                                             | Depends on |
| ---- | ----------------------------------------------------------- | ---------- |
| U1   | `scripts/playwright-browsers/`, `config/playwright/`, tests | none       |
| U2   | `scripts/` (new script), `tests/`, `AGENTS.md`, `README.md` | none       |

Lane A: U1. Lane B: U2. They share no file, so one builder can run them in either order; one PR ships both.

### Implementation tasks (eng review)

- [ ] **U26-T3 (P1, human: ~30min / CC: ~5min)** — browser set — widen the WebKit row filter to every `webkit-*` row
  - Surfaced by: Architecture A1, `plan.sh:86`.
  - Files: `scripts/playwright-browsers/lib/plan.sh`, `tests/playwright-browsers-deploy.bats`
  - Verify: `scripts/run-tests tests/playwright-browsers-deploy.bats`
- [ ] **U26-T4 (P2, human: ~15min / CC: ~5min)** — browser set — the `27.04` and `25.10` rows of the 26.04 case
  - Surfaced by: Tests, boundary of the release mapping.
  - Files: `tests/playwright-browsers-deploy.bats`
  - Verify: `scripts/run-tests tests/playwright-browsers-deploy.bats`

A2 to A6 are runbook text, applied in this review, with no build task. The tasks listed earlier on `dev` belong to other
plans and are carried forward unchanged.

### Decision ledger

| #    | Source and evidence                                   | Was                             | Now                                                 | Approval                   |
| ---- | ----------------------------------------------------- | ------------------------------- | --------------------------------------------------- | -------------------------- |
| E-D1 | Docker enabled at boot; Docker upgraded only in 5.1   | any failed smoke line holds 620 | a `docker-*` failure at 580 does not; 5.1 reruns it | provisional, pending Brett |
| E-D2 | nine files touched, two added; no smaller arrangement | one PR 1                        | one PR 1 (Original arrangement)                     | auto-decided, provisional  |
| E-D3 | U1 needs a test seam for the os-release path          | "a path a test can replace"     | `PW_OS_RELEASE`, default `/etc/os-release`          | provisional, pending Brett |
| A1   | `plan.sh:86`                                          | filter on `webkit-mac-*`        | filter on every `webkit-*` row                      | correctness fix            |
| A2   | tar test, 2026-12-07                                  | `^\./(…boot/grub…)`             | `boot/grub/grub.cfg` without `./`                   | factual correction         |
| A3   | GNU tar extract default; `getcap` on the server       | `--xattrs`                      | `--xattrs --xattrs-include='*'`, then `getcap`      | correctness fix, rollback  |
| A4   | R5 has no `mkdir`                                     | `mount … /mnt/t`                | `mkdir -p /mnt/t` first                             | correctness fix            |
| A5   | no timer stamps; systemd schedules from activation    | "fails at once"                 | runs after midnight; Phase 2 reboot clears it       | factual correction         |
| A6   | coordinating session, 2026-12-07                      | no container in the smoke list  | containers listed in 1.1, checked, rerun in 5.1     | coordinating session       |
| B2   | Brett, Q5 (2026-12-07)                                | lts-watch reading open          | removed: 4.4 disables, U9 deletes                   | Brett                      |

Approval readiness: PASS. Each applied remedy cites its evidence (A1 to A5), Brett's answer (B2), or the coordinating
session's request (A6); E-D1 to E-D3 are applied on the recommendation and stay provisional until Brett answers.

### Unresolved decisions

E-D1, E-D2, and E-D3 are provisional, applied on the recommendation, and pending Brett through the coordinating session.
None blocks PR 1's build: E-D3 only names a test seam.

### Completion summary

- Step 0: Scope Challenge — scope accepted as-is
- Reality rows: 7/7 applicable rows emitted, 2 unverified premises
- Architecture Review: 6 issues found (A1 to A6)
- Code Quality Review: 0 issues found beyond A1
- Test Review: diagram produced, 1 gap added to the plan (boundary rows), 12 paths planned
- Performance Review: 1 issue found (read-back time unstated)
- NOT in scope: written
- What already exists: written
- TODOS.md updates: 0 items proposed (no tracked TODO file)
- Failure modes: 1 critical gap flagged (A3), fixed
- Unresolved decisions: 3 provisional, pending Brett
- Outside voice: codex, disabled by configuration
- Parallelization: 2 lanes, 2 parallel / 0 sequential
- Lake Score: N/A (no question was scored for completeness)

## Review log

- 2026-12-06 23:50 CST: plan written.
- 2026-12-07 00:00 CST: `/plan-devex-review` started.
- 2026-12-07 00:15 CST: `/plan-devex-review` ended (DX POLISH, native only; the outside voice is disabled by
  configuration): score 6/10 to 8/10, 0 unresolved. Brett's answers to Q1 to Q4 arrived during it and are in the plan:
  the window is Saturday 2026-12-12; a live USB is made, tested against the NAS on the rehearsal reboot, and its image
  kept on the NAS; and the 620 move runs in the same window after the release is verified on 580, with a GPU smoke list
  (KTD13) on 24.04, on 580, and on 620 (Phase 4, R6, U8, U9). Review fixes: step 1.3 names the checks that hold on
  24.04; each G3 line names its rollback; a root shell covers the sudo-rs swap; R5 gains the NAS mount commands; U2
  states its exit and message contract; U1 names the missing-os-release case; the CI wording names `ubuntu-latest`.
  Ledger in the DX appendix.
- 2026-12-07 00:16 CST: `/plan-eng-review` started.
- 2026-12-07 00:45 CST: `/plan-eng-review` ended (FULL_REVIEW, native only; the outside voice is disabled by
  configuration): 8 issues, 1 critical gap, all applied in the plan. R5's restore keeps file capabilities
  (`--xattrs-include='*'` and a `getcap` check) and creates `/mnt/t`; step 1.6's check matches tar's `boot/…` member
  names; U1 widens the WebKit row filter and adds boundary rows; step 1.2's timer expectation is corrected; GPU
  containers join the smoke list. Brett's Q5 (retire `nvidia-lts-watch` after the move) is recorded. U1 and U2 now name
  PR 1's exact Touches and Adds and their red-first tests, for the slot that builds it. Three choices are provisional,
  pending Brett: E-D1, E-D2, E-D3. Appendix: Engineering Review.
- 2026-12-07 00:44 CST: PR 1 built as #555 (U1 and U2). `ce-code-review` round 1 and `/devex-review` started on head
  `67e5bcd`, whose code is `f81f0be`'s.
- 2026-12-07 00:50 CST: PR 1 reviews ended on head `67e5bcd`, both on Opus, one round each. `ce-code-review` round 1:
  ready to merge, no P0 or P1, three P3s: the pin comment's registry-parity claim and the `NOTE:` line's stream are
  fixed, and the refusal of a `tmp.mount` that is not the mask stays. `/devex-review`: no P0 or P1, live score 7/10,
  three P3s fixed in #555 (the `provenance-mismatch` reason row, usage errors naming the argument, replacing a non-mask
  `tmp.mount`). Its three runbook P2s went to the coordinating session for Brett: deploy the mask in Phase 1, the
  `sudo -i` home path in step 2.3, and a WebKit launch in V6. No second round.
- 2026-12-10 03:00 CST: Brett's answers, applied: the three runbook P2s (the mask deploys in step 1.3 and step 2.5 keeps
  a `--check`; the root shell's paths go through `$SUDO_USER`'s home; V6 checks WebKit's libraries with `ldd` under the
  bundle's library path, since a bare `ldd` reports the bundle's own libraries as not found); and the 620 move stands
  with 620-server in `multiverse` (KTD2).

## GSTACK REVIEW REPORT

| Review         | Trigger               | Why                             | Runs | Status      | Findings                                                              |
| -------------- | --------------------- | ------------------------------- | ---- | ----------- | --------------------------------------------------------------------- |
| CEO Review     | `/plan-ceo-review`    | Scope & strategy                | 0    | not run     | not in the brief                                                      |
| Outside Review | codex, plan review    | Independent 2nd opinion         | 0    | disabled    | `codex_reviews` is set to disabled, in both reviews                   |
| Eng Review     | `/plan-eng-review`    | Architecture & tests (required) | 1    | ISSUES OPEN | 8 issues, 1 critical gap (fixed in the plan); 3 provisional decisions |
| Design Review  | `/plan-design-review` | UI/UX gaps                      | 0    | not run     | no UI                                                                 |
| DX Review      | `/plan-devex-review`  | Developer experience gaps       | 1    | CLEAR       | score: 6/10 → 8/10, TTHW: ~20 min → current trajectory                |

Rows count this plan's runs only; the review log's earlier `dev` rows belong to other plans. The eng review's eight
findings are applied in the plan; it reads ISSUES OPEN because findings were found, and three choices await Brett.

- **OUTSIDE COVERAGE:** codex, plan-review phase, for the DX and the eng review: disabled by configuration; no outside
  review ran.
- **VERDICT:** DX CLEARED. Eng review ran once, with every finding applied and three provisional decisions pending
  Brett; eng review required.

**UNRESOLVED DECISIONS:**

- E-D1: a `docker-*` smoke line that fails at `580` does not hold the 620 move; Phase 5.1 reruns it (provisional).
- E-D2: PR 1 ships U1 and U2 together, the Original arrangement (auto-decided, provisional).
- E-D3: U1's os-release seam is named `PW_OS_RELEASE` (provisional).
