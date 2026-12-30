---
title: Fresh Ubuntu 26.04 Install on a New System Disk - Plan
type: feat
date: 2026-12-28
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Fresh Ubuntu 26.04 Install on a New System Disk - Plan

## Goal Capsule

- **Objective:** the Linux server runs Ubuntu 26.04.1 from its own 512 GB SATA SSD, on the NVIDIA 620 `-server` driver,
  with the home directories, Homebrew, `/tmp`, swap, and the ollama models on the 2 TB NVMe disk, and every service it
  ran on 24.04 works again.
- **Means:** a plain install from Ubuntu's own USB image, where Brett picks the new disk, then one bootstrap script that
  ties the system disk to the NVMe disk. The NVMe disk is never partitioned or formatted: the new system mounts its
  existing volume at `/data`.
- **Way back:** the 24.04 system stays whole and bootable on the NVMe disk until Brett approves the cleanup. Going back
  is one pick in the firmware's boot menu.
- **Authority:** Brett fits the disk, sits at the console for the install, runs every `sudo` step, and picks the window.
  The agent writes and checks the files, and verifies over SSH.
- **Stop conditions:**
  - The home backup (P3) does not verify: do not start the window.
  - The installer's summary lists any disk but the new SSD under what it will erase: go back, or power off (F2).
  - A check in V1 to V5 fails and is not fixed inside the window: boot 24.04 from the firmware menu (F1). A V6 or V7
    failure is noted and fixed later.

This plan replaces the in-place upgrade in
[2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md](2026-12-06-2350-feat-ubuntu-26-04-upgrade-plan.md), which is
deprecated.

---

## Product Contract

### Requirements

- R1. The install writes to the new SSD only.
- R2. No file under `/home` is copied, moved, or reformatted.
- R3. Until the cleanup, the server boots its 24.04 system unchanged, with the same home.
- R4. The server keeps its identity: hostname, SSH host keys, login password, LAN lease, Tailscale node, and Rex
  accounts. No client has to change anything.
- R5. SSH to GitHub negotiates `mlkem768x25519-sha256` through Ubuntu's OpenSSH.
- R6. Every GPU consumer passes the [GPU smoke list](#gpu-smoke-list) on 26.04 with 620, as it does on 24.04 with 580;
  personaplex passes after C4.
- R7. Every system unit, enabled user unit, and timer that ran on 24.04 runs on 26.04.
- R8. `/tmp` is on the NVMe disk, emptied at boot and cleaned after 30 days, as on 24.04.
- R9. Repository changes leave the fleet's 24.04 hosts as they are.

### Out of scope

- SSH key rotation, which has its own plan. The host keys move as they are.
- Any other host.
- A reusable install tool. The scripts here serve one machine once and stay out of the repo (KTD8).

---

## Planning Contract

### Layout

| Where                  | What                                                                       | Size today            |
| ---------------------- | -------------------------------------------------------------------------- | --------------------- |
| SATA SSD, 512 GB       | EFI partition, one ext4 root: system, driver, CUDA, Docker, logs           | about 30 GB expected  |
| NVMe `/data`           | the existing 24.04 root volume, mounted whole                              | 365 GB used of 1.8 TB |
| NVMe `/data/home`      | bound to `/home`: home directories and `/home/linuxbrew`                   | 242 GB and 13 GB      |
| NVMe `/data/tmp`       | bound to `/tmp`                                                            | 25 GB                 |
| NVMe `/data/swap.img`  | swap                                                                       | 8 GB                  |
| NVMe `/data/ollama`    | the models, copied from the old `/usr/share/ollama`                        | 34 GB                 |

The new `/etc/fstab` adds:

```text
/dev/ubuntu-vg/ubuntu-lv /data ext4 defaults  0 2
/data/home               /home none bind      0 0
/data/tmp                /tmp  none bind      0 0
/data/swap.img           none  swap sw        0 0
```

### Key Technical Decisions

- KTD1. **Install fresh, from a USB stick, on the hardware.** The new disk keeps the old system untouched as the
  fallback, which an in-place upgrade cannot. The root volume fills its volume group, so no snapshot is possible.
- KTD2. **Mount the old root volume; do not move the home.** Nothing is copied, so there is no copy to go stale and no
  long downtime, and both systems use the same files. Both must therefore tolerate the same home: Homebrew, uv, bun, and
  Rust carry their own runtimes, and the exceptions are listed under [Known breaks](#known-breaks).
- KTD3. **Use Ubuntu's stock installer and pick the disk by hand.** Brett has done this before. The SSD is the only disk
  the installer lists at 512 GB, and its summary names each disk it will erase before anything is written. The home
  backup (P3) covers a wrong pick.
- KTD4. **No LVM on the SSD.** The NVMe disk's volume group is `ubuntu-vg`, the installer's own default name, and two
  groups with one name cannot both be activated.
- KTD5. **Join the WiFi in the installer.** The server is on WiFi only, and the installer installs `wpasupplicant` only
  when it is used. The bootstrap then replaces the installer's network file with the old one.
- KTD6. **Hold the user services back until the packages are in.** The home already has about 35 enabled user units.
  They would start at the first login, before the driver, Docker, or Tailscale exist. `bootstrap.sh`
  masks `user@1000.service`, and `provision.sh` removes the mask and turns lingering on as its last step.
- KTD7. **Go straight to 620.** `620.70.10-0ubuntu0.26.04.1` is in `resolute-updates` (2026-12-28), and Brett confirmed
  the move on 2026-12-10. Booting the 24.04 disk answers whether a fault is the new system's, so 580 is installed only
  if 620 fails (F3).
- KTD8. **Keep the scripts in `~/upgrade-26-04/`, not in the repo.** They are one-off. Every lasting setting they apply
  comes from the repo's own deploy scripts.
- KTD9. **CUDA 13.5 from NVIDIA's `ubuntu2604` repository.** It keeps `/usr/local/cuda`, which `config/shell` expects.
  26.04 ships GCC 15, and the 12.8 toolkit is built for older compilers. qmd already has a CUDA 13 build in its
  `node_modules`, which fails to load today only because `libcublas.so.13` is absent, beside the CUDA 12 build that
  24.04 uses. Each system loads the one its libraries fit, with no rebuild.
- KTD10. **Copy the machine ID.** systemd-networkd derives its DHCP client ID from it, so the router sees the same
  client and the LAN address holds.
- KTD11. **Do not mask `tmp.mount`.** An `/etc/fstab` line for `/tmp` generates a unit of that name, and a mask in
  `/etc/systemd/system` outranks it, so the mask would leave `/tmp` on the SSD. U1 teaches the repo's script this case.
- KTD12. **Copy the ollama models rather than share them.** The `ollama` account's number can differ on the new system,
  and changing the owner of the old folder would break the way back.

### Known breaks

- `~/dev/personaplex/venv` runs on `/usr/bin/python3.12`, which 26.04 does not have. It is repointed to uv's Python 3.12
  after the move, and until then its smoke line is expected to fail.
- `nvidia-lts-watch` fails daily, because the 620 driver it waits for is out, until U5 removes it.
- The local Docker images do not carry over by themselves. `anc-scorer` (built here) and `codex-proxy` are saved in P4
  and loaded by `provision.sh`. The stopped `openseo-standalone` containers and their four volumes stay on the old disk:
  that app runs on the NAS now.
- Logs, the apt cache, and the login history stay on the old disk.
- The apt `nodejs` package is not installed. Nothing in the repo or the user units calls `/usr/bin/node`; Homebrew's is
  first on `PATH`.

### Risks

| Risk                                          | Signal                                          | Response                                                        |
| --------------------------------------------- | ----------------------------------------------- | --------------------------------------------------------------- |
| WiFi does not come up on the first boot       | no answer to ping within 5 minutes              | At the console: `networkctl`, `journalctl -b -u 'netplan-wpa*'` |
| The NVMe volume does not mount                | the boot stops in emergency mode                | F1, then read `/etc/fstab` on the SSD from 24.04                |
| The firmware boots the wrong disk             | `findmnt /` names the other disk                | F8 menu, then fix the order with `efibootmgr -o`                |
| DKMS cannot build 620                         | `dkms status nvidia` lacks the running kernel   | F3                                                              |
| Rex saves its data in a newer format          | Rex on 24.04 refuses to start after a fallback  | P5 puts both systems on the same Rex version first              |
| The WiFi card has another name on 26.04       | `bootstrap.sh` stops, naming the interface      | Put the new name in the copied netplan file, and rerun          |
| A vendor's signing key is refused by 26.04    | `apt-get update` reports a signature error      | Fetch that vendor's current key; the other packages go ahead    |

---

## Implementation Units

### U1. `/tmp` from `/etc/fstab` (one PR to `dev`)

**Goal:** the repo's `/tmp` script is safe on a host that mounts its own disk there, and 26.04 cleans `/tmp` as 24.04
does (R8, R9).

**Files:** `scripts/tmp-on-disk-deploy.sh`, `config/tmpfiles.d/tmp.conf` (new), `tests/tmp-on-disk-deploy.bats`,
`AGENTS.md`, `README.md`.

**Approach:**

1. When `findmnt --fstab -n /tmp` finds a line, the deploy writes no mask and says why. A mask already there is a
   failure whose next command removes it.
2. `--check` on such a host passes when there is no mask and `/tmp` is not a tmpfs.
3. The script also copies `config/tmpfiles.d/tmp.conf`, one line, `D /tmp 1777 root root 30d`, to `/etc/tmpfiles.d/`,
   and `--check` compares it. 24.04 ships that rule. 26.04 ships `q /tmp 1777 root root 10d`, which deletes the scratch
   of a session idle for ten days and no longer empties `/tmp` at boot.

**Tests, each seen failing first:** an fstab line and no mask deploys nothing and exits 0; an fstab line with a mask
fails and names the command; `--check` passes on an ext4 `/tmp` from fstab; the tmpfiles rule is copied, and a different
one is drift. The existing cases, which have no fstab line, pass unchanged.

### U2. The installer's answers

No files. In Ubuntu's installer:

| Screen          | Answer                                                                                              |
| --------------- | --------------------------------------------------------------------------------------------------- |
| Type of install | Ubuntu Server, not minimized; no third-party drivers                                                |
| Network         | join the WiFi                                                                                       |
| Storage         | use an entire disk: the 512 GB SSD; untick "Set up this disk as an LVM group" (KTD4)                |
| Summary         | only the SSD is listed under what will be erased                                                    |
| Profile         | today's hostname, user name, and password                                                           |
| SSH             | install OpenSSH server; import no keys                                                              |
| Snaps           | none                                                                                                |

### U3. `bootstrap.sh`: tie the system disk to the data disk

One command, run twice as root on the new system. The first run is started from the old volume, mounted read-only at
`/mnt`, and does the steps below. After a reboot `/data` is mounted, and the same command runs `provision.sh` (U4). It
stops at the first error and can be run again.

1. Check that `/` is on the SATA disk and the old root is the NVMe volume, mounted read-only; that the user's ID is 1000
   in both; and that the hostname is the old one.
2. Copy from old to new: `/etc/netplan/50-cloud-init.yaml` (mode 600, with the installer's kept in `/var/backups`),
   `/etc/machine-id`, the `ssh_host_*` keys, `/etc/ssh/sshd_config.d/50-cloud-init.conf`, which turns password logins
   off, `/etc/localtime`, `/etc/timezone`, and `/etc/default/locale`.
3. Append the four `/etc/fstab` lines, create `/data`, and comment out the installer's own `/swap.img`, which
   `provision.sh` then deletes.
4. Link `user@1000.service` to `/dev/null` (KTD6), and create `/etc/cloud/cloud-init.disabled` so cloud-init does not
   rewrite the network file or the keys.
5. Check that `wpa_supplicant`, `lvm`, and the WiFi firmware are installed, and that the interface the netplan file
   names exists.
6. Set the boot entries with `efibootmgr`: the SSD's entry first, then the NVMe disk's, always recreated with the label
   `Ubuntu 24.04`. Print both.

### U4. `provision.sh`: the rest, over SSH

The second run of `bootstrap.sh` starts it. Each step checks whether it is done, so a
rerun after a failure continues. It reads old settings from `/data`.

1. Refuse unless the system is 26.04, `/` is on the SSD, and `/data`, `/home`, and `/tmp` are on the NVMe disk.
2. Copy the apt preference `rex` first: Ubuntu has an unrelated package named `rex` with a higher version, and only the
   pin selects the right one. Then copy the vendor keys and sources for Docker,
   Tailscale, the NVIDIA container toolkit, Cursor, and Rex (with its token file), changing `noble` to `resolute` for
   Docker and Tailscale. Add NVIDIA's `ubuntu2604` CUDA repository by installing its `cuda-keyring` package, kept in
   `debs/` and checked by its SHA-256: that repository is signed with a key 24.04's keyring does not hold. Deploy the
   driver guard with `nvidia-deploy.sh`.
   `apt-get update` must report no error, and `apt-cache policy rex` must name `pkgs.superlogical.com`.
3. `apt-get full-upgrade`, then install: `zsh build-essential dkms linux-headers-generic cifs-utils git-crypt stow lsof
   smartmontools lm-sensors unzip xvfb cups hplip vulkan-tools avahi-utils gcc-mingw-w64-x86-64
   binutils-mingw-w64-x86-64 antiword`, Docker's five packages, `tailscale`, `rex`, `cursor`,
   `nvidia-container-toolkit`, and Obsidian's own `.deb`.
4. Driver: `nvidia-headless-620-server-open nvidia-utils-620-server libnvidia-{gl,encode,decode}-620-server`, then
   `cuda-toolkit-13-5`. DKMS must list 620 for the newest kernel in `/boot`.
5. ollama: create the account; copy `/data/usr/local/bin/ollama` and `/data/usr/local/lib/ollama`, which keeps the
   version; copy the models to `/data/ollama`; install the unit and the repo's override, plus a host drop-in setting
   `OLLAMA_MODELS=/data/ollama/models`; wait for `/api/tags` to answer.
6. Restore state with each service stopped: `/var/lib/tailscale`, `/var/lib/rex`, `/etc/rex`,
   `/root/.smbcredentials-pool-nas`, `/etc/docker/daemon.json`, and the printer's files under `/etc/cups`. Give
   `/var/lib/rex` to the new system's `rex` account, whose number can differ.
7. Set the user's shell to zsh and the groups to today's (`adm cdrom sudo dip plugdev lxd lpadmin docker ollama`). Load
   the two saved Docker images, start `codex-proxy` from its Compose folder, and wait for its `/health`.
8. Run the repo's deploys: `sysctl-deploy.sh`, `sshd-locale-deploy.sh`, `tmp-on-disk-deploy.sh`, and `nas-deploy.sh`.
   For Playwright, run `playwright-browsers-deploy.sh` as the user, `apparmor-deploy.sh`, and an apt install of the
   package list in `playwright-packages.txt`; `playwright-deps-deploy.sh --all` would ask for a password and run
   Playwright's own browser download. Then `tailscale-serve-deploy.sh`, whose unit fails here because it needs Caddy, a
   user service held back until the reboot; the step passes once the unit is enabled, and the unit runs again at the
   reboot. Copy the Rex login server's drop-in and enable it.
9. Create the file `/var/lib/systemd/linger/<user>`, delete the `user@1000.service` link last, and print `ready: sudo
   systemctl reboot`. No `loginctl` or `daemon-reload` follows, so the user services wait for the reboot and the 620
   driver.

**Verification of U3 and U4 before the window:** `shellcheck` on both scripts; `bootstrap.sh` run against two scratch
folders holding made-up files; the package names of U4 checked against the `resolute` indexes; and one review by a fresh
Opus session, since they run as root.

### U5. Docs to present truth (one PR to `dev`, after the move)

U7 and U9 of the deprecated plan, unchanged in scope: the GPU runbook, `AGENTS.md`, and `README.md` describe the server
on 26.04 with 620, and `nvidia-lts-watch` leaves the repo. The PR also describes the two-disk layout in `AGENTS.md`.

---

## Runbook

`<nas>` is `/mnt/nas`. Lines starting `sudo` are Brett's.

### Before the drive arrives (agent, except where Brett is named)

- P1. Merge U1 and pull `~/dotfiles`, which first needs Brett's four uncommitted files committed or set aside.
- P2. Write U3 and U4, run their checks and the review, and download the 26.04.1 server image, checked against its
  signature.
- P3. Back up the home over ssh to `home-before-26-04.tar.zst` in the NAS's `backups` share, which is not on the
  network, about 140 GB before compression. It leaves out what can be fetched again: `~/.cache`, `~/models`,
  `~/github-stars`, and `~/.rustup`, each by its full path, since source folders are also named `models`; `target` only
  beside a `Cargo.toml`; `node_modules`; and folders holding a `pyvenv.cfg`. Read the list of excluded paths, then
  verify with `zstd -t` and a file count. The install does not write to the NVMe disk; this covers the open case and the
  later cleanup.
- P4. `docker save` of `anc-scorer` and `codex-proxy` to `~/upgrade-26-04/images/`.
- P5. Brett first brings Rex to the newest preview on 24.04: `sudo apt-get update && sudo apt-get install rex`. Then the
  baseline in `~/upgrade-26-04/baseline/`: failed units, active units and timers, `tailscale status --self`,
  `tailscale serve status`, listening ports, group list, package list, and the smoke list with `S=noble`.

### When the drive arrives

Needs: the SSD, a SATA data cable (the board's box holds four), a free SATA power plug, and a USB stick of 4 GB or more.

- D1. Shut down with W1's commands, fit the SSD, and boot 24.04 as usual. About 15 minutes.
- D2. Brett runs the health check. The SSD is the only disk whose `TRAN` is `sata`:

  ```bash
  lsblk -d -o NAME,TRAN,SIZE,MODEL
  sudo smartctl -H -A /dev/<ssd>
  ```

- D3. Write the stick with Ubuntu's own image. `<stick>` is the `usb` line of `lsblk`; everything on it is erased:

  ```bash
  sudo dd if=~/upgrade-26-04/iso/ubuntu-26.04.1-live-server-amd64.iso of=/dev/<stick> bs=4M conv=fsync status=progress
  ```

### The window

About two hours [estimated]: 20 minutes to install, 60 to provision, 40 to verify. Agent sessions, Rex, and the GPU
services are down throughout. Brett needs the console for the first 20 minutes, then SSH.

- W1. At the console, not in a Rex tab, stop work and shut down cleanly. Stopping Rex saves its tabs and closes them:

  ```bash
  systemctl --user stop rex-server.service
  systemctl --user stop '*.timer'
  sudo systemctl poweroff
  ```

- W2. Power on with the stick in, press `F8`, pick the stick, and install with [U2's answers](#u2-the-installers-answers).
  Reboot, and pull the stick.
- W3. At the console, log in and run the bootstrap's first run, then reboot:

  ```bash
  sudo mount -o ro /dev/ubuntu-vg/ubuntu-lv /mnt
  sudo bash /mnt/home/<user>/upgrade-26-04/bootstrap.sh
  sudo reboot
  ```

  Within five minutes `ssh <server>` answers at the same address with the same host key, and `findmnt /` names the SSD.
  If not, see the WiFi row under [Risks](#risks); if the cause is not found, F1.
- W4. `sudo ~/upgrade-26-04/bootstrap.sh`, inside `/usr/bin/tmux`. When it prints `ready:`, reboot. If it stops with an
  error, fix the cause and run it again: it continues where it stopped.
- W5. [Verify](#verify).
- W6. The agent opens U5's PR.

### Verify

Each result is compared with the P5 baseline.

- V1. Disks: `findmnt / /data /home /tmp` shows `/` on the SSD and the other three on the NVMe volume; `swapon` lists
  `/data/swap.img`; `tmp-on-disk-deploy.sh --check` passes; `efibootmgr` lists the SSD first and `Ubuntu 24.04` after
  it.
- V2. SSH: `ssh -V` prints `OpenSSH_10.2p1`; `ssh -v -T git@github.com 2>&1 | grep 'kex: algorithm'` names
  `mlkem768x25519-sha256`; the Mac logs in with no host-key warning, and `echo $LANG` prints `C.UTF-8`;
  `sudo sshd -T | grep '^passwordauthentication'` prints `no`; `timedatectl` names the old time zone.
- V3. GPU: `nvidia-gpu-verify` passes; the smoke list with `S=620`, compared by `diff` with `S=noble`, differs only by
  the `personaplex` line.
- V4. System: `systemctl --failed` lists nothing beyond the baseline, and the active units and timers match it apart
  from units 26.04 renamed or dropped; `tailscale status --self` shows the same name and address; `ollama`, `docker`,
  `tailscaled`, `tailscale-serve-setup`, `rex-login-server`, and `apparmor-playwright` are active; `/mnt/nas` lists;
  `ollama list` shows the seven models; the printer is idle in `lpstat -p`.
- V5. User services: the enabled units and timers match the baseline; Rex on the Mac connects
  without a new login and shows the restored tabs; `agent-slot doctor`
  reports `ok`; a `qmd query` answers with qmd on the GPU; the `codex-proxy` container is healthy.
- V6. Tools: `brew doctor` raises nothing new; `playwright-browsers-deploy.sh --check` passes; a Chromium launch keeps
  its sandbox.
- V7. The repo: `scripts/run-tests --all` passes on 26.04.

### GPU smoke list

Run with `S=noble` in P5 and `S=620` in V3; the script is also at `~/upgrade-26-04/smoke.sh <S>`. The ffmpeg is the 8.1
release (`linux64-gpl-8.1`) of BtbN's dated build `autobuild-2026-11-30-12-45`, checked against its `checksums.sha256`
and unpacked in `~/upgrade-26-04/ffmpeg`; Homebrew's has no NVENC, and the build's 9.1 release needs driver 610 or newer.

```bash
S=noble
D=~/upgrade-26-04/smoke-$S; mkdir -p $D && cd $D && : > summary.txt
ck() { local n=$1; shift; if timeout 240 "$@" > $n.log 2>&1 < /dev/null; then echo "$n ok"; else echo "$n FAIL"; fi | tee -a summary.txt; }
FF=~/upgrade-26-04/ffmpeg/bin/ffmpeg
ck verify nvidia-gpu-verify
ck cuda "$(head -1 ~/.local/bin/mineru | cut -c3-)" -c 'import torch; x = torch.randn(8192, 8192, device="cuda"); y = x @ x; torch.cuda.synchronize(); print(torch.cuda.get_device_name(), float(y.abs().mean()))'
for c in h264 hevc; do
  ck nvenc-$c $FF -hide_banner -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 10 -c:v ${c}_nvenc -y $c.mp4
  ck nvdec-$c $FF -hide_banner -hwaccel cuda -hwaccel_output_format cuda -i $c.mp4 -f null -
done
ck vulkan sh -c 'vulkaninfo --summary | grep "deviceName *= NVIDIA"'
ck whisper sh -c 'whisper-cli -m ~/.cache/whisper.cpp/ggml-medium.en.bin -f "$(brew --prefix whisper-cpp)/share/whisper.cpp/jfk.wav" > whisper.out 2>&1 && grep "ggml_vulkan: 0 = NVIDIA" whisper.out && grep "fellow Americans" whisper.out'
ck ollama sh -c 'ollama run qwen3:1.7b "Reply with one word: ok" && ollama ps | grep "qwen3:1.7b.*100% GPU"; r=$?; ollama stop qwen3:1.7b; exit $r'
ck mineru env MINERU_DEVICE_MODE=cuda mineru -p ~/dev/pdf-eval-corpus/pdfs/chart-04.pdf -o $D/mineru-out
ck qmd ~/.local/bin/qmd-gpu-verify
ck personaplex ~/dev/personaplex/venv/bin/python -c 'import torch; assert torch.cuda.is_available()'
ck docker docker run --rm --gpus all --entrypoint nvidia-smi anc-scorer:latest -L
```

### Going back

- F1. **To 24.04, at any point before the cleanup:** reboot, press `F8`, pick the NVMe disk. To make it stay, read the
  two numbers from `efibootmgr` and run `sudo efibootmgr -o <24.04 number>,<SSD number>`. Then run
  `scripts/playwright-browsers-deploy.sh`, since both releases keep their WebKit in the same folder. The home keeps
  whatever was written on 26.04. The two systems share one identity, and only one can run at a time on one machine, so
  nothing conflicts. After a grub upgrade on 24.04, check that `efibootmgr` still lists the SSD's entry: both installs
  use the label `Ubuntu`, and grub's installer can replace an entry with its own label.
- F2. **The install or the bootstrap's first run fails:** nothing on the NVMe disk has changed. Fix the cause and rerun
  the script, or boot 24.04 (F1) and install again.
- F3. **620 fails:** put 580 in its place, reboot, and run the smoke list with `S=580`. The removal list must name only
  620 packages. Do not rerun `provision.sh`, which installs 620:

  ```bash
  sudo apt-get install nvidia-headless-580-server-open nvidia-utils-580-server libnvidia-{gl,encode,decode}-580-server
  ```

### Cleanup, a week or more later

Only with Brett's go, after a week without a fallback. This ends the way back.

- C1. Ask Brett about the `openseo-standalone` volumes, and check that nothing in the old `/etc`, `/root`, `/opt`,
  `/usr/local`, or `/var` is still wanted.
- C2. Delete the old system's folders from `/data` by name (`bin bin.usr-is-merged boot cdrom dev etc lib
  lib.usr-is-merged lib64 media mnt opt proc root run sbin sbin.usr-is-merged snap srv sys usr var`), never by a pattern
  that could reach `home`, `tmp`, `ollama`, or `swap.img`. It frees about 65 GB.
- C3. Drop the `Ubuntu 24.04` boot entry. The NVMe disk's two small boot partitions stay unused.
- C4. Repoint the personaplex environment and run its smoke line, which must pass. Then delete `~/upgrade-26-04/`, and
  keep the NAS backup for a month.

---

## Definition of Done

- V1 to V7 pass, with every remaining difference in the baseline or under [Known breaks](#known-breaks).
- The PRs of U1 and U5 are merged.
- 24.04 still boots until the cleanup, and after the cleanup `/data` holds only `home`, `tmp`, `ollama`, `swap.img`, and
  `lost+found`.

## Needed from Brett

- B1. The window: a two-hour slot after the drive arrives.
- B2. A USB stick of 4 GB or more that can be erased.
- B3. A time to restart the main Rex server before the window, so that both systems run the same Rex version. It closes
  every Rex tab.

## Sources

- Measured on the server, 2026-12-28: disks, fstab, boot entries, packages, units, folder sizes, and qmd's libraries.
- `releases.ubuntu.com/26.04/` file listing and package manifest for the 26.04.1 server image; the `resolute`,
  `resolute-updates`, and `resolute-security` package indexes; the `tmp.conf` inside systemd `259.9-0ubuntu0.1`.
- Docker, Tailscale, and NVIDIA CUDA each publish a 26.04 repository (probed 2026-12-28).
- `docs/solutions/test-failures/ubuntu-26-04-runner-breaks-signal-trap-and-symlink-tests.md`,
  `docs/solutions/configuration-fixes/nvidia-driver-dkms-headless-gpu-server-2026-05-18.md`.

## Review log

- 2026-12-28: plan written.
- 2026-12-28: `/plan-devex-review` not run. The scripts are run once, by one person with the agent alongside, and are
  not part of the repo.
- 2026-12-28: engineering review and document review started, both on the commit that adds this plan.
- 2026-12-28: document review ended: 14 findings, all applied.
- 2026-12-28: engineering review ended: no P0, five P1 and two P2, all applied. Not verifiable before the window: a boot
  of the modified image, files only root can read, and a full apt resolution of 620 with CUDA 13.5.
- 2026-12-28: review of the four `~/upgrade-26-04/` files (U2 to U4) started, by a fresh Opus session.
- 2026-12-28: that review ended: no P0, three P1, three P2, three P3, all applied. The P1s each stopped `provision.sh`:
  a comment still naming `noble`, NVIDIA's new signing key, and a Tailscale step that needed Caddy. `carry.sh`'s dry run
  passes again; `provision.sh` as a whole can only run on the new system.
- 2026-12-28: U1 merged (#619). P1, P2, P4, and P5 are done, apart from the smoke list with `S=noble`. That list and P3
  come just before the drive arrives.
- 2026-12-28: Brett chose a plain install over the custom image, with a bootstrap on the new system. The answer file and
  the image build are dropped, and `carry.sh` becomes the first run of `bootstrap.sh`. Its dry run passes: a first run,
  two reruns, five refusals, and the hand-over to `provision.sh`.
- 2026-12-30: P3 and the smoke list with `S=noble` are done, so every step before the drive is complete. The backup is
  88 GB with 1,024,278 entries; read back on the NAS, its checksum and file list match what was sent. The smoke list
  passes except `mineru`, which fails on 24.04 as well: `python-dateutil` 4.0 stopped installing `six`, which MinerU
  imports without declaring. V3 therefore expects that line to fail until MinerU is reinstalled with `--with six`. The
  list's ffmpeg is now named by release, and each of its steps has a time limit and no input.
