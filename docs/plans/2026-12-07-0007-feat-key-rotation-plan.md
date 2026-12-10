---
title: Key Rotation off 256-bit Curves - Plan
type: feat
date: 2026-12-07
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Key Rotation off 256-bit Curves - Plan

## Goal Capsule

- **Objective:** No key Brett authenticates or signs with, and no sshd host key on his hosts, is an Ed25519, Curve25519,
  or ECDSA P-256 key. Each dev machine (the Mac, the Linux server, the Pi) logs in and signs with its own RSA-4096 keys,
  and every host serves one RSA-4096 host key. The old keys sit in 1Password marked RETIRED for six months, and none is
  left on any disk, in any `authorized_keys`, or registered on GitHub. This holds until GitHub, 1Password, and system
  OpenSSH accept `ssh-mldsa44-ed25519`.
- **Means:** four dotfiles PRs (U1 to U4) and an operator runbook (U6, steps R0 to R9) that Brett runs, including every
  sudo step and every change on GitHub and in 1Password.
- **Authority:** Brett decides key names, the key model, and what is retired; his answers are recorded under
  [Settled decisions](#settled-decisions). This plan decides mechanism within them.
- **Execution profile:** U1 and U2 merge any time. U3 and U4 change live config on every host the moment they merge to
  `dev`, because the Linux server's and the Mac's checkouts track `dev`, so each merges only after its runbook gate.
  Nothing in this plan runs during planning: no key is generated, and nothing on a host, on GitHub, or in 1Password
  changes.
- **Stop conditions:**
  - The Mac's `op-ssh-sign` cannot sign with an RSA key (R7.3): stop, revert U3 on the Mac's side, and ask Brett.
  - A host's `sshd -t` or read-back fails after a swap: the script restores the old key and stops; do not retry before
    reading the reason.
  - Any check in R7 fails for a machine: retirement (R9) waits for that machine.
  - A push is denied for a path outside the slot's scope: stop and ask the coordinating session.
- **Who finishes:** execution slots build and review U1 to U4. Brett runs the runbook and merges U3 and U4 at their
  gates. The first build is U1 and U2 (S15); U3 to U5 wait until Brett has generated the keys.

---

## Product Contract

### Summary

Replace Brett's shared Ed25519 key (`~/.ssh/brett_ed25519`, used for both login and signing), the Linux server's
`bigdaddy_ed25519`, the NAS's `pool_ed25519`, GPG key `BD20F0E3287686F6`, and every Ed25519 and ECDSA host key with
RSA-4096 keys: two per dev machine (login, signing) and one host key per host. Retire each old key by saving it to
1Password first and then deleting it from every machine, `authorized_keys`, and GitHub. The GPG key is retired with no
replacement.

### Problem Frame

The NSA advisory of 2026-12-01, the Chrome and Mozilla announcements, and the advisories from Filippo Valsorda, Larson,
and Petersson put elliptic-curve keys at 256 bits ahead of RSA-3072 and larger in the line of quantum attack. The
quantum-safe replacement, hybrid ML-DSA (`ssh-mldsa44-ed25519`), needs OpenSSH 10.6, and neither GitHub nor 1Password
accepts it yet, so RSA-4096 is the stopgap. RSA-3072 is the baseline in Valsorda's guidance, and 4096 adds margin.
GitHub requires at least 3072 bits for RSA keys added after 2026-10-14.

Today one Ed25519 key does everything: it logs in to GitHub and to Brett's hosts, it signs every commit, and its private
half sits on three disks and in 1Password. Retiring it needs every place it is used to move first, in an order where no
unattended caller (the Mac's tunnel LaunchAgent, `mac-open`, `msg-prime`, `scripts/openseo/lib/nas.sh`,
`scripts/claude-token-totals`, `scripts/upgrade/yazi-pins.sh`) loses access mid-way.

### Requirements

- **REQ1.** Each dev machine has its own RSA-4096 login key at `~/.ssh/brett_auth_rsa` and signing key at
  `~/.ssh/brett_sign_rsa`. On the Mac the private halves live only in 1Password (Private vault), with the `.pub` files
  on disk; on the Linux server and the Pi they are files, backed up to the 1Password `secrets-dev` vault.
- **REQ2.** Each login key authenticates to GitHub and to every other host Brett owns (a full mesh). Each signing key is
  registered on GitHub as a signing key and listed in `allowed_signers`.
- **REQ3.** Every sshd host key on the Linux server, the Mac, the Pi, the NAS, the router, and the second LAN server is
  a single RSA-4096 key, and each sshd serves only that key.
- **REQ4.** Every client resolves each owned host's key under one alias, and connects with RSA host-key algorithms only,
  to owned hosts and to GitHub.
- **REQ5.** Every retired key is saved to 1Password (`secrets-dev`, Secure Note, tag `retired`, purge-after date in the
  notes) and the saved copy's fingerprint is verified before any copy on disk is deleted.
- **REQ6.** The old login key, signing key, and GPG key are removed from GitHub, and the old login key and
  `bigdaddy_ed25519` from every `authorized_keys`, only after the replacement is verified on every dev machine.
- **REQ7.** Commits signed with the old key keep showing Verified on GitHub after its signing key is deleted.
- **REQ8.** The Pi reaches GitHub over SSH and signs with its own key.
- **REQ9.** Every step is reversible until R9, and the plan names how to reverse it.

### Scope Boundaries

**In scope:** the keys in the [Inventory](#inventory), the dotfiles config and docs that name them, the operator
runbook, and the ML-DSA path.

**Out of scope:**

- Key exchange: OpenSSH 9.6p1 on Ubuntu 24.04 has no ML-KEM, and its sessions already negotiate
  `sntrup761x25519-sha512`, which is post-quantum hybrid.
- Tailscale's WireGuard keys (Curve25519): Tailscale's to change, not configurable here.
- The Mac's `~/.ssh/id_rsa` (RSA-3072) and its `.pem` files: not curve keys.
- Removing `GPG_TTY` from `.profile` once GPG is gone: a follow-up, since nothing breaks while it stays.
- Homebrew OpenSSH: Brett chose system OpenSSH only.

### Sources

- Brief in `.git/agent-slot-prompt.md` and the coordinating session's two answer messages (2026-12-06), which set the
  key model, names, vault, and retire definition.
- Tailscale SSH host keys: `ssh/tailssh/hostkeys.go` and `tailssh.go` at the v1.104.5 and v1.106.4 tags and on
  Tailscale's `main`, read 2026-12-06 and 2026-12-07.
- GitHub: persistent commit signature verification (changelog 2024-12-10); RSA minimum 3072 bits from 2026-10-14;
  `ssh-rsa` (SHA-1) signature brownout 2026-12-09 and removal 2027-01-13; ML-DSA not accepted (community discussion
  214623).
- 1Password: SSH agent accepts Ed25519 and RSA 2048, 3072, 4096; `agent.toml` offers every SSH Key item in the vaults it
  lists; ML-DSA targeted for Q1 2027.
- OpenSSH release notes: ML-DSA hybrid experimental in 10.5, enabled in 10.6, CA fix in 10.6p2.
- Live evidence gathered read-only on 2026-12-06 and 2026-12-07, cited where used.

---

## Planning Contract

### Settled decisions

| #   | Decision                                                                                                                                                                                                                                                                                                | From                      |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| S1  | RSA-4096 for every replacement key.                                                                                                                                                                                                                                                                     | Brief                     |
| S2  | One key pair per dev machine: a login key `brett_auth_rsa` and a signing key `brett_sign_rsa`, same file names on every machine, different material. Private keys are never copied between machines. Revoking a machine revokes only its two keys.                                                      | Q1, Q4                    |
| S3  | The dev machines are the Mac, the Linux server, and the Pi.                                                                                                                                                                                                                                             | Q4                        |
| S4  | The Mac's private keys live in the 1Password Private vault, which its agent serves. The Linux server's and the Pi's are backed up in `secrets-dev`, which the Mac's agent does not read.                                                                                                                | Q4                        |
| S5  | GPG key `BD20F0E3287686F6` is retired with no replacement.                                                                                                                                                                                                                                              | Q2                        |
| S6  | "Retire" means: save to 1Password first, as a Secure Note in `secrets-dev` titled `RETIRED - …`, tagged `retired`, with the purge-after date (six months on) in its notes; verify the saved copy; then delete the key from every computer. Nothing is purged from 1Password before that date.           | Q2, item 3                |
| S7  | Host keys rotate in phase one: a new RSA-4096 key on every host, through a script Brett runs, which saves the old keys to 1Password, generates the new key, serves only it, deletes the old files, reloads sshd, and prints the new fingerprint.                                                        | Q3                        |
| S8  | System OpenSSH only: Ubuntu 24.04's 9.6p1 stays, no Homebrew `openssh`.                                                                                                                                                                                                                                 | Brief                     |
| S9  | The Pi moves to SSH for GitHub, and signs with its own key.                                                                                                                                                                                                                                             | Q4                        |
| S10 | The backfill pass over pre-2024-12-10 commits and the sweep for unpushed commits signed with the old key both run before the old signing key is deleted.                                                                                                                                                | Items 1, 2                |
| S11 | The two unidentified Ed25519 keys in the NAS's root `authorized_keys` are removed at R9 unless R0 finds an owner. Each full public line, with its fingerprint and comment, is saved first as a RETIRED Secure Note (nobody holds the private halves). Anything that used one gets its own RSA-4096 key. | D1, 2026-12-07            |
| S12 | A host still unreachable at R0 (the router, the second LAN server) does not hold up R9. It stays in the inventory and runbook as pending, and when it returns it goes through R10: its old host keys and any old user keys on it are saved as RETIRED, then it is rotated and the old files deleted.    | D2, 2026-12-07            |
| S13 | The Pi's keys reach `secrets-dev` by streaming through the Linux server's `op` (KTD5).                                                                                                                                                                                                                  | D3, 2026-12-07            |
| S14 | No `rm`: a retired key file is moved to the trash with trash-cli, and that trash entry is emptied in a separate step, only after the 1Password copy is verified. A check then confirms the file is gone from both its path and the trash.                                                               | KTD6 override, 2026-12-07 |
| S15 | The first build is U1 and U2. U3, U4, and U5 wait until Brett has generated the new keys (R1).                                                                                                                                                                                                          | Coordinator, 2026-12-07   |
| S16 | The router's old Dropbear host keys are deleted with `rm`, the one exception to S14: after the 1Password copy is verified, then the same gone-check (R10.3). The router has no trash-cli or Python.                                                                                                     | D5, 2026-12-10            |

### Key Technical Decisions

**KTD1. No separate `bigdaddy_rsa`.** Under S2, the Linux server's own `brett_auth_rsa` is already a key that only the
Linux server holds, which is the job `bigdaddy_ed25519` did for logins from the Linux server to the Mac. A second key in
the same directory with the same permissions adds a file, an `authorized_keys` line, and a 1Password item, and separates
nothing. The Mac's SSH config entry switches to `~/.ssh/brett_auth_rsa`, and `bigdaddy_ed25519` is retired with no
replacement.

**KTD2. Host keys pin under one alias per host (`HostKeyAlias`), with RSA host-key algorithms only.** Each owned host is
reached under several names: its tailnet name on port 22, its LAN address on port 5922 when the `Match` probe answers,
and the `bd-tunnel` and `bd-dev` entries for the Linux server. The current `known_hosts` files are hashed (12 of 15
lines on the Linux server), so the names a client has used cannot be listed, and the Pi, a new mesh client, has no
entries for most hosts. `HostKeyAlias <alias>` on each owned host's `Host` block makes every route look up one line per
host per client, so the runbook can write those lines from an authenticated source.
`HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` on the same blocks, and on `github.com` and `gist.github.com`, stops a
client from accepting a curve key from any of them. GitHub's RSA host key is RSA-3072 (`ssh-keygen -l` on the Linux
server's `known_hosts`), the Valsorda baseline. Rejected: copying each hashed line under the new key by matching the old
key's material, because it cannot add names a client never used, which is every name on the Pi; and relying on
`UpdateHostKeys`, which does not learn a key known under more than one name, and which Dropbear does not support.

**KTD3. Tailscale SSH routes keep working under the RSA-only restriction.** The coordinating session asked whether
Tailscale SSH, which serves its own host keys, offers RSA. Evidence:

- `ssh/tailssh/hostkeys.go` serves one key for every type the build supports, RSA included, and generates in
  `$TAILSCALE_VAR/ssh` any type it has no key for (RSA at 2048 bits). Which key wins depends on the release. Through
  v1.106.4, the latest release (the Linux server runs 1.104.5), `getHostKeys` runs on every connection (`newConn` in
  `tailssh.go`) and prefers the system's `/etc/ssh/ssh_host_<type>_key` when readable. On `main` since bf353f9754
  ("don't switch host keys when OpenSSH creates new ones", 2026-12-03, unreleased as of 2026-12-07), it prefers a key
  it generated earlier and loads keys once per process, so a changed system key takes effect only when tailscaled
  restarts.
- Live, 2026-12-07: `ssh-keyscan` of the tailnet names on port 22 returns, for the Pi and the NAS, the same RSA-3072,
  ECDSA, and Ed25519 keys their sshd serves, and the same three keys appear in each peer's `sshHostKeys` in
  `tailscale status --json`. So tailssh reads the system keys there and has no keys of its own.
- Live, 2026-12-07: `ssh -o HostKeyAlgorithms=rsa-sha2-512,rsa-sha2-256` against the Pi's and the NAS's tailnet names
  negotiated `kex: host key algorithm: rsa-sha2-512` and matched the system RSA key.

So no per-route exception is needed. After a swap, tailscaled serves the new RSA-4096, because it has no RSA key of its
own: on the next connection through v1.106.4, and after the restart U2 schedules once a release carries `main`'s
behavior. Every release advertises its keys to peers in Hostinfo (`sshHostKeys`) only at a start or a prefs change
(bf353f9754's commit message), so U2's restart is also what updates the advertised key. It generates fresh Ed25519 and
ECDSA keys in its own directory, because the system ones are gone; clients never accept those, because they ask for RSA
only. So on a host with Tailscale SSH, port 22 on the tailnet also offers those fresh curve keys: they are new, never
retired, and accepted by no client, and REQ3 governs `sshd`. The hazard is a tailscaled that finds no readable system
RSA key at some connection or start: it would generate an RSA-2048 key in `<var root>/ssh`, and a release with `main`'s
behavior would prefer it from then on. U2's `check` fails on such a file and its `stage` refuses while one exists. U2
reads the var root from tailscaled's arguments, restarts tailscaled the way each platform does after a swap, and `empty`
waits for that restart (E5).

**KTD4. Retired copies go into 1Password through stdin only.** The 1password skill's wrappers take field values as
`--field` arguments, which puts them in the process's argv. U1's script builds the item JSON with `jaq --rawfile` from a
pipe and hands it to `op item create` on stdin, so a private key reaches neither an argv, an environment variable, nor a
file on a machine other than its own. The script follows the skill's conventions (title shape, tags, notes, no em
dashes), and is the one place in dotfiles that writes to 1Password. The skill lives in another repo, so dotfiles cannot
call its scripts.

**KTD5. "Never copied between machines" allows a stream into `op`.** The Pi has no `op`. Its keys reach `secrets-dev`
through `ssh raspberry 'cat …' | scripts/key-save-1p.sh …` on the Linux server, which streams the key through memory
into 1Password and writes nothing to the Linux server's disk. Installing `op` on the Pi would put the service-account
token, which reads all of `secrets-dev`, on the Pi instead. Brett accepted this reading of S2 (S13).

**KTD6. Deletion is trash, then empty that entry, with trash-cli on every platform (S14).** The trash step leaves a
window in which a swap can still be undone from the host itself; the empty step closes it once `check` passes. trash-cli
(`trash-put`, `trash-list`, `trash-rm`) is used everywhere, because `trash-rm` empties one entry by its original path,
and the same three commands then work on every host:

| Machine          | trash-cli                                                                       | Evidence (2026-12-07)                                                                                                                                                                                                         |
| ---------------- | ------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| the Linux server | Homebrew `trash-cli` 0.26.9.29 for Brett; `sudo apt install trash-cli` for root | on Brett's `PATH` (`stow/brew/Brewfile`); root's `sudo` `secure_path` on Ubuntu has no Homebrew directory, so the host side of U2 needs the apt package                                                                       |
| the Pi           | `sudo apt install trash-cli` (0.17.1.14)                                        | not installed; apt candidate present. Fallback: `~/.local/bin/uvx --from trash-cli`, uv being there                                                                                                                           |
| the NAS          | `uvx --no-config --from trash-cli==0.17.1.14` with a transient uv               | no trash-cli, Python, or uv. Copy uv's static musl release binary into `/root/.local/bin`, which Unraid keeps in RAM, so it is gone at the next boot                                                                          |
| the Mac          | `uvx --no-config --from trash-cli==0.17.1.14` (`/opt/homebrew/bin/uvx`)         | no trash-cli. macOS's `/usr/bin/trash` cannot empty one item, and Finder's Delete Immediately reaches only the user's own Trash, not root's. Homebrew's `trash-cli` would shadow `/usr/bin/trash`, so it is run through `uvx` |

Root-owned files are trashed as root, so they land in root's trash (`/root/.local/share/Trash` on Linux,
`/var/root/.local/share/Trash` on the Mac, or a `.Trash-0` directory at the top of another volume, such as the NAS's
`/boot` flash drive). The empty step runs `trash-rm <original path>` as the same user. The check is `test ! -e <path>`
and no line naming that path in `trash-list`. ZFS on the NAS and SSDs elsewhere do not overwrite in place, so neither
path adds `shred`.

**KTD7. Remove the old key from `allowed_signers`; keep no `valid-before` line.** Petersson's point is that a retired
signing key can sign a commit backdated into its validity window, so verifiers should drop it. No hook or script in this
repo verifies signatures (`rg 'verify-commit|%G\?|show-signature' .githooks scripts` finds nothing), so local
verification of old commits showing "No principal matched" costs nothing. GitHub's record of each commit, not the local
file, is what shows Verified.

**KTD8. The old signing key leaves GitHub after a backfill pass.** GitHub keeps a commit's verification record after its
key is deleted, but a commit verified before persistent verification existed (2024-12-10) gets its record only the next
time GitHub verifies it, and a commit pushed after the key is deleted shows Unverified. A GitHub search finds 125
commits by `brettdavies` dated 2023-02-27 to 2024-12-10 (the signing key was added 2023-02-27). R9.2 fetches each
through the API, which verifies it, and checks that `verification.verified_at` is set, before the key is deleted.

**KTD9. GPG leaves GitHub at once; nothing ever used it.** In 42 local repos on the Linux server, no commit or tag
carries a PGP signature. git-crypt has no GPG users, `sshcontrol` is empty, and neither `pass` nor `sops` is installed.
GitHub key 4742219 can be deleted at R9 without changing any commit's status. Its encryption subkey (cv25519) decrypts
nothing found, and the RETIRED copy covers anything found later during the six months.

**KTD10. Text output with stable reasons, matching the repo's system scripts.** Both scripts print
`ERROR: <reason>: <message>` and a `next:` line on stderr, as `scripts/pam-sudo-local.sh` does. Exit 0 is success, 1 a
failed action or drift, 2 bad usage, 3 a refused precondition. An operator runs them by hand, so they carry no JSON
mode. Every error message names the values involved (host, path, fingerprint, 1Password item id) and what the failed run
changed: `changed: nothing`, or a list such as `changed: trashed /etc/ssh/ssh_host_ecdsa_key`. No message ever includes
stdin or key material. An unexpected failure (any command failing outside a named check, an ssh connection dropping)
goes through an `ERR` trap that prints `ERROR: internal: <command> failed at line <n>`, the `changed:` list, and `next:`
naming the verb to rerun, because every verb resumes from the state it finds.

**KTD11. Clients pin the current RSA host key before any host changes, so each host then rotates on its own.** Pinning
first lets U4 (alias and RSA-only) merge while every host still serves its old keys: the client asks for RSA and finds
the old RSA-3072 key under the alias. After that, each host goes through stage, pin, swap, prune, and empty without
waiting for any other host, and the first host can be done in one sitting. Rejected: staging every host before U4, which
holds every host's rotation until the slowest host is staged.

**KTD12. The scripts never prompt over SSH and never trust a key on first use.** Every `ssh` call they make passes
`-o BatchMode=yes -o StrictHostKeyChecking=yes`, so an unknown or changed host key fails with `host-key-unverified`
instead of a prompt, and `pin` only ever writes keys it read over a connection the client already trusted. `check` uses
`sudo -n` on every host, the Mac included, so it fails with `sudo-refused` instead of waiting on Touch ID; only `stage`,
`swap`, and `empty` with `--host local` may prompt, because Brett runs those himself at that machine (KTD13).

**KTD13. A remote host verb needs a root login or passwordless sudo (provisional, E1).** Under `BatchMode`, `ssh` has no
terminal to prompt on, and sudo on Debian and macOS keeps its ticket per terminal, so a `sudo -v` in another session
does not carry over. Measured 2026-12-07: the NAS logs in as root; the Pi has `/etc/sudoers.d/010_pi-nopasswd`; the Linux
server's `/etc/sudoers.d` holds only `README`, so Ubuntu's stock rule asks for a password; the Mac's sudo asks for Touch
ID (`config/pam.d/sudo_local`). So the Linux server runs the NAS's and the Pi's host verbs remotely, and the Linux server
and the Mac each run their own with `--host local` (R5.3). Rejected: `ssh -t` with a prompt, because a terminal turns
the private keys `stage` streams into CRLF text; and a NOPASSWD rule for Brett on the Linux server or the Mac, a standing
privilege for a one-time job.

**KTD14. U1 runs on Linux only (provisional, E2).** U1 hands the private key to `ssh-keygen -y` through a pipe.
`ssh-keygen` refuses a key whose file mode has a group or other bit when the caller owns it (`sshkey_perm_ok`,
`authfile.c:96`), and macOS reports a pipe as mode 0660 owned by the caller (XNU `bsd/kern/sys_pipe.c:530-535`), so on
the Mac every derivation would fail. Linux reports a pipe as mode 0600. The Linux server is also the machine whose `op`
runs under the service account. The Mac's host keys reach U1 the way the Pi's do (KTD5): `stage --save-via bigdaddy`
pipes each key over SSH to U1 on the Linux server. Rejected: a mode-0600 temporary file on the Mac, which is the copy on
disk U1 exists to avoid.

### High-Level Technical Design

```text
U1 key-save-1p, U2 hostkey-rotate merged
        │
R0 inventory confirm (check sweep) ─┬─ R1 user keys (3 machines) ─ R2 1P backups ─ R3 GitHub ─ R4 mesh
                                    │                                                            │
                                    │                                  R6 U3 merge + pull (user keys, signing)
                                    │                                                            │
                                    │                                                   R7 verify per machine
                                    │                                                            │
                                    └─ R5.1 pin current RSA on each client                       │
                                       R5.2 U4 merge + pull (HostKeyAlias, RSA-only)             │
                                       R5.3 per host, independently:                             │
                                            stage → pin → swap → prune → empty                   │
R8 Pi to SSH ────────────────────────────────────────────────────────────────────────────────────┤
                                                       R9 retire: GitHub, authorized_keys, disks, GPG
                                                       R10 a pending host returns (any time later)
```

The user-key track (R1 to R4, R6, R7) and the host-key track (R5) are independent until R9. Every step before R9 adds a
key or a line beside the old one, except a host's own swap, which `pin` has already prepared each client for; R9 is the
only step that removes a user's access.

### Assumptions

To verify at execution, each with the step that checks it:

- `op read "op://<vault>/<item>/private key?ssh-format=openssh"` returns an OpenSSH-format private key from an SSH Key
  item (R2, for the Mac's `.pub` export only; the Mac's private keys never leave 1Password).
- `op item create … -` reads the item JSON from stdin, the form the 1password skill records as verified on op 2.34.0;
  R2's first `--dry-run` confirms it on the installed `op` before any real save.
- Unraid's `rc.tailscale restart` brings tailscaled back with Tailscale SSH on (R5.3.4 checks port 22 from each client).
- 1Password's `op-ssh-sign` signs with an RSA key (R7.3; undocumented, so it is a stop condition).
- OpenSSH on the Mac uses an agent key for an `IdentityFile` whose private file is absent and whose `.pub` exists
  (R7.1).
- The router's Dropbear is 2020.79 or newer, so it serves `rsa-sha2-256`; OpenSSH 9.x clients refuse `ssh-rsa` SHA-1
  host signatures (R0, when it is reachable).
- `trash-rm <original path>` empties exactly the entries trashed from that path, in trash-cli 0.17 (the Pi's apt
  package) as in 0.26; on the NAS's FAT32 `/boot`, `trash-put` uses a `/boot/.Trash-0` directory; and on the Mac, a
  file trashed from `/etc` lands in root's home trash, not a `/private/.Trash-0` that `trash-list` never shows (R0.6
  tries all three on a scratch file).
- `uvx --from trash-cli` runs on the NAS from uv's static musl binary, with Python fetched by uv (R0.6).

### Open decisions

- **D4. The ML-DSA path conflicts with S8.** See [ML-DSA path](#ml-dsa-path). Brett noted it; no action now.

D1 to D3 are settled as S11 to S13, the KTD6 override as S14, and D5 (the router has no trash-cli) as S16.

**Provisional decisions from the eng review, pending Brett.** The coordinating session asked that each go ahead on its
recommendation and be marked provisional. Each is applied in the units and runbook above; the evidence and the
alternatives are in [Appendix: Engineering Review](#appendix-engineering-review-plan-eng-review-2026-12-07).

| #   | Decision                                                                                                                                                                                        | Where       |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------- |
| E1  | Host verbs run remotely only with a root login or passwordless sudo (the NAS, the Pi); the Linux server and the Mac run their own with `--host local`.                                          | KTD13, R5.3 |
| E2  | U1 runs on Linux only; the Mac's host keys reach it over SSH through `stage --save-via bigdaddy`, as the Pi's keys already do.                                                                  | KTD14, U2   |
| E3  | U1 takes `--pubkey`, so a key type the Linux server's OpenSSH cannot read (the NAS's ML-DSA hybrid host key) is still saved, its pair checked on the NAS.                                       | U1          |
| E4  | U1 takes `--gpg`, and R9.3 saves the GPG key through it on the Linux server; no separate revocation certificate is stored.                                                                      | U1, R9.3    |
| E5  | U2 reads tailscaled's var root from its arguments, restarts it per platform, refuses only a tailscaled RSA key of its own, and `empty` waits for the restart.                                   | KTD3, U2    |
| E6  | U2 is a controller and three root-side files (`host.sh`, `swap.sh`, `platform.sh`), with `pin` and `prune` in `client.sh`, and writes the `HostKey` line itself; no copy of it under `config/`. | U2          |
| E7  | Root on the Linux server gets trash-cli from apt; the test suites stub trash-cli.                                                                                                               | KTD6, R0.6  |
| E8  | Test seams: `HOSTKEY_ROOT`, `HOSTKEY_KNOWN_HOSTS`, `HOSTKEY_STATE_DIR`; no key-size or date seam; U1 found as a sibling of a copied script tree.                                                | U1, U2      |
| E9  | U2 adds the reasons `unreachable` and `no-pin-cache` and a `--help`; U1 adds `pubkey-mismatch` and a `--help`.                                                                                  | U1, U2      |

---

## Inventory

Fingerprints are shortened to their first four and last three characters; the runbook compares full values with
`ssh-keygen -lf`. Paths for the Mac and the Linux server are under `~` unless marked.

### User and machine keys

| Key                     | Type                          | Fingerprint                          | Private copies                                                     | Registered or authorized                                                                                              |
| ----------------------- | ----------------------------- | ------------------------------------ | ------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| `.ssh/brett_ed25519`    | Ed25519                       | `SHA256:n4Up…Cc4`                    | the Linux server, the Mac, the Pi (files); 1Password Private vault | GitHub auth key 134505888 and signing key 71507 "MBA Signing"; `authorized_keys` on the Linux server, the Pi, the NAS |
| `.ssh/bigdaddy_ed25519` | Ed25519                       | `SHA256:zA54…VYI`                    | the Linux server                                                   | the Mac's `authorized_keys` (its only line)                                                                           |
| `pool_ed25519`          | Ed25519                       | `SHA256:iX48…iX0`                    | the NAS, `/boot/config/ssh/root/`                                  | none found                                                                                                            |
| GPG `BD20F0E3287686F6`  | Ed25519 sign, cv25519 encrypt | `C2A3…86F6`                          | `~/.gnupg` on the Linux server and the Mac                         | GitHub GPG key 4742219, no expiry; signed nothing                                                                     |
| two NAS root keys       | Ed25519                       | `SHA256:cgyf…wQo`, `SHA256:WHiV…xJE` | unknown                                                            | the NAS's root `authorized_keys` (S11)                                                                                |

The NAS keeps root's `authorized_keys` at `/boot/config/ssh/root/authorized_keys`; `/root/.ssh` links to it. The Linux
server runs no ssh-agent. The Mac's agent is 1Password's, serving the Private vault. The Pi has no dotfiles checkout
(`~/dotfiles` is absent and `~/.gitconfig` is a plain file, 2026-12-07), so its git and SSH config are its own.

### Host keys

| Host                  | sshd                                 | Ed25519           | ECDSA P-256       | RSA (bits)             | Other                               |
| --------------------- | ------------------------------------ | ----------------- | ----------------- | ---------------------- | ----------------------------------- |
| the Linux server      | OpenSSH 9.6p1, Tailscale SSH on 22   | `SHA256:EaL2…AzA` | `SHA256:MmMt…AqE` | `SHA256:kGfS…9to` 3072 |                                     |
| the Pi                | OpenSSH 9.2p1, Tailscale SSH on 22   | `SHA256:W4OR…2xc` | `SHA256:Eblf…5CY` | `SHA256:4Hy5…Ze0` 3072 |                                     |
| the NAS               | OpenSSH 10.4p1 on 5922, Tailscale 22 | `SHA256:byJF…Ffc` | `SHA256:mdSW…sRE` | `SHA256:h//8…cxg` 3072 | `mldsa44_ed25519` `SHA256:uQDc…hWY` |
| the Mac               | OpenSSH 10.3p1 (launchd)             | `SHA256:bopx…BIA` | `SHA256:YPBu…Kqk` | `SHA256:Ro6T…0JU`      | no Tailscale SSH (no `sshHostKeys`) |
| the router            | Dropbear (version unknown)           | unreachable       | unreachable       | unreachable            | pending (S12): R0, else R10         |
| the second LAN server | unknown                              | unreachable       | unreachable       | unreachable            | pending (S12): R0, else R10         |

The NAS's ML-DSA hybrid key comes from a version where the algorithm is experimental, and no client here can use it
(9.6p1, 9.2p1, 10.2p1, 10.3p1). It is retired with the rest, and the [ML-DSA path](#ml-dsa-path) makes a new one.

### Client `known_hosts`

| Client           | Ed25519 | ECDSA | RSA | Notes                                                                                |
| ---------------- | ------- | ----- | --- | ------------------------------------------------------------------------------------ |
| the Linux server | 11      | 2     | 2   | 12 lines hashed; owned hosts known by Ed25519 only; `github.com` has all three types |
| the Mac          | 11      | 2     | 3   |                                                                                      |
| the Pi           | 0       | 1     | 0   | no `github.com` line; R0 names the host the ECDSA line is for                        |
| the NAS          | 3       | 0     | 0   | its own key is authorized nowhere found, so these lines are likely stale (R0)        |

Client settings in effect on the Linux server (`ssh -G`): `updatehostkeys true`, `hashknownhosts yes`, `checkhostip no`.

---

## Implementation Units

Each unit is one PR to `dev`, sized for one review round. U1 and U2 change nothing live, and are the first build
(S15). U3 and U4 edit the
git-crypt-encrypted SSH config and `allowed_signers`, so their commit and PR text names what changed by role only.

### U1. `scripts/key-save-1p.sh`: save a key to 1Password and verify it

**Touches:** `scripts/key-save-1p.sh` (new, executable), `tests/key-save-1p.bats` (new), `AGENTS.md` (one paragraph).

**Goal:** one command that stores a key in `secrets-dev` with the conventions of S6, then reads the stored copy back and
checks its fingerprint, without a private key reaching an argv, an environment variable, or a file.

**Runs on Linux only (KTD14).** On any other OS it exits 3 with `unsupported-platform` before it reads stdin. The Linux
server is the one machine that runs it; the Pi's and the Mac's keys reach it over SSH (KTD5, KTD13).

**Interface:**

```text
scripts/key-save-1p.sh --role <login|signing|host|machine|authorized> --machine <name> --path <path>
                       [--retired] [--public | --gpg] [--pubkey '<public key line>'] [--dry-run] < input
scripts/key-save-1p.sh --help
```

| Mode       | Stdin                                                                         | Derives                                                                          | Stores                                                                                       |
| ---------- | ----------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| default    | a private key in any format the local `ssh-keygen -y` reads (OpenSSH or PEM)  | the public line, with `ssh-keygen -y -P '' -f /dev/stdin`                        | `private key` (concealed), `public key`, `fingerprint`, `key type`, `machine`, `path` (text) |
| `--public` | one `authorized_keys` line, options allowed                                   | nothing                                                                          | the full line as `public key`; no `private key`                                              |
| `--gpg`    | an ASCII-armored secret-key export (`gpg --export-secret-keys --armor <fpr>`) | the fingerprint, with `gpg --show-keys --with-colons` on stdin (no keyring used) | the armored block as `private key`, `fingerprint`, `key type`, `machine`, `path`             |

- `--pubkey <line>` (default mode only) is the public line the caller read beside the key. When the local `ssh -Q key`
  lists its type, the derived line must match it (`pubkey-mismatch`). When it does not, as for the NAS's
  `ssh-mldsa44-ed25519` key under OpenSSH 9.6p1, stdin must be a whole unencrypted `openssh-key-v1` block whose body
  holds the line's key blob (else `not-a-private-key` or `pubkey-mismatch`), the line is stored as given, and the notes
  say the pair was checked on `<machine>` by that machine's own `ssh-keygen`; U2's `stage` makes that check before it
  sends a host key (E3).
- Fingerprint: `SHA256:` and the unpadded base64 of the SHA-256 of the line's decoded key blob (`base64 -d`,
  `openssl dgst -sha256 -binary`), which equals what `ssh-keygen -l` prints and works for a type the local OpenSSH does
  not know. `--gpg` uses the 40-hex `fpr` record. `key type` is the line's type token (`ssh-rsa`, `ssh-ed25519`, …), or
  `openpgp <algo>/<bits>` from the `sec` record.
- The key is read once into an unexported shell variable and handed to each consumer as `printf '%s\n' "$key" | …`. No
  here-string and no heredoc: bash before 5.1 writes both to a temporary file.
- Title: `SSH Key - <role> <basename of --path> (<machine>)`; with `--gpg`,
  `GPG Key - <role> <last 16 hex of the fingerprint> (<machine>)`; with `--retired`, prefixed `RETIRED -`. Tags: `ssh`
  (or `gpg`), `<machine>`, and `retired` with `--retired`.
- Notes: what the key does (from `--role`), where it was installed (`--machine`, `--path`), the date saved, and with
  `--retired` the retired date and `Purge after: <YYYY-MM-DD six months on>`. No em dash anywhere.
- Category Secure Note; vault `secrets-dev`, set in one constant at the top of the script.
- Write: `jaq -n --rawfile k /dev/stdin` builds the item JSON, category and title included, which is piped to
  `op item create --vault <vault> --tags <tags> --format json -`; only the vault, the tags, and the format reach `op`'s
  argv. R2's first `--dry-run` confirms this `op` reads the piped JSON (Assumptions).
- Read-back: `op read "op://<vault>/<id>/private key"` piped into `ssh-keygen -y -P '' -f /dev/stdin`, and the
  fingerprint of the line it derives compared with the one derived from stdin. For a type the local `ssh -Q key` does
  not list, this `ssh-keygen` cannot read the key, so the stored copy's SHA-256 is compared with stdin's instead, each
  with its trailing newlines ignored; stdin must then be a whole unencrypted `openssh-key-v1` block that holds the
  `--pubkey` blob, as the `--pubkey` bullet says, so a key cut short fails as `not-a-private-key` before `op` runs. `--public` reads back the
  `public key` field, and `--gpg` pipes the `private key` field into `gpg --show-keys`. The key read back passes only
  through pipes, never an argv, an environment variable, a file, or any output.
- Success prints `saved: <fingerprint> <item id> <title>` on stdout and exits 0. `--dry-run` passes `--dry-run` to
  `op item create`, prints the JSON with the private key replaced by `<redacted>` and `dry-run: <fingerprint> <title>`,
  and reads nothing back. `--help` prints the usage, the modes, and the reasons on stdout and exits 0.

**Errors (KTD10):** `ERROR: <reason>: <message>` on stderr, then a `changed:` and a `next:` line. No message includes
stdin or key material.

| Reason                 | Exit | When                                                                                                                                                                                                                                                                                                                                        | `changed:`                                                                           | `next:`                                                                |
| ---------------------- | ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ---------------------------------------------------------------------- |
| `bad-usage`            | 2    | a missing or unknown flag, a flag given as another's value, two input modes, an unknown role, `--pubkey` with `--public` or `--gpg`, a `--pubkey` that is not a public key line, a `--machine` outside `[A-Za-z0-9._-]` (it becomes a tag), an em dash in `--path` or `--pubkey`, a terminal on stdin                                       | nothing                                                                              | the usage, on stderr                                                   |
| `unsupported-platform` | 3    | not Linux                                                                                                                                                                                                                                                                                                                                   | nothing                                                                              | run it on the Linux server, piping the key there                       |
| `not-a-private-key`    | 3    | `ssh-keygen -y` cannot read stdin, or for a type unknown here stdin is not a whole unencrypted `openssh-key-v1` block; `gpg` cannot read all of stdin as a secret key, or it does not end with its END line; or `--public` stdin is not one `authorized_keys` line. Names `--public` for a public line and `--gpg` for armored PGP on stdin | nothing                                                                              | the mode that fits stdin                                               |
| `pubkey-mismatch`      | 3    | `--pubkey` differs from the derived line, or for a type unknown here its key blob is not in stdin's key                                                                                                                                                                                                                                     | nothing                                                                              | re-read the `.pub` beside the key                                      |
| `op-missing`           | 3    | no `op` on `PATH`                                                                                                                                                                                                                                                                                                                           | nothing                                                                              | the install line                                                       |
| `op-save-failed`       | 1    | `op item create` fails, its message carried, or returns no item id; or the read-back `op read` fails after it                                                                                                                                                                                                                               | nothing, `an item titled '<title>' may exist in secrets-dev`, or `created item <id>` | rerun, the `op item list` that finds a copy, or the `op read` to retry |
| `fingerprint-mismatch` | 1    | the read-back fingerprint differs                                                                                                                                                                                                                                                                                                           | `created item <id>`                                                                  | `op item delete <id> --vault secrets-dev --archive`, then rerun        |
| `internal`             | 1    | the `ERR` trap (`set -Eeuo pipefail`), with the command and line                                                                                                                                                                                                                                                                            | as far as it got                                                                     | rerun                                                                  |

**Tests (`tests/key-save-1p.bats`, `# run-tests: parallel`):** `setup_file` calls `require_linux` from
`tests/lib/platform.bash`. It makes throwaway keys with real `ssh-keygen` (RSA-2048 and Ed25519 without a passphrase,
one RSA key with a passphrase) and a GPG secret key with
`gpg --homedir "$BATS_FILE_TMPDIR/gnupg" --batch --passphrase '' --quick-gen-key …`. It passes `--homedir` because the
core-env guard fails a `GNUPGHOME=` assignment, and `teardown_file` stops that home's agent with
`gpgconf --homedir … --kill gpg-agent`. It writes three stubs once, ahead of `PATH`: `op` records its argv and stdin,
answers `item create` with `{"id":"stubid"}`, answers `read` from a file the test names, and fails with a message when
told; `date` returns a fixed day; `ssh` answers `-Q key` from a list. Cases:

- default mode: `op`'s argv never holds the key's base64 body, and its stdin JSON does; title, tags, field names and
  types; the `saved:` line.
- `--retired`: the `RETIRED -` prefix, the `retired` tag, and `Purge after:` six months after the stub's day.
- no stderr line from any error case below holds the base64 body.
- the script contains no here-string or heredoc (`grep`), since the core-env guard rules out a test that resets
  `TMPDIR`.
- the fingerprint function equals `ssh-keygen -lf` for the RSA and the Ed25519 key.
- `--public` with an options-prefixed Ed25519 line stores the full line and no `private key` field.
- `--pubkey`: a matching line passes; a different one gives `pubkey-mismatch` with no `op` call; a type missing from the
  stub's `ssh -Q key` list is stored with the note naming the machine that checked the pair.
- `not-a-private-key` for a public line (naming `--public`), for armored PGP without `--gpg`, for garbage, and for the
  passphrase-protected key, which must fail rather than prompt.
- `--gpg`: the fingerprint from `gpg --show-keys`, the `GPG Key - …` title, and the read-back through `private key`.
- `fingerprint-mismatch` when the read-back returns another key: exit 1, naming `stubid`,
  `changed: created item stubid`.
- `op-missing`; `op-save-failed` with `op`'s message and `changed: nothing`; a failed read-back with
  `changed: created item stubid`.
- `unsupported-platform` under `stub_uname` Darwin, before any `op` call.
- `--dry-run`: `<redacted>` in place of the key, `--dry-run` passed to `op`, no read-back.
- `bad-usage` for a missing `--role`, two input modes, and an unknown role; `--help` exits 0.
- no em dash in the JSON.

**Docs:** AGENTS.md gains a short "Keys in 1Password" paragraph under Git Authentication naming the script, the vault,
that it runs on Linux, and the RETIRED convention.

### U2. `scripts/hostkey-rotate.sh`: rotate one host's sshd key

**Touches:** `scripts/hostkey-rotate.sh` (new, executable: flags, transport, and `stage`'s saves),
`scripts/hostkey-rotate/client.sh` (new: `pin` and `prune`, which the controller sources), `scripts/hostkey-rotate/host.sh` (new: the host side's state, `check`, and `stage`), `scripts/hostkey-rotate/swap.sh`
(new: `swap` and `empty`), `scripts/hostkey-rotate/platform.sh` (new: the per-platform code and tailscaled),
`tests/hostkey-rotate.bats` (new), `AGENTS.md` (one section). Nothing under `config/`: the drop-in is one line that
`platform.sh` writes (E6).

**Goal:** the script S7 asks for, plus the client-side steps that keep `known_hosts` in step (KTD2, KTD11).

**Shape (E6).** The controller runs as Brett wherever it is invoked. Every root action lives in
`scripts/hostkey-rotate/`, whose three files the controller streams together to `bash -s` as root on the target: `sudo bash -s -- <verb> …` for `--host local`,
`ssh <alias> bash -s -- …` when the remote login is root, and `ssh <alias> sudo -n bash -s -- …` otherwise; `client.sh`
runs in the controller's own shell. The root side
owns every file under `/etc/ssh` and `/boot/config/ssh`, the marker, the record, and root's trash; the controller owns
1Password (through U1), `known_hosts`, and the pin cache. On the Mac `sudo`'s `secure_path` resolves `bash` to
`/bin/bash` 3.2, so those files use no bash 4 construct; `tests/bash-version-guard.bats` already fails a script that
uses one without the guard block. Each file is held to the 200-line review trigger.

**Interface:**

```text
scripts/hostkey-rotate.sh check --host <alias|local>
scripts/hostkey-rotate.sh stage --host <alias|local> [--save-via <alias>]
scripts/hostkey-rotate.sh pin   --host <alias> [--print] [--new-only]
scripts/hostkey-rotate.sh swap  --host <alias|local>
scripts/hostkey-rotate.sh empty --host <alias|local>
scripts/hostkey-rotate.sh prune --host <alias>
scripts/hostkey-rotate.sh --help
```

- `--host` is required on every verb, so a missing flag never acts on the wrong host; `local` means this machine, and
  `pin` and `prune` refuse it, since they act on this machine's view of another host.
- A remote host verb needs a root login or passwordless sudo (KTD13). The controller runs `ssh <alias> id -u`, then
  `ssh <alias> sudo -n true` when that is not 0, and stops with `sudo-refused` naming `--host local` on that host.
  `check` uses `sudo -n` locally too, and its `next:` on `sudo-refused` is `sudo -v`, then the same command.
- Every `ssh` the controller runs passes `-o BatchMode=yes -o StrictHostKeyChecking=yes` (KTD12). Exit 255 with
  `Host key verification failed` or `REMOTE HOST IDENTIFICATION HAS CHANGED` on stderr is `host-key-unverified`; any
  other exit 255 is `unreachable`.

**States.** `check` and each verb's precondition read the state from files on the host:

| State      | Files on the host                                                                                                                                                                                                | `next:`                              |
| ---------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------ |
| `original` | no `.retired` and no record, and not `staged`: no `ssh_host_rsa_key.new` yet, or a `stage` that stopped part way (a marker, or a `.new` key not yet in it), so the rerun resumes                                 | `stage`                              |
| `staged`   | `ssh_host_rsa_key.new` (RSA, 4096 bits or more) and its `.pub`; the marker `/etc/ssh/hostkey-rotate.saved` (root, 0600) with a `saved <fingerprint> <path>` line per old key file and a `new <fingerprint>` line | `pin`, then `swap`                   |
| `swapping` | `ssh_host_rsa_key.retired` and its `.pub`: a swap stopped part way                                                                                                                                               | `swap`, which resumes                |
| `swapped`  | the record `/etc/ssh/hostkey-rotate.trashed` (root, 0600)                                                                                                                                                        | `empty`, once the served test passes |
| `rotated`  | none of the above, and the served test passes                                                                                                                                                                    | none; exit 0                         |
| `drift`    | an `ssh_host_rsa_key.new` that is not an RSA key of 4096 bits or more, with a `problem:` line naming it                                                                                                          | trash it as root, then `stage`       |

The **served test**: `sshd -T` lists exactly one `hostkey`, `/etc/ssh/ssh_host_rsa_key`, an RSA key of 4096 bits or
more; `ssh-keyscan -p <port> 127.0.0.1` for each `port` that `sshd -T` lists returns that key and no other; and, when a
`tailscaled` process runs, its var root holds no `ssh/ssh_host_rsa_key`, and in state `swapped` tailscaled started after
the record was written (`ps -o etimes=` against the record's mtime). On Unraid, `/boot/config/ssh/ssh_host_rsa_key`
also holds `/etc/ssh`'s key and `/boot/config/ssh/sshd_config` holds the `HostKey` line, since the next boot copies the
flash over `/etc/ssh`. Key files the OS regenerates are listed as `unserved` and never fail the test.

**Tailscale (E5).** The var root comes from the oldest `tailscaled` process's arguments (`pgrep -xo tailscaled`, then
`ps -o args= -p`): the `--statedir` or `-statedir` value; else the directory of an absolute `--state` or `-state` path
when that directory is named `tailscale` (any case); else `/var/lib/tailscale` when neither flag is given; else none,
and `check` reports the own-key test as not applicable. Measured 2026-12-07: the Linux server and the Pi run
`--state=/var/lib/tailscale/tailscaled.state`, the NAS `-statedir /boot/config/plugins/tailscale/state`, and the Mac
runs no `tailscaled`. Clients ask for RSA alone, so only an RSA key of its own matters: `tailscale-own-keys` fires for
`<var root>/ssh/ssh_host_rsa_key` and nothing else.

**Verbs:**

- **`check`** (host, read-only, `sudo -n`): the lines of the sample below, ending with `state:` and `next:`. Exit 0 only
  in state `rotated`, 1 otherwise; a state is its answer, so it prints no reason line.
- **`stage`** (host and controller). Refuses on Dropbear (`unsupported-sshd`), on a tailscaled RSA key of its own
  (`tailscale-own-keys`), and in any state but `original` or `staged` (`wrong-state`, with that state's `next:`;
  provisional). `host.sh keys` lists each `ssh_host_*_key` (on
  Unraid also each `/boot/config/ssh/ssh_host_*_key`) with its type, fingerprint, and `.pub` line, after the host's own
  `ssh-keygen -y` confirms the pair. For each key not yet in the marker, the controller streams the private key
  (`sudo cat` locally, `ssh <alias> [sudo -n] cat` remotely) into
  `key-save-1p.sh --retired --role host --machine <alias> --path <path> --pubkey '<line>'`, and after its `saved:` line
  runs `host.sh mark <fingerprint> <path>`, so a rerun saves nothing twice. With `--save-via <alias>`, each key goes to
  `ssh <alias> ~/dotfiles/scripts/key-save-1p.sh …` instead; on macOS `stage` requires it (`bad-usage` without it),
  because U1 runs on Linux only. Last, `host.sh stage` generates `/etc/ssh/ssh_host_rsa_key.new` with
  `ssh-keygen -q -t rsa -b 4096 -N '' -C '' -f …`, or keeps one already there of 4096 bits or more, and writes the `new`
  line. For `--host local`, `<machine>` is `hostname -s` in lower case. Prints a `saved: … (<path>)` line for each key
  it saves, the old and new fingerprints, its `changed:` list, and the `pin` commands.
- **`pin`** (client, no sudo, over a connection the client already trusts). The first time for a host, caches every
  `/etc/ssh/ssh_host_*_key.pub` line in
  `${HOSTKEY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/hostkey-rotate}/<A>.old`. Then reads
  `/etc/ssh/ssh_host_rsa_key.pub` and, when present, `ssh_host_rsa_key.new.pub`, and appends `<A> ssh-rsa <blob>` to
  `${HOSTKEY_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}` for each not already there. `--print` writes the lines to stdout and
  changes nothing; `--new-only` writes only the staged key's line, or the current key's when none is staged, and refuses
  with `not-staged` when that key is under 4096 bits. The host is the untrusted party: each key it names must be one
  `ssh-rsa` line, and its current key one that `ssh-keyscan` returns from the hostname and port `ssh -G` gives `<A>`;
  otherwise `host-output-invalid`, and nothing is written (provisional). The cache keeps only the `.pub` lines
  `ssh-keyscan` returns, and is written only while the host has a staged key or a current key under 4096 bits, so a
  `pin` after the swap caches nothing.
- **`swap`** (host), in state `staged`, or `swapping`, which resumes:
  1. Refuses unless every old key file's fingerprint is in the marker (`old-keys-not-saved`, naming the file).
  2. `cp -p` the current RSA pair to `ssh_host_rsa_key.retired` and `.retired.pub`.
  3. `mv` the staged pair over `ssh_host_rsa_key` and its `.pub`, public half first, so the private path always holds a
     valid RSA key.
  4. On Unraid, `cp -p` the new pair into `/boot/config/ssh/`. Writes the platform's
     `HostKey /etc/ssh/ssh_host_rsa_key` line (table below).
  5. `sshd -t` (else `sshd-config-invalid`); `sshd -T` lists that one `hostkey` (else `extra-hostkey`, naming the
     others); reloads; the read-back half of the served test (else `readback-mismatch`). Each failure renames `.retired`
     back, removes the line, reloads, and exits 1 with `changed: nothing`.
  6. Writes the record whole before anything is trashed: a `<fingerprint> <path>` line for each old key file and its
     `.pub`, the `.retired` pair, and the marker (`-` in place of its fingerprint). Then `trash-put`s each as root,
     schedules the tailscaled restart (table below), and prints the new fingerprint and the `changed:` list.

  Rerun in state `swapping`, it compares `ssh_host_rsa_key`'s fingerprint with the marker's `new` line: equal means the
  rename happened, so it continues from step 4, and otherwise from step 3. Rerun in state `swapped`, it trashes each
  recorded path that still holds its recorded fingerprint, and lists one that holds another key as `regenerated`.
- **`empty`** (host, S14's separate step). Refuses unless the state is `swapped` and the served test passes
  (`not-swapped`). Runs `trash-rm <path>` for each path in the record, then checks each: a path on disk that still
  holds its recorded fingerprint (or, for the marker, exists at all), or a line naming it in `trash-list`, is
  `trash-not-empty`, which names every one left. A path that holds another key is one the OS regenerated: it passes and
  is listed as `regenerated` (provisional). Then trashes and empties the record the same way.
- **`prune`** (client). Refuses while the host still serves a key in the cache (`not-swapped`), and when there is no
  cache (`no-pin-cache`). Removes from `known_hosts` each of `<A>`'s own lines, hashed or plain, as `ssh-keygen -F`
  finds them, whose key blob is in the cache, but no marker line (`@revoked`, `@cert-authority`), since `ssh-keyscan`
  does not prove the host holds a key it offers. It writes through a temporary file in the same directory renamed over
  `known_hosts`, then deletes the cache.

**Platforms (`platform.sh`):**

| Platform, detected by                           | `HostKey` line                                                                                                                                                                                      | Reload                                                                                      | tailscaled restart                                                                              | trash-cli as root                        |
| ----------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- | ---------------------------------------- |
| Debian family: `/etc/os-release` names `debian` | drop-in `/etc/ssh/sshd_config.d/10-hostkey-rsa.conf`, read first by the stock `Include`                                                                                                             | `systemctl reload ssh.service` when active; socket activation starts it with the new config | `systemd-run --on-active=5 --unit=hostkey-rotate-tailscaled-<pid> systemctl restart tailscaled` | `trash-put` on root's `PATH` (apt, R0.6) |
| Unraid: `/etc/unraid-version`                   | inserted before the first `Match` (at EOF when none) in `/boot/config/ssh/sshd_config` and `/etc/ssh/sshd_config`; `rc.sshd`'s `sshd_build` edits only `Port`, `ListenAddress`, and `AddressFamily` | `/etc/rc.d/rc.sshd reload`                                                                  | `setsid sh -c 'sleep 5; /etc/rc.d/rc.tailscale restart' </dev/null >/dev/null 2>&1 &`           | `/root/.local/bin/uvx --from trash-cli`  |
| macOS: `uname -s` is `Darwin`                   | the same drop-in; `sshd_config` includes `sshd_config.d/*` ahead of Apple's `100-macos.conf`                                                                                                        | none: launchd starts `sshd` per connection                                                  | none: no `tailscaled`                                                                           | `/opt/homebrew/bin/uvx --from trash-cli` |
| anything else                                   | `unsupported-platform`; a host with `dropbear` and no `sshd` is `unsupported-sshd`                                                                                                                  |                                                                                             |                                                                                                 |                                          |

A verb that trashes and finds no trash-cli stops with `trash-missing` and the install line, before it changes anything.
The OS regenerates missing default host keys (Debian's postinst, macOS's `sshd-keygen-wrapper`, Unraid's `rc.sshd`
`ssh-keygen -A`, which also copies them back to the flash). The `HostKey` line keeps those files unserved, and `check`
lists them as such.

**Sample `check` output** (the shape the tests hold it to; values illustrative):

```text
host: raspberry (Linux, debian, OpenSSH_9.2p1)
hostkey: /etc/ssh/ssh_host_rsa_key RSA 4096 SHA256:…  (only HostKey in sshd -T)
served on 5922 (sshd): RSA 4096 SHA256:…
tailscale: var root /var/lib/tailscale, own RSA key: none, started after swap: yes
unserved: /etc/ssh/ssh_host_ed25519_key ED25519 (not served; harmless)
trash-cli: trash-put 0.17.1.14
state: swapped
next: scripts/hostkey-rotate.sh empty --host raspberry (ready: the served test passes)
```

**Errors (closed set, KTD10):** each prints `changed:` and a `next:` line with the command that resolves it.

| Reason                 | Exit | Verbs                                                                                                                                                      |
| ---------------------- | ---- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bad-usage`            | 2    | any: no `--host`, `local` on `pin` or `prune`, an unknown verb or flag, `stage` on macOS without `--save-via`                                              |
| `sudo-refused`         | 3    | `check`, `stage`, `swap`, `empty`                                                                                                                          |
| `host-key-unverified`  | 3    | any remote call                                                                                                                                            |
| `unreachable`          | 1    | any remote call                                                                                                                                            |
| `unsupported-platform` | 3    | `check`, `stage`, `swap`, `empty`                                                                                                                          |
| `unsupported-sshd`     | 3    | `stage`, `swap`                                                                                                                                            |
| `tailscale-own-keys`   | 3    | `stage`, `swap`                                                                                                                                            |
| `wrong-state`          | 3    | `stage`, in a state past `staged` (provisional)                                                                                                            |
| `not-staged`           | 3    | `swap`, `pin --new-only`                                                                                                                                   |
| `old-keys-not-saved`   | 3    | `swap`                                                                                                                                                     |
| `not-swapped`          | 3    | `empty`, `prune`                                                                                                                                           |
| `host-output-invalid`  | 1    | `pin`, `prune`: a key line that is not one `ssh-rsa` key, a current key `ssh-keyscan` does not return, or a `.pub` the ssh login cannot read (provisional) |
| `no-pin-cache`         | 3    | `prune`                                                                                                                                                    |
| `trash-missing`        | 3    | `swap`, `empty`                                                                                                                                            |
| `sshd-config-invalid`  | 1    | `swap`                                                                                                                                                     |
| `extra-hostkey`        | 1    | `swap`                                                                                                                                                     |
| `readback-mismatch`    | 1    | `swap`                                                                                                                                                     |
| `trash-not-empty`      | 1    | `empty`                                                                                                                                                    |
| `save-failed`          | 1    | `stage`, carrying U1's reason and message                                                                                                                  |
| `internal`             | 1    | any: the `ERR` trap under `set -Eeuo pipefail`, with the command and line                                                                                  |

**Test seams:** `HOSTKEY_ROOT` prefixes every absolute path the root side reads or writes (`/etc/ssh`, `/boot/config/ssh`,
`/etc/os-release`, `/etc/unraid-version`, `/etc/rc.d`, the tailscaled var root) and is empty in production.
`HOSTKEY_KNOWN_HOSTS` and `HOSTKEY_STATE_DIR` stand in for the client paths, because the core-env guard
(`scripts/core-env-guard.sh`) fails a test that resets `HOME` or an `XDG_*` variable. Nothing lowers the key size.

**Tests (`tests/hostkey-rotate.bats`, `# run-tests: parallel`):**

- `setup_file` copies `hostkey-rotate.sh` and `hostkey-rotate/` into `BATS_FILE_TMPDIR/scripts/`, with a stub
  `key-save-1p.sh` beside them that records its argv and stdin and prints a `saved:` line, so the suite needs no seam
  for U1's path. It builds one sandbox root per platform (Debian, Unraid, macOS) holding real `ssh-keygen` keys: an
  Ed25519, an ECDSA, and an RSA-1024 old set, and one RSA-4096 key made once for the tests that start from `staged`.
  Each test copies the sandbox it needs with `cp -R`.
- Stubs, written once with `chmod 555`, ahead of `PATH`: `sudo` (records its arguments, runs the rest without `-n`,
  refuses when `SUDO_STUB_REFUSE` is set); `ssh` (records every `-o`, answers `id -u` from `SSH_STUB_UID`, runs the
  remote command locally with `HOSTKEY_ROOT` exported, fails as `SSH_STUB_FAIL` says); `sshd` (`-t` reads a fail flag,
  `-T` prints `hostkey` and `port` lines from the sandbox's config); `ssh-keyscan` (prints the `.pub` of each `hostkey`
  that `sshd -T` reports, or an override file); `systemctl`; `systemd-run`; `setsid` (records and returns, so no
  detached `sleep` outlives a test); `pgrep` and `ps` (a tailscaled pid, its arguments, and its `etimes` from
  variables); `rc.sshd` and `rc.tailscale` inside the Unraid sandbox root; and `trash-put`, `trash-list`, `trash-rm`,
  and `uvx` over one index in `BATS_TEST_TMPDIR`, because CI and the Mac have no trash-cli; the real one is checked on
  each host at R0.6. `uname` goes through `stub_uname`.
- Cases:
  - `check`: each state's layout prints its `state:` and `next:`; exit 0 only for `rotated`; a tailscaled RSA key under
    a `--state=` var root and under a `-statedir` one fails it, and an Ed25519 key of its own does not; every `sudo`
    call carries `-n`; `SUDO_STUB_REFUSE` gives `sudo-refused`, with `sudo -v` locally and `--host local` remotely; a
    root login (`SSH_STUB_UID=0`) runs no `sudo`.
  - transport: every `ssh` call carried both options; `Host key verification failed` gives `host-key-unverified`; a
    refused connection gives `unreachable`.
  - `stage`: every old key reaches the U1 stub with `--retired --role host --pubkey`, never in its argv, and is marked;
    a rerun saves nothing twice; a U1 failure gives `save-failed` with the marked items in `changed:`, and the rerun
    finishes; Dropbear and a tailscaled RSA key of its own are refused; on macOS it needs `--save-via`, and with it each
    key goes through `ssh <alias>`; one test generates a real RSA-4096 key, listed in `tests/slow-tests.tsv` if it runs
    over the budget.
  - `pin`: alias lines for the current and the staged key, once each across reruns; the cache written once; `--print`
    leaves `known_hosts` alone; `--new-only` writes only the staged line.
  - `swap`: refuses an unsaved key file; on Debian it writes the drop-in, reloads through `systemctl`, trashes and
    records every old file, and calls `systemd-run --on-active=5`; it rolls back on an `sshd -t` failure, on a second
    `hostkey`, and on a read-back mismatch, leaving the old pair and no drop-in; it resumes from a `swapping` layout on
    either side of the rename; on Unraid it edits both configs before the first `Match`, writes the pair into
    `/boot/config/ssh`, trashes the old flash copies, and restarts through `setsid` and `rc.tailscale`; on macOS it
    writes the drop-in, reloads nothing, and trashes through `uvx`; `trash-missing` changes nothing.
  - `empty`: refuses before the served test passes and before tailscaled restarted after the record; then leaves no
    recorded path on disk or in the trash index, and the state `rotated`; `trash-not-empty` when the stub keeps an
    entry.
  - `prune`: removes hashed and plain lines by key blob, keeps other hosts' lines and the new alias line, and deletes
    the cache; refuses while the host serves a cached key, and without a cache.
  - usage: no verb runs without `--host`; `local` on `pin` or `prune`, an unknown verb, and an unknown flag give
    `bad-usage`; `--help` exits 0; a stub failing outside a named check gives `internal` with its line, `changed:`, and
    `next:`.

**Docs:** an AGENTS.md section "SSH Host Keys (`scripts/hostkey-rotate.sh`)" under System-Level config, in the shape of
the sysctl and PAM sections: the `HostKey` line it writes per platform, the six verbs and where each runs, that Brett
runs them, that a host's own key regeneration is harmless, and the reasons.

### U3. User keys and signing switch

**Gate:** R1 to R4 done for all three dev machines: each machine's two keys exist and are backed up, both are registered
on GitHub, and every login key is in every other host's `authorized_keys`.

**Changes:**

- `stow/ssh/dot-ssh/config` (encrypted): every `IdentityFile ~/.ssh/brett_ed25519` and `~/.ssh/bigdaddy_ed25519` becomes
  `~/.ssh/brett_auth_rsa`, with `IdentitiesOnly yes` kept; the owned hosts that default to Tailscale SSH gain the same
  line, so their LAN routes authenticate under the mesh.
- `stow/git/dot-gitconfig`: `user.signingkey = key::ssh-rsa <the Mac's brett_sign_rsa public key>`. Git's docs mark the
  bare `ssh-` literal as deprecated in favour of `key::`.
- `config/git/local.linux`: `signingkey = ~/.ssh/brett_sign_rsa`.
- `stow/git/dot-config/git/allowed_signers` (encrypted): the old line is replaced by three, one per machine's signing
  key, each `<principal> namespaces="git" ssh-rsa …`.
- `scripts/stow-deploy`: the SSH check reads `ssh -G -F "$TARGET/.ssh/config"`, accepts an `IdentityFile` whose `.pub`
  exists when the private file does not (the Mac), and its warning names `brett_auth_rsa`.
- Docs: AGENTS.md "SSH key convention", "Git Signing", and the Cross-Platform bullet; README's secrets list and SSH
  bullets; BOOTSTRAP gains a "Generate this machine's keys" step pointing at the runbook's R1 commands.

**Tests:**

- `tests/ssh-config.bats`: every public alias (`bigdaddy`, `bd-tunnel`, `bd-dev`, `raspberry`, `pool`, `bretts-air`) and
  `github.com` resolve `identityfile ~/.ssh/brett_auth_rsa` and nothing else; no name in `named_hosts` resolves an
  `IdentityFile` ending `_ed25519`. Skips on ciphertext, as now.
- `tests/op-ssh-sign-wrapper.bats`: on Linux, a commit in a scratch repo signed through the wrapper with a throwaway RSA
  key from `setup_file` (`-c gpg.ssh.program=<wrapper>`, which outranks the suite's signing guard) verifies with
  `git verify-commit` against a scratch `allowed_signers`; the stowed gitconfig's `user.signingkey` starts
  `key::ssh-rsa` and `ssh-keygen -lf` reports 4096 bits.
- A test for the stowed `allowed_signers`: every line is `ssh-rsa`, 4096 bits, with `namespaces="git"`; skips on
  ciphertext.
- `tests/stow-deploy-*.bats`: with a sandbox target whose `.ssh` holds only `brett_auth_rsa.pub`, the SSH check passes;
  with neither file, it warns naming `brett_auth_rsa`.

**Solutions docs (published with `sd-commit-doc` by the slot that builds U3):**
`deployment-issues/headless-linux-git-signing-and-hook-guards.md` and `cross-platform-stow-dotfiles-deployment.md` name
the new keys and the per-machine model.

### U4. Host-key pinning in the SSH config

**Gate:** R5.1 done: every client holds an alias line with each in-service host's current RSA key, and the R5.1
preflight connects to every alias under the U4 settings passed as `-o` options.

**Changes (`stow/ssh/dot-ssh/config`, encrypted):** each owned host's `Host` block gains `HostKeyAlias <alias>` (the
alias `pin` wrote) and `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`; `bd-tunnel` and `bd-dev` take
`HostKeyAlias bigdaddy`; `github.com` and `gist.github.com` take the same `HostKeyAlgorithms`. A pending host (S12) is
left untouched until R10.

**Tests (`tests/ssh-config.bats`):**

- The public aliases resolve `hostkeyalias` to their canonical alias (`bigdaddy` for `bd-tunnel` and `bd-dev`) and
  `hostkeyalgorithms rsa-sha2-512,rsa-sha2-256`.
- Every name in `named_hosts` that resolves a `hostkeyalias` also resolves the RSA-only algorithms, which covers the
  hosts the public test cannot name.
- `github.com` and `gist.github.com` resolve the RSA-only algorithms.

### U5. The Pi moves to SSH

No repo change; the steps are R8. The Pi has no dotfiles checkout (`~/dotfiles` is absent and `~/.gitconfig` is a plain
file, 2026-12-07), so R8 sets on the Pi the two settings that move the Linux server and the Mac to SSH: the dotfiles
gitconfig's `url."git@github.com:".insteadOf` and gh's per-host `git_protocol: ssh`. `stow/gh/dot-config/gh/config.yml`
sets `git_protocol: https` globally, and the per-host entry in `hosts.yml` overrides it, so R8 sets the per-host value.
The Pi also needs an SSH config entry for `github.com` naming its new key, and the mesh hosts it reaches.

### U6. Operator runbook

The [Runbook](#runbook) below. Brett runs it; the steps marked "slot" can be handed to an agent slot on the Linux
server.

---

## Runbook

Commands run from the Linux server's `~/dotfiles` unless a step says otherwise. `<router>` and `<lan-server>` stand for
the two aliases in the encrypted SSH config. U1 and U2 are merged and pulled before R0. The in-service hosts are the
ones R0 reaches; the loops below name the four reachable on 2026-12-07.

### R0. Confirm the inventory

1. **Where each host stands**, one screen per host. On the Linux server:
   `sudo -v && for h in local raspberry pool; do scripts/hostkey-rotate.sh check --host "$h"; done`; on the Mac:
   `sudo -v && scripts/hostkey-rotate.sh check --host local` (KTD13). Every host should report `state: original` and
   `next: stage`. Exit 1 here is expected; read the `next:` lines. A `sudo-refused` for the Pi means its passwordless
   sudo is gone: stop and decide how its host verbs get root.
2. 1Password, on the Mac: list the SSH Key items the agent serves
   (`SSH_AUTH_SOCK=~/Library/Group\ Containers/2BUA8C4S2C.com.1password/t/agent.sock ssh-add -l`) and confirm only
   `brett_ed25519` is there.
3. The router and the second LAN server: `ssh <router> 'dropbear -V 2>&1; ls /etc/dropbear'` and
   `ssh <lan-server> 'ssh -V; uname -a'`. Dropbear older than 2020.79 has no `rsa-sha2-256`: stop and decide whether to
   upgrade OpenWrt first. Still unreachable: mark it pending (S12) and carry on; R10 covers its return.
4. The NAS: look for an owner of the two unknown root keys (S11), and confirm nothing uses `pool_ed25519`
   (`grep -rl pool_ed25519 /boot/config`; the NAS's `known_hosts` lines, `ssh-keygen -lf`).
5. The Pi: which host its ECDSA `known_hosts` line is for, and where its current signing config lives
   (`git config --show-origin --get-regexp '^(user.signingkey|gpg)'`).
6. trash-cli on every host (KTD6): on the Linux server and the Pi, `sudo apt install trash-cli`, which root's
   `secure_path` reaches; on the Mac, root runs `/opt/homebrew/bin/uvx --from trash-cli`; on the NAS, copy uv's static
   musl binary
   (`uv-x86_64-unknown-linux-musl.tar.gz` from uv's GitHub release, checksum checked on the Linux server) to
   `/root/.local/bin/uv` and `uvx`. On each host, trash a scratch file, `trash-rm` it by full path, and confirm
   `trash-list` no longer shows it: `check`'s `trash-cli:` line then reports the version.
7. Tailscale SSH: `check` reports no keys in `$TAILSCALE_VAR/ssh` on the Linux server, the Pi, and the NAS.

### R1. Generate each machine's user keys

- **The Mac:** in the 1Password app, Private vault, create two SSH Key items with "Generate", RSA 4096 bits, titled
  `SSH Key - login brett_auth_rsa (bretts-air)` and `SSH Key - signing brett_sign_rsa (bretts-air)`, tags `ssh`,
  `bretts-air`. Save each public key to `~/.ssh/brett_auth_rsa.pub` and `~/.ssh/brett_sign_rsa.pub` from the item's
  public key field.
- **The Linux server:** `ssh-keygen -t rsa -b 4096 -N '' -C 'brett_auth_rsa bigdaddy' -f ~/.ssh/brett_auth_rsa`, and the
  same for `brett_sign_rsa`. Passphrase-free, as today, because signing runs unattended in agent slots.
- **The Pi:** `ssh raspberry "ssh-keygen -t rsa -b 4096 -N '' -C 'brett_auth_rsa raspberry' -f ~/.ssh/brett_auth_rsa"`,
  and the same for `brett_sign_rsa`.

Check: `ssh-keygen -lf <pub>` reports `4096 … (RSA)` for all six.

### R2. Back up the Linux server's and the Pi's keys

```sh
for k in auth sign; do
  role=$([ $k = auth ] && echo login || echo signing)
  scripts/key-save-1p.sh --role "$role" --machine bigdaddy --path "~/.ssh/brett_${k}_rsa" < ~/.ssh/brett_${k}_rsa
  ssh raspberry "cat ~/.ssh/brett_${k}_rsa" |
    scripts/key-save-1p.sh --role "$role" --machine raspberry --path "~/.ssh/brett_${k}_rsa"
done
```

Check: four `saved:` lines, each fingerprint equal to R1's.

### R3. Register on GitHub (web UI, Settings, SSH and GPG keys)

For each machine, add `brett_auth_rsa.pub` as an Authentication Key and `brett_sign_rsa.pub` as a Signing Key, titled
`<machine> login (RSA-4096)` and `<machine> signing (RSA-4096)`. The web UI is the route, because the gh token lacks the
key scopes, and `gh auth refresh` would rewrite `~/.config/gh/hosts.yml`, a stow link into a tracked encrypted file.

Check: `gh api users/brettdavies/keys --jq length` and `gh api users/brettdavies/ssh_signing_keys --jq length` each grew
by three, and each new key's fingerprint is one of R1's.

### R4. Build the `authorized_keys` mesh

Add each machine's `brett_auth_rsa.pub` to `authorized_keys` on every other owned host, leaving old lines in place.
`ssh-copy-id -f -i <pub> <alias>` appends one public key over the current login, and handles Dropbear; copy the Mac's
and the Pi's `.pub` files to the Linux server first (`scp bretts-air:.ssh/brett_auth_rsa.pub /tmp/mac.pub`), since they
are public.

| Host                  | Lines added                   | File                                    |
| --------------------- | ----------------------------- | --------------------------------------- |
| the Linux server      | the Mac's, the Pi's           | `~/.ssh/authorized_keys`                |
| the Mac               | the Linux server's, the Pi's  | `~/.ssh/authorized_keys`                |
| the Pi                | the Mac's, the Linux server's | `~/.ssh/authorized_keys`                |
| the NAS               | all three                     | `/boot/config/ssh/root/authorized_keys` |
| the router            | all three, when reachable     | `/etc/dropbear/authorized_keys`         |
| the second LAN server | all three, when reachable     | `/root/.ssh/authorized_keys`            |

Check, from each machine to each host, with the new key only:
`ssh -o IdentitiesOnly=yes -o IdentityFile=~/.ssh/brett_auth_rsa -o PreferredAuthentications=publickey <alias> true`.
The Tailscale routes accept any tailnet identity, so the check uses the LAN route (port 5922) where one exists.

### R5. Rotate the host keys

**R5.1, pin every client to each host's current RSA key.** On the Linux server and the Mac:
`for h in bigdaddy raspberry pool bretts-air; do scripts/hostkey-rotate.sh pin --host "$h"; done`. For the Pi, from the
Linux server: `for h in bigdaddy pool bretts-air; do scripts/hostkey-rotate.sh pin --host "$h" --print; done | ssh
raspberry 'cat >> ~/.ssh/known_hosts'`. Preflight, on each client, before U4 merges:

```sh
for h in bigdaddy raspberry pool bretts-air; do
  ssh -o BatchMode=yes -o HostKeyAlias="$h" -o HostKeyAlgorithms=rsa-sha2-512,rsa-sha2-256 "$h" true && echo "ok $h"
done
```

Check: one `ok` per host, which is what U4's settings will need.

**R5.2, merge U4**, then `git pull` on the Linux server and the Mac. Check: `ssh -v <alias> true` on each client shows
`kex: host key algorithm: rsa-sha2-512` and the host's current RSA fingerprint.

**R5.3, rotate one host at a time**, in this order: the Pi, the NAS, the Mac, the Linux server. Each host finishes
before the next starts, and any host can stop between steps. `<alias>` below is the `--host` value from this table
(KTD13):

| Host             | Run `stage`, `swap`, `empty` on                     | `--host`                                    |
| ---------------- | --------------------------------------------------- | ------------------------------------------- |
| the Pi           | the Linux server                                    | `raspberry`                                 |
| the NAS          | the Linux server                                    | `pool`                                      |
| the Mac          | the Mac                                             | `local`; `stage` adds `--save-via bigdaddy` |
| the Linux server | the Linux server, inside tmux or over the LAN route | `local`                                     |

1. `scripts/hostkey-rotate.sh stage --host <alias>`. Check: one `saved:` per old key file, and the new fingerprint.
2. Pin the staged key on every client: the R5.1 commands for this host only.
3. `scripts/hostkey-rotate.sh swap --host <alias>`. Five seconds after it ends, tailscaled restarts on that host and
   drops open Tailscale SSH sessions to it, so on the Linux server run it inside tmux or in a session opened over the
   LAN route; the Mac's tunnel LaunchAgent reconnects by itself.
4. Check: `scripts/hostkey-rotate.sh check --host <alias>` reports `state: swapped` and `next: empty … (ready)`, and
   `ssh -v <alias> true` from each client shows the new fingerprint over the tailnet and the LAN.
5. `scripts/hostkey-rotate.sh empty --host <alias>`. Check: `check` exits 0 with `state: rotated`.
6. `scripts/hostkey-rotate.sh prune --host <alias>` on the Linux server and the Mac. On the Pi:
   `ssh raspberry ssh-keygen -R <alias>`, then
   `scripts/hostkey-rotate.sh pin --host <alias> --new-only --print | ssh raspberry 'cat >> ~/.ssh/known_hosts'`.

### R6. Merge U3 and switch signing

1. Merge U3, then `git pull` on the Linux server and the Mac.
2. On the Linux server, edit `~/.config/git/local`: `signingkey = ~/.ssh/brett_sign_rsa`. `stow-deploy` copies the
   template only when the file is absent, so the existing file needs the edit. The Pi switches in R8.

### R7. Verify each machine

| Check                | Command                                                                                     | Pass                                                              |
| -------------------- | ------------------------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| R7.1 login, GitHub   | `ssh -v -T git@github.com 2>&1 \| rg 'Offering\|Authenticated\|Hi '`                        | offers `brett_auth_rsa` RSA with `rsa-sha2-512`, `Hi brettdavies` |
| R7.2 login, mesh     | `ssh -v <alias> true` to every other host                                                   | the machine's own RSA key accepted                                |
| R7.3 signing, local  | in a scratch repo, `git commit --allow-empty -m probe && git log -1 --format='%G? %GF'`     | `G` and the machine's signing fingerprint                         |
| R7.4 signing, GitHub | the next real pushed commit, `gh api repos/<o>/<r>/commits/<sha> --jq .commit.verification` | `verified: true`, `reason: valid`                                 |

On the Mac, R7.3 is the stop condition from the Goal Capsule. The `ssh-rsa` SHA-1 brownout on 2026-12-09 does not touch
these keys, because OpenSSH 9.x and 1Password sign with `rsa-sha2-512`, which R7.1 shows.

### R8. Move the Pi to SSH

The Pi has no dotfiles checkout (U5), so each setting goes on by hand, on the Pi:

1. `git config --global url.git@github.com:.insteadOf https://github.com/` and
   `gh config set -h github.com git_protocol ssh`.
2. `~/.ssh/config` gains a `Host github.com gist.github.com` entry with `User git`,
   `IdentityFile ~/.ssh/brett_auth_rsa`, `IdentitiesOnly yes`, and `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`, and
   one entry per mesh host it reaches, with the same `IdentityFile`, `HostKeyAlias`, and `HostKeyAlgorithms` U4 gives
   the stowed config.
3. Seed `github.com` from GitHub's published keys, not from a first connection, run on the Linux server: `gh api meta
   --jq '.ssh_keys[] | select(startswith("ssh-rsa")) | "github.com " + .' | ssh raspberry 'cat >> ~/.ssh/known_hosts'`.
4. Signing: `git config --global gpg.format ssh`, `user.signingkey ~/.ssh/brett_sign_rsa`, `commit.gpgsign true`, and
   `gpg.ssh.allowedSignersFile ~/.config/git/allowed_signers` holding the three signing lines from U3; remove whatever
   R0.5 found pointing at `brett_ed25519`.
5. Check on the Pi: `git -C <repo> ls-remote origin HEAD` succeeds over SSH, and R7.1 to R7.4 pass.

### R9. Retire

Only after R7 passes on all three machines. Deleting a file here always means: confirm its 1Password copy (the `saved:`
line, or the item's fingerprint field), `trash-put <path>` as the file's owner, then, as a separate command,
`trash-rm <path>`, then check `test ! -e <path>` and that `trash-list` has no line naming it (KTD6). On the Mac and the
NAS the three commands run as `uvx --from trash-cli trash-put` and so on.

1. **Old login key, GitHub:** delete auth key 134505888.
2. **Old signing key, GitHub:**
   1. Backfill: list the commits with
      `gh search commits --author brettdavies --author-date 2023-02-27..2024-12-10 --limit 1000 --json repository,sha`,
      GET each with `gh api repos/<repo>/commits/<sha>`, then GET it again and confirm
      `.commit.verification.verified_at` is set. Slot work; it changes nothing.
   2. Sweep: on the Linux server, the Mac, and the Pi, every repo under `~` (slots and workspace slots included) has no
      local commit signed with `SHA256:n4Up…Cc4` that its upstream lacks:
      `git for-each-ref --format='%(refname:short) %(upstream:short)' refs/heads` then
      `git log <upstream>..<branch> --format='%H %GF'`. Push or re-sign any found.
   3. Delete signing key 71507.
3. **GPG (E4):** on the Linux server, `gpg --export-secret-keys --armor C2A320E9355F7C112C5E0598BD20F0E3287686F6 |
   scripts/key-save-1p.sh --gpg --retired --role signing --machine bigdaddy --path ~/.gnupg`; check that the `saved:`
   line carries that fingerprint. No separate revocation certificate is stored: the saved secret key makes one whenever
   it is needed. If R0 found the key on a keyserver, make one (`gpg --gen-revoke`) and publish it there first. Delete
   GitHub GPG key 4742219. Run `gpg --delete-secret-and-public-key C2A320E9355F7C112C5E0598BD20F0E3287686F6` on the Mac
   and the Linux server, and delete `~/.gnupg/openpgp-revocs.d/C2A320E9355F7C112C5E0598BD20F0E3287686F6.rev` by the
   procedure above where it exists (gpg 2.1 and later write one when they create a key; the Linux server has none).
4. **`authorized_keys`:**
   - Save each of the two unknown NAS lines first (S11), unless R0 found an owner: `ssh pool "grep -F '<base64 body>'
     /boot/config/ssh/root/authorized_keys" | scripts/key-save-1p.sh --public --retired --role authorized --machine pool
     --path /boot/config/ssh/root/authorized_keys`.
   - Remove those two lines and the `SHA256:n4Up…Cc4` line on the NAS, the `SHA256:n4Up…Cc4` line on the Linux server
     and the Pi, and the `bigdaddy_ed25519` line on the Mac. Each edit goes through a copy in the same directory renamed
     over the file, after `ssh-keygen -lf` on the copy lists only the lines that stay.
5. **Private files**, each by the delete procedure above:
   - The Mac: in 1Password, move the `brett_ed25519` SSH Key item from Private to `secrets-dev`, retitle it
     `RETIRED - SSH Key - login and signing brett_ed25519 (shared)`, tag `retired`, and add the notes of S6. Moving it
     out of Private stops the agent offering it. Then delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The Linux server: `scripts/key-save-1p.sh --retired --role machine --machine bigdaddy --path
     ~/.ssh/bigdaddy_ed25519 < ~/.ssh/bigdaddy_ed25519`, then delete `bigdaddy_ed25519` and `brett_ed25519` with their
     `.pub` files. The shared key's 1Password copy is the one moved above.
   - The Pi: delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The NAS: `ssh pool 'cat /boot/config/ssh/root/pool_ed25519' | scripts/key-save-1p.sh --retired --role machine
     --machine pool --path /boot/config/ssh/root/pool_ed25519`, then delete it and its `.pub`.
6. **Check:** `ssh-keygen -lf ~/.ssh/authorized_keys` lists only RSA keys on each host; `gh api users/brettdavies/keys`,
   `ssh_signing_keys`, and `gpg_keys` list only RSA-4096 keys and no GPG key;
   `scripts/hostkey-rotate.sh check --host <alias>` exits 0 for every in-service host; `trash-list` on each host names
   no retired path.
7. **Purge date:** the RETIRED items' notes carry their purge-after date, six months after this step. Add one reminder
   for that date in Brett's own calendar. When it comes, `op item list --vault secrets-dev --tags retired` lists them.

### R10. A pending host returns

For the router or the second LAN server, whenever R0 or a later check reaches it:

1. Save every old key on it to 1Password as RETIRED before touching anything: its host keys (`stage` does this for
   OpenSSH; on Dropbear, convert each `/etc/dropbear/dropbear_*_host_key` with `dropbearconvert dropbear openssh` and
   pipe it to `key-save-1p.sh --retired --role host`), and any user private key found on it.
2. Add the three login keys (R4's row for it).
3. Rotate it: for OpenSSH, R5.1's pin for this host on every client, then R5.3 1 to 6. For the router's Dropbear, by
   hand: `dropbearkey -t rsa -s 4096 -f /etc/dropbear/dropbear_rsa_host_key.new`, pin it on every client, set the UCI
   `dropbear` `keyfile` list to it alone, restart dropbear, check the served key from each client, then delete the old
   key files with `rm` (S16), and prune.
4. Remove the old `SHA256:n4Up…Cc4` line from its `authorized_keys`, and add `HostKeyAlias` and the RSA-only
   `HostKeyAlgorithms` for it to the stowed SSH config in a small PR.

---

## Retirement policy

| Key                       | Leaves GitHub                  | Leaves `authorized_keys` | Leaves disks (trash, then empty) | Why this order                                                      |
| ------------------------- | ------------------------------ | ------------------------ | -------------------------------- | ------------------------------------------------------------------- |
| old login (`n4Up…Cc4`)    | R9.1, after R7 on all machines | R9.4                     | R9.5                             | Removing access last keeps every caller working until its key moved |
| old signing (same key)    | R9.2, after backfill and sweep | n/a                      | R9.5                             | KTD8: verification records persist only once created                |
| GPG `BD20F0E3287686F6`    | R9.3                           | n/a                      | R9.3, both keyrings              | KTD9: it signed nothing                                             |
| `bigdaddy_ed25519`        | never registered               | R9.4, the Mac            | R9.5                             | KTD1: the Linux server's `brett_auth_rsa` takes its job             |
| `pool_ed25519`            | never registered               | none found               | R9.5                             | R0 confirms nothing uses it                                         |
| two unknown NAS root keys | not on GitHub                  | R9.4, public lines saved | no private copy here             | S11                                                                 |
| host keys                 | n/a                            | n/a                      | R5.3 swap, then empty            | S7; every client pinned before its host swaps                       |
| a pending host's keys     | n/a                            | R10.4                    | R10.3                            | S12; saved as RETIRED before any change                             |

Every row is saved to 1Password before its disk copies go, and stays there until its purge-after date.

## Rollback

- **Before R9:** every step only added. Revert U3 or U4 with a revert PR to `dev` and `git pull`; the old keys are still
  registered and authorized, and clients hold a host's old RSA alias line until its R5.3 prune.
- **A failed swap** restores itself (U2). **A swap that succeeded but must be undone, before `empty`:** the old files
  are in root's trash: `trash-restore` them, remove the `HostKey` line U2 wrote, reload, and restart tailscaled; clients
  still hold the old RSA line. **After `empty`:** restore the old files from their RETIRED items with `op read` piped
  into `sudo tee` on the host, then the same steps, and `pin` again.
- **After R9:** restore the old key from its RETIRED item and add it back to GitHub and to `authorized_keys`. Commits
  signed with it keep their verification records whether or not it is re-added.

## ML-DSA path

The move to `ssh-mldsa44-ed25519` waits for three gates, each checked by Brett:

1. GitHub accepts it for authentication and signing (a changelog entry; community discussion 214623 tracks it).
2. 1Password's agent supports it (targeted for Q1 2027), for the Mac.
3. System OpenSSH 10.6p2 or newer on every machine (S8). Today: Ubuntu 24.04 ships 9.6p1, 26.04 10.2p1, macOS 10.3p1,
   Raspberry Pi OS 9.2p1.

**Conflict with S8:** gate 3 waits for an OS release that ships OpenSSH 10.6, likely a year or more away for Ubuntu LTS
and Debian, while gates 1 and 2 may open sooner. Homebrew's `openssh` would clear gate 3 the day they do. S8 stands;
this is the trade it makes.

Tailscale SSH already serves `mldsa44_ed25519` host keys in builds that support them (`hostkeys.go`), so the tailnet
routes need nothing new. When the gates open, the same flow repeats: new keys per machine, U2's verbs with the key type
changed, and a retire pass for the RSA keys.

---

## Verification Contract

- **U1 to U4:** `scripts/run-tests` with the units' suites green, and `pre-push` green. The encrypted-config tests run
  in the unlocked slot, which `pre-push` covers.
- **Runbook:** each step's Check line; R7 per machine; R9.6 as the end state.
- **New tests observed failing first:** each new bats case is run once against the code without its change, and the
  failure is quoted in the PR.

## Definition of Done

- U1 to U4 merged to `dev`, each with its review verdicts in PR comments.
- R0 to R9 run, with R9.6's checks passing, and every RETIRED item's purge-after date in its notes.
- The solutions docs from U3 published.

## Review log

- 2026-12-07 00:07 CST: plan written.
- 2026-12-07 00:12 CST: `/plan-devex-review` started.
- 2026-12-07 00:22 CST: `/plan-devex-review` ended (DX POLISH, run unattended, every question answered from evidence;
  outside voice disabled by config): overall 5/10 to 8/10, two CAP4 and two CAP6 error paths fixed, 12 decisions in its
  ledger, 0 unresolved. Applied: clients pin each host's current RSA key before U4, so hosts rotate one at a time
  (KTD11); the scripts never prompt over SSH or trust a key on first use, and `check` never waits on sudo (KTD12);
  errors name values and what changed, and verbs resume (KTD10); `--host` is required; `check` prints `state:` and
  `next:`; R0 starts with a `check` sweep; R4 uses `ssh-copy-id`; R9 ends with a purge-date reminder. Brett's answers of
  2026-12-07 folded in at the same time: D1 to D3 as S11 to S13, and the KTD6 override as S14 (trash, then `empty`),
  with R10 for a returning host and D5 raised for the router, which has no trash-cli.
- 2026-12-07 00:22 CST: `/plan-eng-review` started.
- 2026-12-07 00:58 CST: `/plan-eng-review` ended (FULL_REVIEW, run unattended, every question answered from evidence;
  outside voice disabled by config): 18 issues, 0 critical gaps, all applied. U1 and U2 rewritten as build specs for the
  first build (S15), with Touches, interfaces, states, reasons, and tests. Host verbs run where root needs no prompt
  (KTD13); U1 runs on Linux only (KTD14), takes `--pubkey` and `--gpg`; U2 is a controller and `host.sh`, reads
  tailscaled's var root, and restarts it per platform; root gets trash-cli from apt; tests stub trash-cli and use seams
  the core-env guard allows. D5 and E1 to E9 are provisional, pending Brett, at the coordinating session's request.
- 2026-12-07 01:02 CST: U1 (PR #556) round 1 started at `8de2454`: `ce-code-review`, `/devex-review`, and `/cso`,
  each on Opus from its own clone of the pushed head.
- 2026-12-07 01:29 CST: U1 (PR #556) round 1 ended. `/cso`: no P0 or P1, one P2 and one P3. `/devex-review`: no P0 or
  P1, three P2 and seven P3, 7/10. `ce-code-review`: one P1, three P2, two P3, "Ready with fixes". The P1 and `/cso`'s
  P2 were the same gap: a key of a type unknown here was checked only for a BEGIN line and read back as its own
  `--pubkey`. The fix reads the stored private key back and requires a whole `openssh-key-v1` block that holds the
  `--pubkey` blob. Every finding is fixed in `dee66a6` and `91384f2`, and the plan text in `a4ea1b7` and this commit.
- 2026-12-07 01:35 CST: U1 (PR #556) round 2 started at `984df2b`: `ce-code-review` on Opus, `base:0f87305`, on the
  P1 fix alone (a key of a type unknown here saved and verified against its own `--pubkey`).
- 2026-12-07 01:53 CST: U1 (PR #556) round 2 ended: "Ready to merge", P1 fixed, three P3. A stored GPG copy gpg
  cannot read now gives `fingerprint-mismatch` rather than `op-save-failed`, the passphrase guard for a type unknown
  here has a test, and the Read-back bullet states the `openssh-key-v1` rule; fixed in `70109dc` and this commit.
- 2026-12-07 02:04 CST: U2 (PR #557) round 1 started at `d4607e7`: `ce-code-review`, `/devex-review`, and `/cso`,
  each on Opus from its own clone of the pushed head.
- 2026-12-07 02:44 CST: U2 (PR #557) round 1 ended. `/devex-review`: 7/10, one P1, three P2, eight P3. `/cso`, a
  manual review because `gstack-cso` refuses a repo that tracks symlinks: one P1, one P2, two P3. `ce-code-review`: one
  P0, three P1, four P2, five P3, "Not ready". The P0 was a staged `.pub` left 0600, so a non-root `pin` silently pinned
  only the old key; the P1s were `pin` trusting the host's output, a silent failure inside `&&` lists on the root side,
  and macOS `empty` missing trash-cli's `/private/etc` records. Every finding is fixed in `39622f8`, `1c7c2c3`,
  `512a014`, and `ff8810a` but devex P3 12, the alias check, which belongs to the runbook (U6). `host-output-invalid`
  (exit 1) is provisional, as the coordinating session decided.
- 2026-12-07 02:46 CST: U2 (PR #557) round 2 started at this commit: `ce-code-review` on Opus, `base:d4607e7`, on the
  round 1 P0 and P1 fixes alone (the staged `.pub`'s mode, `pin`'s checks of the host's output, the `&&` lists and the
  Unraid flash copy, macOS `empty`'s real paths, and `stage`'s `saved:` lines).
- 2026-12-07 03:25 CST: U2 (PR #557) round 2 ended. `ce-code-review`: fixes 1, 3, 4, and 5 hold, fix 2 held in part;
  no P0 or P1, three P2, three P3, "ready with fixes". The P2s were a target with root choosing what `prune` deletes
  (`ssh-keyscan` does not prove possession), a second `internal` error block from `pin`, and step 3 still holding the
  Unraid flash copy; its unproven risk on the Debian tailscaled restart (a fired transient timer keeps its name) was
  real. All six findings and that risk are fixed in `8f5aaa8` and this commit. Left as they are: a host left `swapped`
  with a stale flash key, which only a hand edit or the code before round 1 makes; aliases reached through `ProxyJump`;
  and macOS trash-cli's trash for `/private`, now an R0.6 check on the Mac.
- 2026-12-10 03:00 CST: Brett confirmed D5, the router's `rm` exception; it is settled as S16, and R10 step 3 names it.

## Appendix: Developer Experience Review (plan-devex-review, 2026-12-07)

Run unattended in an agent slot: every question below was answered from the repo, the live hosts (read-only), and
Brett's recorded answers, and each answer is in the decision ledger. Mode: DX POLISH (the brief sets the scope; the
review hardens the touchpoints within it). Product type: a CLI (two operator scripts) plus an operator runbook. Web
research did not run; the benchmark rows are from in-distribution knowledge and are labelled estimated.

### Developer persona

```text
TARGET DEVELOPER PERSONA
========================
Who:       Brett, running his own six hosts, every sudo step by hand, from the Linux server or the Mac.
           Second reader: an agent slot that builds U1 to U4 and runs the read-only steps (R9.2's backfill).
Context:   a one-time security rotation over several sittings, with unattended callers (the Mac's tunnel,
           mac-open, msg-prime, OpenSEO's NAS calls) that must keep working throughout.
Tolerance: reads the runbook closely, but each sitting must end in a known state; a lockout or a lost key is
           not acceptable at any point.
Expects:   every step says what to run, what success prints, and how to back out.
```

### Developer perspective

I open the plan with an hour free and want one host done tonight. Before the review, R0 was a list of probes I would
type by hand per host, and nothing told me where each host stood. The host-key track then asked me to stage every host
and pin every client before U4 could merge, so no host could finish until all of them were staged; with the router and
the second LAN server unreachable, I could not tell whether I was allowed to start. Running `pin` from the Pi would have
asked "Are you sure you want to continue connecting (yes/no)?", the one question this procedure exists to answer
properly, and `check` on the Mac would have sat on a Touch ID prompt when an agent ran it. If `swap` lost its SSH
session halfway, the plan did not say what state the host was in or whether running it again was safe. Old key files
were to be removed with `rm -f`, so a swap that looked wrong ten minutes later had no undo short of 1Password.

### Competitive DX benchmark

| Tool                                | Start → result                                     | Time + evidence type                  | DX choice                                                 | Source                    |
| ----------------------------------- | -------------------------------------------------- | ------------------------------------- | --------------------------------------------------------- | ------------------------- |
| `ssh-audit`                         | install → report of the keys and algorithms served | under 1 min, estimated                | one command, a scored report, read-only                   | in-distribution knowledge |
| dev-sec `ssh_hardening` (Ansible)   | inventory → every host's `HostKey` list enforced   | minutes per run, estimated            | declarative config, idempotent, but no `known_hosts` step | in-distribution knowledge |
| Hand procedure (distribution wikis) | `ssh-keygen` → edit `sshd_config` → restart        | 10 to 15 min a host, estimated        | no pinning; clients meet a changed-key warning            | in-distribution knowledge |
| This plan, before review            | U2 merged → first host rotated                     | over 60 min, estimated                | every host staged before any swap                         | this plan, first draft    |
| This plan, after review             | U2 merged → `check` sweep / first host rotated     | about 2 min / about 30 min, estimated | `check` with `state:`/`next:`; one host at a time         | this plan                 |

Target, decided from the persona's tolerance: the `check` sweep in under 2 minutes, and the first host rotated within 30
minutes of starting R5.3. Neither is measured yet; R0.1 and the first R5.3 pass measure them.

### Magical moment

`check` across every host, at R0.1 and again at R9.6: one screen per host naming what it serves on each port, a `state:`
line, and a `next:` line with the verb to run and whether it is ready. Before the rotation it reads `original`,
`next: stage`; at the end every host reads `rotated` and exits 0. The vehicle is the existing `check` verb; the review
added only the two closing lines and the sample output in U2.

### Developer journey

```text
STAGE           | DEVELOPER DOES                         | FRICTION POINTS                         | STATUS
----------------|----------------------------------------|-----------------------------------------|--------
1. Discover     | reads Goal Capsule, HLTD, runbook      | R0 needed U2 merged, unstated           | fixed (runbook preamble)
2. Install      | merges U1, U2; trash-cli on each host  | trash-cli missing on Pi, NAS, Mac       | fixed (KTD6, R0.6)
3. Hello World  | R0.1 check sweep                       | no per-host state or next step          | fixed (state:/next:)
4. Real Usage   | R1 to R4, R5.3 per host, R6, R9        | all hosts staged before U4; hand appends | fixed (KTD11, ssh-copy-id)
5. Debug        | reads ERROR/changed/next; reruns verb  | partial swap state unknown; TOFU prompt | fixed (KTD10, KTD12)
6. Upgrade      | R10 for a returning host; ML-DSA path  | returning hosts had no step             | fixed (R10)
```

### First-time developer confusion report

```text
FIRST-TIME DEVELOPER REPORT
============================
Persona: Brett, operator
Attempting: the host-key track, first sitting

T+0:00  Opens R0. Runs the check loop; every host exits 1. (Fixed: R0.1 says exit 1 is expected and to read next:.)
T+0:05  R0.2 needs the 1Password agent socket on the Mac. (Fixed: the socket path is in the command.)
T+0:20  R4: appending keys by hand on six hosts. (Fixed: ssh-copy-id -f -i, which also handles Dropbear.)
T+0:30  R5: the draft required every host staged and pinned before U4. (Fixed: KTD11, pin current keys first.)
T+0:35  pin from a client that never saw the host: a yes/no prompt. (Fixed: KTD12, BatchMode, no TOFU.)
T+0:50  swap of the Linux server over Tailscale SSH drops his own session. (Fixed: R5.3 step 3 runs it from the Mac.)
T+1:00  Wants to undo a swap. (Fixed: S14's trash window and the rollback section's trash-restore.)
```

### Decision ledger

| #     | Source / evidence                                                   | Was                         | Now                                                     | Approval and scope                                  |
| ----- | ------------------------------------------------------------------- | --------------------------- | ------------------------------------------------------- | --------------------------------------------------- |
| DX-1  | Persona: brief ("Brett runs every sudo step"); slots build U1 to U4 | unstated                    | operator first, agent second                            | answered from the brief                             |
| DX-2  | Target: persona tolerance; benchmark above                          | none                        | sweep under 2 min; first host within 30 min             | answered from evidence; estimates until measured    |
| DX-3  | Mode: brief fixes scope                                             | n/a                         | DX POLISH                                               | answered from the brief                             |
| DX-4  | Journey stage 4: HLTD gated U4 on every host staged                 | stage all, pin all, then U4 | pin current RSA, U4, then each host alone (KTD11)       | mechanism within S7; recorded here                  |
| DX-5  | Pass 3: `pin`'s `ssh` would prompt to trust an unknown key (TOFU)   | unspecified ssh options     | `BatchMode=yes`, `StrictHostKeyChecking=yes` (KTD12)    | correction of a security property S7 implies        |
| DX-6  | Pass 3: `check` locally on the Mac prompts for Touch ID             | local `sudo`                | `sudo -n` in `check` everywhere (KTD12)                 | correction; no behavior change for Brett's own runs |
| DX-7  | Pass 2: no `--host` meant "this machine"                            | optional `--host`           | `--host` required; `local` is this machine              | guards a destructive default; within U2's interface |
| DX-8  | Pass 3: errors lacked side effects and an internal-failure path     | reason + next               | values, `changed:`, `ERR` trap, resumable verbs (KTD10) | completes U2's declared error contract              |
| DX-9  | Pass 1: no way to see where each host stands                        | `check` exit code only      | `state:` and `next:` lines, sample output               | output of an existing verb                          |
| DX-10 | Brett's KTD6 override (2026-12-07), S14                             | `rm -f`                     | trash, verify, `empty` verb, gone-check                 | Brett's decision; `empty` is its separate step      |
| DX-11 | Pass 4: R4 and R5 asked for hand edits per host                     | prose                       | `ssh-copy-id`, loops per client                         | runbook text only                                   |
| DX-12 | Pass 8: nothing brings the purge date back                          | date in notes               | one calendar reminder at R9.7                           | runbook step, no automation                         |

### Passes

| Pass                    | Before | After | Findings and dispositions                                                                                                                                   |
| ----------------------- | ------ | ----- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Getting started      | 4      | 8     | R0 did not use `check`; U2 prerequisite unstated; first host blocked on all hosts (DX-4, DX-9, R0.1).                                                       |
| 2. CLI design           | 6      | 8     | Optional `--host` defaulted to the local machine (DX-7); verbs and flags otherwise guessable; `--print` and `--new-only` cover the client without dotfiles. |
| 3. Error messages       | 4      | 8     | Two CAP4 paths and two CAP6 paths, all fixed (matrix below).                                                                                                |
| 4. Documentation        | 6      | 7     | Copy-paste loops and sample output added; the runbook stays in the plan (Not in scope).                                                                     |
| 5. Upgrade and rollback | 7      | 8     | Trash window gives an undo before `empty`; R10 covers returning hosts; ML-DSA path names its gates.                                                         |
| 6. Environment, tooling | 7      | 8     | Sandbox seams, stubs written once, real trash-cli in the sandbox, bash 3.2 for the Mac.                                                                     |
| 7. Community            | 5      | 5     | A personal config repo; the solutions docs (U3) are its shared record. No issues, moving on.                                                                |
| 8. Measurement          | 5      | 7     | `check` exit codes and R9.6 are the measures; the targets are measured at R0.1 and the first R5.3; no drift timer (Not in scope).                           |

### Error path matrix (agent-ready-v1)

```text
Path                                   | Class   | what | fix  | recovery | code | context | trace | redaction | channel | Cap
pin, host key not yet trusted (draft)  | runtime | fail | fail | fail     | fail | fail    | N/A   | pass      | fail    | CAP4:block (yes/no prompt)
pin, host key not yet trusted (now)    | runtime | pass | pass | pass     | pass | pass    | N/A   | pass      | pass    | none
check on the Mac, unattended (draft)   | runtime | fail | fail | fail     | fail | N/A     | N/A   | pass      | fail    | CAP4:block (Touch ID)
check on the Mac, unattended (now)     | runtime | pass | pass | pass     | pass | pass    | N/A   | pass      | pass    | none
swap, sshd -t fails                    | runtime | pass | pass | pass     | pass | pass    | N/A   | pass      | pass    | none (was CAP6:recovery)
ssh drop mid-swap (unexpected)         | crash   | pass | pass | pass     | pass | pass    | pass  | pass      | pass    | none (was CAP6:trace)
key-save-1p, fingerprint mismatch      | runtime | pass | pass | pass     | pass | pass    | N/A   | pass      | pass    | none
```

What an agent saw in the draft for the first path: an `ssh` prompt waiting on stdin. Now:
`ERROR: host-key-unverified: raspberry: this client does not trust the host's key yet; changed: nothing` and
`next: run pin --host raspberry --print on a client that trusts it, and append the output here`. Blast radius: `pin` and
`prune` touch only `~/.ssh/known_hosts`; `swap` and `empty` touch only the host's key files and sshd config, and `empty`
is the one step that cannot be undone from the host. No verbose mode is planned; `check` is the diagnostic.

### Not in scope

- Promoting the runbook to `docs/runbooks/`: the plan holds it for this one rotation; the ML-DSA rotation is the time to
  move it, since that run repeats it.
- A periodic drift check (a timer running `check`): OS updates could regenerate host keys or tailscaled could mint its
  own, but both are unserved or caught by the next `check`; a timer is new surface the brief does not name.
- JSON output for the two scripts: an operator runs them; the repo's system scripts print text (KTD10).
- `TODOS.md` entries: the repo keeps todo files local-only, so deferred items are recorded here and in the report to the
  coordinating session.

### What already exists

- `scripts/pam-sudo-local.sh` and `scripts/sysctl-deploy.sh`: the error format, the `--check` read-back, and the
  sandbox-directory test seam U2 copies.
- `tests/lib/platform.bash` (`stub_uname`), `tests/lib/processes.bash`, and `scripts/run-tests`' signing guard.
- `ssh-copy-id`, trash-cli (`stow/brew/Brewfile`), `uvx`, and the 1password skill's conventions (KTD4).
- `tests/ssh-config.bats`' `resolved`, `option`, and `named_hosts` helpers for U3 and U4.

### Implementation tasks (DX review)

- [ ] **T1 (P1, human: ~1h / CC: ~10min)** U2: every `ssh` call carries `BatchMode=yes` and `StrictHostKeyChecking=yes`;
  `host-key-unverified`. Surfaced by Pass 3 (DX-5). Files: `scripts/hostkey-rotate.sh`, `tests/hostkey-rotate.bats`.
  Verify: the stub `ssh` records both options on every call.
- [ ] **T2 (P1, human: ~30min / CC: ~5min)** U2: `check` uses `sudo -n` on every host. Surfaced by Pass 3 (DX-6).
  Verify: the suite's `sudo` stub never sees a call without `-n` from `check`.
- [ ] **T3 (P1, human: ~2h / CC: ~20min)** U2: `changed:` on every error, the `ERR` trap, and `swap` resuming from the
  state it finds. Surfaced by Pass 3 (DX-8). Verify: the kill-between-rename-and-reload case.
- [ ] **T4 (P1, human: ~2h / CC: ~20min)** U2: trash-cli in `swap` and the `empty` verb with its gone-check. Surfaced by
  S14 (DX-10). Verify: the sandbox trash holds the old files after `swap` and nothing after `empty`.
- [ ] **T5 (P2, human: ~30min / CC: ~5min)** U2: `--host` required, `local` for this machine. Surfaced by Pass 2 (DX-7).
  Verify: no verb runs without it.
- [ ] **T6 (P2, human: ~1h / CC: ~10min)** U2: `state:` and `next:` lines in `check`, matching the sample. Surfaced by
  Pass 1 (DX-9).
- [ ] **T7 (P2, human: ~1h / CC: ~10min)** U1: `--public` for an `authorized_keys` line. Surfaced by S11. Verify: the
  stored item has the full line and no private field.

_No new tasks from Passes 4 to 8 beyond the runbook text already changed in this plan._

## DX Review Scorecard

```text
+====================================================================+
|              DX PLAN REVIEW: SCORECARD                                |
+====================================================================+
| Dimension            | Score  | Prior  | Trend  |
|----------------------|--------|--------|--------|
| Getting Started      |  8/10  |  4/10  |  ↑     |
| API/CLI/SDK          |  8/10  |  6/10  |  ↑     |
| Error Messages       |  8/10  |  4/10  |  ↑     |
| Documentation        |  7/10  |  6/10  |  ↑     |
| Upgrade Path         |  8/10  |  7/10  |  ↑     |
| Dev Environment      |  8/10  |  7/10  |  ↑     |
| Community            |  5/10  |  5/10  |  =     |
| DX Measurement       |  7/10  |  5/10  |  ↑     |
+--------------------------------------------------------------------+
| TTHW                 | ~2 min (sweep), ~30 min (first host), estimated |
| Competitive Rank     | Competitive                                  |
| Magical Moment       | designed via the check sweep (R0.1, R9.6)    |
| Product Type         | CLI + operator runbook                       |
| Mode                 | POLISH                                       |
| Overall DX           |  8/10  |  5/10  |  ↑     |
+====================================================================+
| DX PRINCIPLE COVERAGE                                               |
| Zero Friction      | covered (check sweep, loops)                    |
| Learn by Doing     | covered (copy-paste commands, sample output)    |
| Fight Uncertainty  | covered (state:/next:, changed:, Check lines)   |
| Opinionated + Escape Hatches | covered (--print, --new-only, rollback) |
| Code in Context    | covered (real host names in the loops)          |
| Magical Moments    | covered (R0.1 and R9.6)                         |
| Agents Are Users   | covered (BatchMode, sudo -n, stable reasons)    |
+====================================================================+
```

Community stays at 5 because a personal configuration repo has no community to invest in; that is not DX debt.
Unresolved decisions from this review: none. D4 and D5 are Brett's, listed under Open decisions.

## Appendix: Engineering Review (plan-eng-review, 2026-12-07)

This review ran unattended in an agent slot. Every question was answered from the repo, read-only probes of the hosts,
and upstream source. The coordinating session asked that each choice go ahead on the recommendation and be marked
provisional for Brett (2026-12-07); those choices are E1 to E9 under [Open decisions](#open-decisions). Target: this
plan, with U1 and U2 read as build specs, since Brett chose them for the first build (S15). Mode: FULL_REVIEW.

### Scope Challenge

- **What already exists:** `scripts/pam-sudo-local.sh` and `scripts/sysctl-deploy.sh` (error format, read-back, a
  sandbox seam), `tests/lib/platform.bash` (`require_linux`, `stub_uname`), `tests/lib/processes.bash`,
  `scripts/core-env-guard.sh`, `tests/bash-version-guard.bats`, trash-cli, `uvx`, `ssh-copy-id`, and tailssh's key
  order in `hostkeys.go`. Nothing in the repo saves a key to 1Password or rotates a host key
  (`git log origin/dev` names neither script).
- **Minimum change:** U1 and U2 as specified; U3 and U4 unchanged, their build waiting on S15.
- **Complexity:** the plan's four units change 16 files (U1 3, U2 4, U3 10, U4 2, with shared files counted once) and add
  two scripts, so the gate trips. Feature cuts: none here; Brett's S15 already sequences the build. Structure
  (`plan-eng-review-structure`), decided from evidence: the original arrangement, one PR per unit, because U1 runs on its
  own in R2 and R9 and each PR stays one review round. U2 becomes two files (E6), which is a module split, not a change
  of arrangement. Scope Challenge result: scope accepted as-is.
- **Search check:** no new architectural pattern; every tool is Layer 1 (OpenSSH, trash-cli, `op`, systemd,
  Unraid's rc scripts). Web research did not run.
- **TODOS:** the repo keeps todo files local-only, so nothing goes to `TODOS.md`.
- **Distribution:** both scripts ship in the repo and run from a checkout; nothing is published.

| Premise                                                                      | Receipt                                                           | Verdict    |
| ---------------------------------------------------------------------------- | ----------------------------------------------------------------- | ---------- |
| The Mac's sudo asks for Touch ID                                             | AGENTS.md "Touch ID for sudo", `config/pam.d/sudo_local`          | true       |
| The Linux server has no passwordless sudo rule                               | `/etc/sudoers.d` holds only `README` (measured)                   | true       |
| The Pi has passwordless sudo                                                 | `/etc/sudoers.d/010_pi-nopasswd`; `sudo -l -n` exits 0 (measured) | true       |
| The NAS has no `systemd-run`; `rc.tailscale` takes `restart`                 | `command -v`; `rc.tailscale` case block (measured)                | true       |
| tailscaled var roots differ per host                                         | `ps -o args=` on three hosts (measured)                           | true       |
| macOS reports a pipe as 0660 owned by the caller                             | XNU `bsd/kern/sys_pipe.c:530-535`                                 | true       |
| `ssh-keygen -y` refuses such a mode                                          | `authfile.c:96`, `:123`; `ssh-keygen.c:309`                       | true       |
| Linux reports a pipe as 0600                                                 | kernel `fs/pipe.c`, not read here                                 | unverified |
| OpenSSH 9.6p1 cannot read an ML-DSA key                                      | `ssh -Q key` lists no `mldsa` type (measured)                     | true       |
| CI has no trash-cli                                                          | `.github/actions/setup-bats-suite/action.yml` installs none       | true       |
| Ubuntu's `secure_path` has no Homebrew directory                             | stock Ubuntu sudoers; `/etc/sudoers` not readable here            | unverified |
| `op item create` reads a piped template                                      | the read-only probe was denied in this slot                       | unverified |
| `rc.sshd`'s `sshd_build` edits only `Port`, `ListenAddress`, `AddressFamily` | `rc.sshd:38-58` on the NAS (measured)                             | true       |
| `rc.sshd start` regenerates keys and copies them to the flash                | `rc.sshd:74-75` (measured)                                        | true       |
| tailssh: system key first per connection to v1.106.4; `main` own key, cached | `hostkeys.go:37-40` at v1.106.4; `hostkeys.go:87-107` on `main`   | true       |

```text
REALITY: premise-table pass 15 premises, 12 true, unverified=3 docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:282
REALITY: already-done pass origin/dev holds neither script nor suite (git log origin/dev, 2026-12-07) docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:381
REALITY: surface-check finding op's piped template and trash-rm by path stay unverified, carried as Assumptions; ssh -Q, jaq --rawfile, gh search commits --author-date, systemd-run --on-active, rc.tailscale restart, rc.sshd reload, ps -o etimes, pgrep, setsid verified docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:282
REALITY: binding-decisions pass S1 to S15 and the DX ledger stand; no overruled default returns docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:111
REALITY: numbers pass 125 commits [measured: gh search commits, 2026-12-06] docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:211; 12 of 15 hashed lines [measured: known_hosts, 2026-12-06] docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:141; 5 s restart delay [design] docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:590; efforts [estimated]
REALITY: deferred-asks pass the brief's seven items are covered, and the coordinator's ask (U1 and U2 buildable from the plan) is met by their Touches, interfaces, reasons, and tests docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:94
REALITY: pr-count pass four PRs, the first wave two (U1, U2); each extra PR costs one review round and one CI run of about 10 minutes docs/plans/2026-12-07-0007-feat-key-rotation-plan.md:375
```

### 1. Architecture

- `[CRITICAL] (confidence: 9/10) R0.1, R5.3.3: remote sudo -n cannot work on the Mac or the Linux server.` The plan ran
  `check --host bretts-air` from the Linux server and `swap` on the Linux server from the Mac, both through `sudo -n` over
  SSH. The Mac's sudo asks for Touch ID (`config/pam.d/sudo_local`) and the Linux server's for a password (its
  `/etc/sudoers.d` holds only `README`), so both stop at `sudo-refused`. E1: KTD13, U2's transport, and the R5.3 table.
- `[CRITICAL] (confidence: 9/10) U1: deriving the public key from a pipe fails on macOS.` `ssh-keygen` refuses a key file
  whose mode has a group bit when the caller owns it (`authfile.c:96`), and XNU stats a pipe as 0660 owned by the
  caller (`sys_pipe.c:530`). E2: KTD14, U1 on Linux only, `stage --save-via`.
- `[CRITICAL] (confidence: 8/10) U2 stage on the NAS: the ML-DSA hybrid host key cannot be saved.` U1 runs on the Linux
  server, whose OpenSSH 9.6p1 lists no `mldsa` key type, so `ssh-keygen -y` fails on that key, `stage` cannot mark it,
  and `swap` refuses with `old-keys-not-saved`. E3: `--pubkey`, with the pair checked on the NAS.
- `[INFORMATIONAL] (confidence: 9/10) U2 swap: "a detached unit" assumes systemd.` The NAS has no `systemd-run` and
  restarts tailscaled with `/etc/rc.d/rc.tailscale restart`. E5: the platform table.
- `[INFORMATIONAL] (confidence: 9/10) U2: $TAILSCALE_VAR was undefined.` Measured var roots: `/var/lib/tailscale` on the
  Linux server and the Pi, `/boot/config/plugins/tailscale/state` on the NAS. E5: read from tailscaled's arguments.
- `[INFORMATIONAL] (confidence: 8/10) U2 stage: refusing on any tailscaled key of its own blocks a re-stage.` After a swap
  and restart, tailscaled generates its own Ed25519 and ECDSA keys, so a rollback and re-stage would refuse. Only an RSA
  key of its own reaches a client. E5: `tailscale-own-keys` for RSA only.
- `[INFORMATIONAL] (confidence: 8/10) KTD6: root on the Linux server cannot find Homebrew's trash-cli.` U2's host side
  runs as root, and Ubuntu's `secure_path` has no Homebrew directory. E7: apt `trash-cli` there, R0.6.
- `[INFORMATIONAL] (confidence: 8/10) R9.3: no mechanism saved the GPG key.` It said "through stdin" with no unit behind
  it, and the 1password skill forbids a raw `op item create`. E4: U1 `--gpg`, run on the Linux server.

**Two shapes.** A: one script holding all six verbs, which sends itself to `bash -s`. B: a controller (flags, transport,
1Password through U1, `known_hosts`, the pin cache) and `host.sh` (every root action and every file under `/etc/ssh`,
streamed to `bash -s` as root). Pick B: the root side's state machine sits behind one entry with one owner for each file,
the bash 3.2 limit applies to the one file that needs it, and each file stays near the 200-line trigger. Red flags: split
ownership of the drop-in, a repo copy under `config/` and the line `host.sh` would write, is removed (E6); no other flag
applies. Failure per new path: see Failure modes.

Dispositions: all eight accepted, provisional (E1 to E5, E7, E4).

### 2. Code quality

- `[INFORMATIONAL] (confidence: 8/10) U2: one file past the 200-line trigger.` Six verbs, three platforms, and resume
  logic. E6: two files.
- `[INFORMATIONAL] (confidence: 8/10) U1: a passphrase-protected key would prompt.` `ssh-keygen -y` reads a passphrase
  from the terminal, or from stdin when there is none (`ssh-keygen.c:320`). Fix: `-P ''`, so it fails as
  `not-a-private-key`.
- `[INFORMATIONAL] (confidence: 7/10) U1: a here-string or heredoc could write the key to a temporary file.` bash before
  5.1 always does, and 5.1 and later do when the text exceeds the pipe buffer. Fix: `printf '%s\n' "$key" |` only, held
  by a grep test.
- `[INFORMATIONAL] (confidence: 8/10) U2: "reads the state from the files" named no states.` Fix: the state table, the
  served test, and the resume rule in U2.
- `[INFORMATIONAL] (confidence: 7/10) U1, U2: missing error paths.` An unreachable host fell to `internal`; `prune` with
  no cache had no reason; a failed read-back after a create had no `changed:`. E9: `unreachable`, `no-pin-cache`,
  `op-save-failed` with `created item <id>`, `pubkey-mismatch`, and `--help` on both scripts.

Dispositions: all five accepted; the two that add reasons or flags are provisional (E6, E9).

### 3. Tests

Framework: bats through `scripts/run-tests` (AGENTS.md "Local gates mirror CI").

```text
CODE PATHS (proposed)                                         USER FLOWS (runbook)
[+] scripts/key-save-1p.sh                                    [+] R2 back up a machine's keys
  ├── flags ─ bad-usage, --help            [★★★ planned]        └── [★★  planned] saved: line, stub op
  ├── platform ─ unsupported-platform      [★★★ planned]      [+] R5.3 rotate one host
  ├── default mode: ssh-keygen -y -P ''    [★★★ planned]        ├── [★★★ planned] stage, pin, swap, empty, prune
  │   ├── --pubkey match / mismatch        [★★★ planned]        ├── [★★★ planned] swap rollback, three causes
  │   └── type unknown here (ssh -Q)       [★★★ planned]        ├── [★★★ planned] swap resume, both sides
  ├── --public                             [★★  planned]        ├── [GAP] [→E2E] real reload and tailscaled restart: R5.3.4
  ├── --gpg                                [★★  planned]        └── [GAP] [→E2E] real trash-cli empty by path: R0.6
  ├── JSON: no key in argv, no em dash     [★★★ planned]      [+] R0 check sweep
  ├── op create ─ op-missing, op-save-failed [★★★ planned]      └── [★★★ planned] six states, sudo-refused, unreachable
  ├── read-back ─ fingerprint-mismatch, failed read [★★★ planned]
  └── --dry-run redaction                  [★★  planned]
[+] scripts/hostkey-rotate.sh
  ├── transport: local, root, sudo -n; host-key-unverified, unreachable [★★★ planned]
  ├── stage: keys, U1 per key, mark, resume, save-failed, --save-via    [★★★ planned]
  ├── pin: cache once, lines once, --print, --new-only                  [★★★ planned]
  └── prune: blob match, not-swapped, no-pin-cache                      [★★★ planned]
[+] scripts/hostkey-rotate/host.sh
  ├── platform: Debian, Unraid, macOS, other, Dropbear                  [★★★ planned]
  ├── states: six layouts                                               [★★★ planned]
  ├── served test: sshd -T, keyscan, var root, etimes                   [★★★ planned]
  ├── swap: steps, three rollbacks, two resumes, three platforms        [★★★ planned]
  └── empty: trash-rm, gone-check, trash-not-empty                      [★★★ planned]

COVERAGE (planned): code paths 24/24 | user flows 5/7, the two gaps are on-host checks R0.6 and R5.3.4
```

Gaps found in the plan's test design, each fixed in U1 or U2:

- `[INFORMATIONAL] (confidence: 9/10) U2 tests: "trash-cli runs for real" fails on CI.` `setup-bats-suite` installs no
  trash-cli, and the Mac has none. E7: stub it; R0.6 checks the real one per host.
- `[INFORMATIONAL] (confidence: 9/10) U1, U2 tests: sandbox XDG_DATA_HOME, TMPDIR, GNUPGHOME are all banned.` The
  core-env guard (`scripts/core-env-guard.sh:29-30`) fails each assignment. E8: `HOSTKEY_KNOWN_HOSTS`,
  `HOSTKEY_STATE_DIR`, `gpg --homedir`, and a grep for the temp-file rule.
- `[INFORMATIONAL] (confidence: 7/10) U1, U2: HOSTKEY_BITS and DATE_STUB were production seams no production caller
  needs.` One lowered a key size from the environment. E8: a 4096-bit key made once in `setup_file`, and a `date` stub.
- `[INFORMATIONAL] (confidence: 8/10) U2 tests: the detached tailscaled restart would outlive the test.` The leak guard
  fails it. E8: a `setsid` stub that records and returns.
- `[INFORMATIONAL] (confidence: 8/10) U1 tests: a GPG fixture starts an agent that would outlive the suite.` Fix:
  `gpgconf --homedir … --kill gpg-agent` in `teardown_file`.

Regression risk: none. U1 and U2 are new files, and the AGENTS.md text they add changes no behavior. Test plan artifact:
`~/.gstack/projects/brettdavies-dotfiles/brett-dev-eng-review-test-plan-20261207-004400.md`.

Dispositions: all five accepted (E7, E8).

### 4. Performance

No issues found. `stage` opens one SSH connection per old key (three or four per host) plus one `op item create` and one
`op read` each; R9.2 makes about 250 GitHub API calls, well inside the hourly limit; one RSA-4096 generation per host.

### Outside voice

Disabled: `codex_reviews` is disabled in the gstack config, so no outside model reviewed this plan.

### Failure modes

| Path                       | Realistic failure                                         | Handling and test                                                                                | Seen by the operator |
| -------------------------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------ | -------------------- |
| U1 read-back               | network drops after the create                            | `op-save-failed`, `changed: created item <id>`; tested                                           | yes                  |
| `stage` save loop          | one key's save fails part way                             | `save-failed`; the marker keeps progress and the rerun resumes; tested                           | yes                  |
| `swap` on Unraid           | `rc.sshd reload` kills the listener and the new one fails | `sshd -t` first; the read-back fails and rolls back; Tailscale SSH still reaches the NAS; tested | yes                  |
| tailscaled restart         | the restart unit or `rc.tailscale` fails                  | `empty` refuses (`not-swapped`) until tailscaled started after the record; tested                | yes                  |
| trash on the NAS's `/boot` | `trash-put` cannot use `/boot/.Trash-0` on FAT32          | `internal` with the `changed:` list; R0.6 tries it first                                         | yes                  |
| tailscaled's own RSA key   | the system RSA key is unreadable at some tailscaled start | `check` fails; clients refuse the changed key on port 22                                         | yes                  |
| `prune`                    | interrupted mid-write                                     | temporary file renamed over; the old file stays whole; tested                                    | n/a                  |

Critical gaps: none. No path fails silently without a test or an error.

### NOT in scope

- Installing trash-cli in CI: stubs cover the scripts' use of it, and R0.6 covers the real tool on each host.
- A NOPASSWD sudo rule on the Linux server or the Mac (rejected in KTD13).
- A JSON mode for either script (KTD10).
- Building U3 to U5 before Brett has generated keys (S15).

### What already exists

The rows under the Scope Challenge, plus the DX review's list. U2's sandbox follows `sysctl-deploy.sh`'s
`SYSCTL_PROC_DIR` and `pam-sudo-local.sh`'s path variables; its `require_linux` and `stub_uname` come from
`tests/lib/platform.bash`.

### Worktree parallelization

Sequential implementation in one slot: U1, then U2. U2's `stage` calls U1's interface, and both add to AGENTS.md.

### Implementation tasks (eng review)

- [ ] **KR-T1 (P1, human: ~1h / CC: ~10min)** U2 transport: root login, passwordless sudo, or local sudo;
  `sudo-refused` names `--host local`. Surfaced by Architecture (remote sudo -n). Files: `scripts/hostkey-rotate.sh`,
  `tests/hostkey-rotate.bats`. Verify: the transport and `check` cases.
- [ ] **KR-T2 (P1, human: ~2h / CC: ~20min)** U1: Linux-only guard; `ssh-keygen -y -P ''` fed by `printf`; blob-hash
  fingerprint; `--pubkey` with `ssh -Q key`. Surfaced by Architecture (pipe mode, ML-DSA) and Code quality. Files:
  `scripts/key-save-1p.sh`, `tests/key-save-1p.bats`. Verify: the default, `--pubkey`, and `not-a-private-key` cases.
- [ ] **KR-T3 (P1, human: ~1h / CC: ~10min)** U1 `--gpg`. Surfaced by Architecture (R9.3). Verify: the `--gpg` case.
- [ ] **KR-T4 (P1, human: ~3h / CC: ~30min)** U2 `host.sh`: the state table, the served test, and the swap resume.
  Surfaced by Code quality. Files: `scripts/hostkey-rotate/host.sh`. Verify: the `check` and `swap` cases.
- [ ] **KR-T5 (P1, human: ~2h / CC: ~20min)** U2 platforms: Unraid's restart through `setsid`, the var root from
  tailscaled's arguments, the own-RSA-only refusal, and root's trash-cli paths. Surfaced by Architecture. Verify: the
  Unraid and macOS `swap` cases.
- [ ] **KR-T6 (P1, human: ~1h / CC: ~10min)** U2 `stage`: a mark per saved key, and `--save-via`. Surfaced by
  Architecture (KTD14). Verify: the `stage` cases.
- [ ] **KR-T7 (P2, human: ~30min / CC: ~5min)** The added reasons and `--help` on both scripts. Surfaced by Code
  quality. Verify: the usage cases.
- [ ] **KR-T8 (P2, human: ~2h / CC: ~20min)** Test scaffolding: the stubs, the three seams, the copied script tree,
  and the GPG agent teardown. Surfaced by Tests. Verify: `scripts/run-tests tests/key-save-1p.bats
  tests/hostkey-rotate.bats` leaves no process and no file outside `BATS_TEST_TMPDIR`.

The DX review's T1 to T7 stand; KR-T1 to KR-T8 add to them.

### Decision ledger

Each row was decided from the evidence above and applied under the coordinating session's instruction of 2026-12-07 to
go ahead on the recommendation and mark it provisional. Alternatives are the ones each KTD or finding rejects.

| ID        | Choice (recommended, applied)                                                | Alternative rejected                                     | State                           |
| --------- | ---------------------------------------------------------------------------- | -------------------------------------------------------- | ------------------------------- |
| structure | original arrangement, one PR per unit                                        | U1 and U2 in one PR, too large for one review round      | approved, evidence              |
| D5        | one recorded `rm` exception on the router                                    | leaving the old Dropbear keys on disk, unserved          | approved by Brett, 2026-12-10   |
| E1        | remote host verbs only with root or passwordless sudo                        | `ssh -t` prompts; a NOPASSWD rule                        | approved, provisional for Brett |
| E2        | U1 on Linux only, `--save-via` for the Mac                                   | a 0600 temporary file on the Mac                         | approved, provisional for Brett |
| E3        | U1 `--pubkey`, the pair checked on its own host                              | skip saving the ML-DSA key                               | approved, provisional for Brett |
| E4        | U1 `--gpg`; no separate revocation certificate                               | a raw `op` call or the 1Password app by hand             | approved, provisional for Brett |
| E5        | var root from tailscaled's arguments, per-platform restart, RSA-only refusal | `systemd-run` everywhere; refuse any own key             | approved, provisional for Brett |
| E6        | controller plus `host.sh`; no `config/` copy of the line                     | one script; a repo drop-in file                          | approved, provisional for Brett |
| E7        | apt trash-cli for root on the Linux server; stubs in tests                   | trash-cli in CI                                          | approved, provisional for Brett |
| E8        | three path seams; no key-size or date seam                                   | `HOSTKEY_BITS`, `DATE_STUB`, resetting `HOME` or `XDG_*` | approved, provisional for Brett |
| E9        | `unreachable`, `no-pin-cache`, `pubkey-mismatch`, `--help`                   | errors falling to `internal`                             | approved, provisional for Brett |

Approval readiness: PASS (structure, D5, E1 to E9; answer reference: the coordinating session's message of 2026-12-07).

### Unresolved decisions

None in this review. D5 and E1 to E9 are applied and wait only on Brett's confirmation, which the coordinating session
tracks; D4 is noted with no action.

### Completion summary

- Step 0: Scope Challenge: scope accepted as-is
- Reality rows: 7/7 emitted, 3 unverified premises
- Architecture Review: 8 issues found
- Code Quality Review: 5 issues found
- Test Review: diagram produced, 5 gaps identified
- Performance Review: 0 issues found
- NOT in scope: written
- What already exists: written
- TODOS.md updates: 0 items proposed (todo files are local-only here)
- Failure modes: 0 critical gaps flagged
- Unresolved decisions: 0 in this review
- Outside voice: codex, disabled by config
- Parallelization: 1 lane, 0 parallel / 2 sequential
- Lake Score: 11/11, every decision picked its complete option

## GSTACK REVIEW REPORT

| Review         | Trigger               | Why                             | Runs | Status      | Findings                                                                     |
| -------------- | --------------------- | ------------------------------- | ---- | ----------- | ---------------------------------------------------------------------------- |
| CEO Review     | `/plan-ceo-review`    | Scope & strategy                | 0    | none        | none                                                                         |
| Outside Review | codex (plan-review)   | Independent 2nd opinion         | 2    | disabled    | `codex_reviews` is disabled in gstack config                                 |
| Eng Review     | `/plan-eng-review`    | Architecture & tests (required) | 1    | ISSUES OPEN | 18 issues, 0 critical gaps; all applied, E1 to E9 provisional                |
| Design Review  | `/plan-design-review` | UI/UX gaps                      | 0    | n/a         | no UI scope                                                                  |
| DX Review      | `/plan-devex-review`  | Developer experience gaps       | 1    | clean       | score: 5/10 → 8/10, TTHW: over 60 min → about 30 min (first host), estimated |

- **OUTSIDE COVERAGE:** codex, plan-review phase, disabled by config in both the DX and the eng review; no outside model
  reviewed this plan.
- **VERDICT:** DX CLEARED. The eng review's 18 findings are all applied to the plan, and its tasks are KR-T1 to KR-T8;
  ISSUES OPEN records that mapped work, and Brett's one-round rule means no second eng round. Eng review required is the
  dashboard's wording for any status but CLEAR.

NO UNRESOLVED DECISIONS
