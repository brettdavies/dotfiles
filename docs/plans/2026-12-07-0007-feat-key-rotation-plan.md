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
  gates.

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
- Tailscale SSH host keys: `ssh/tailssh/hostkeys.go` on Tailscale's `main`, read 2026-12-06.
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

- `ssh/tailssh/hostkeys.go` serves one key for every type the build supports, RSA included (`allHostKeySpecs` lists
  `rsa` with `rsa-sha2-256`). For each type it uses a key it generated earlier in `$TAILSCALE_VAR/ssh`, else the
  system's `/etc/ssh/ssh_host_<type>_key` when readable, else it generates one (RSA-2048). Keys load once per process,
  so a changed system key takes effect only when tailscaled restarts.
- Live, 2026-12-07: `ssh-keyscan` of the tailnet names on port 22 returns, for the Pi and the NAS, the same RSA-3072,
  ECDSA, and Ed25519 keys their sshd serves, and the same three keys appear in each peer's `sshHostKeys` in
  `tailscale status --json`. So tailssh reads the system keys there and has no keys of its own.
- Live, 2026-12-07: `ssh -o HostKeyAlgorithms=rsa-sha2-512,rsa-sha2-256` against the Pi's and the NAS's tailnet names
  negotiated `kex: host key algorithm: rsa-sha2-512` and matched the system RSA key.

So no per-route exception is needed. After a swap, tailscaled serves the new RSA-4096 once restarted, because it has no
RSA key of its own. It generates fresh Ed25519 and ECDSA keys in its own directory, because the system ones are gone;
clients never accept those, because they ask for RSA only. The hazard is a tailscaled that finds no readable system RSA
key at some start: it would generate an RSA-2048 key in `$TAILSCALE_VAR/ssh` and prefer it from then on. U2's `check`
verb fails on such a file, and its swap verb refuses to start while one exists.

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

| Machine          | trash-cli                                        | Evidence (2026-12-07)                                                                                                                                                                                                         |
| ---------------- | ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| the Linux server | Homebrew `trash-cli` 0.26.9.29                   | on `PATH`; `stow/brew/Brewfile` installs it on Linux                                                                                                                                                                          |
| the Pi           | `sudo apt install trash-cli` (0.17.1.14)         | not installed; apt candidate present. Fallback: `~/.local/bin/uvx --from trash-cli`, uv being there                                                                                                                           |
| the NAS          | `uvx --from trash-cli` with a transient uv       | no trash-cli, Python, or uv. Copy uv's static musl release binary into `/root/.local/bin`, which Unraid keeps in RAM, so it is gone at the next boot                                                                          |
| the Mac          | `uvx --from trash-cli` (`/opt/homebrew/bin/uvx`) | no trash-cli. macOS's `/usr/bin/trash` cannot empty one item, and Finder's Delete Immediately reaches only the user's own Trash, not root's. Homebrew's `trash-cli` would shadow `/usr/bin/trash`, so it is run through `uvx` |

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
`swap`, and `empty` on the local Mac may prompt, because Brett runs those himself.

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
- `op item create` reads an item template from stdin (`--template /dev/stdin` or `-`); U1 confirms with `--dry-run`.
- 1Password's `op-ssh-sign` signs with an RSA key (R7.3; undocumented, so it is a stop condition).
- OpenSSH on the Mac uses an agent key for an `IdentityFile` whose private file is absent and whose `.pub` exists
  (R7.1).
- The router's Dropbear is 2020.79 or newer, so it serves `rsa-sha2-256`; OpenSSH 9.x clients refuse `ssh-rsa` SHA-1
  host signatures (R0, when it is reachable).
- `trash-rm <original path>` empties exactly the entries trashed from that path, in trash-cli 0.17 (the Pi's apt
  package) as in 0.26; and on the NAS's FAT32 `/boot`, `trash-put` uses a `/boot/.Trash-0` directory (R0.6 tries both on
  a scratch file).
- `uvx --from trash-cli` runs on the NAS from uv's static musl binary, with Python fetched by uv (R0.6).

### Open decisions

- **D4. The ML-DSA path conflicts with S8.** See [ML-DSA path](#ml-dsa-path). Brett noted it; no action now.
- **D5. The router has no trash-cli.** OpenWrt ships no Python, and its flash rarely has room for `python3` and
  trash-cli from `opkg`. Its old Dropbear host keys can be deleted only with `rm`, which S14 rules out, or left on disk
  unserved. Recommendation: one recorded exception, `rm` on the router after the 1Password copy is verified, then the
  same gone-check. Asked of the coordinating session; R10 waits on it only for the router.

D1 to D3 are settled as S11 to S13, and the KTD6 override as S14.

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

Each unit is one PR to `dev`, sized for one review round. U1 and U2 change nothing live. U3 and U4 edit the
git-crypt-encrypted SSH config and `allowed_signers`, so their commit and PR text names what changed by role only.

### U1. `scripts/key-save-1p.sh`: save a key to 1Password and verify it

**Goal:** one command that stores a key in `secrets-dev` with the conventions of S6, then reads the stored copy back and
checks its fingerprint, without a private key reaching an argv, an environment variable, or a file.

**Interface:**

```text
scripts/key-save-1p.sh --role <login|signing|host|machine|authorized> --machine <name> --path <path-on-that-machine>
                       [--retired] [--public] [--dry-run] < key
```

- Reads an OpenSSH private key on stdin. Derives the public key and fingerprint with `ssh-keygen -y` and `-l` reading
  the key from a pipe on a file descriptor, never a temporary file.
- `--public` reads one `authorized_keys` line instead, for keys whose private half nobody here holds (S11). The item then
  has no `private key` field, and stores the full line, its fingerprint, and its comment.
- Title: `SSH Key - <role> <basename of path> (<machine>)`, or `RETIRED - SSH Key - …` with `--retired`.
- Tags: `ssh`, `<machine>`, plus `retired` with `--retired`.
- Fields: `private key` (concealed), `public key`, `fingerprint`, `key type`, `machine`, `path` (text).
- Notes: what the key does, where it is installed, the date saved, and with `--retired` the retired date and
  `Purge after: <date six months on>`.
- Category Secure Note, vault `secrets-dev`, set in one constant at the top of the script.
- After `op item create`, reads the item's `public key` field back and compares its fingerprint with the derived one.
- Prints `saved: <fingerprint> <item id> <title>` on success.
- `--dry-run` passes `--dry-run` to `op item create` and prints the JSON with the private key replaced by
  `<redacted>`.

**Errors (KTD10):** `bad-usage` (2); `not-a-private-key` (3), when `ssh-keygen -y` cannot read stdin, naming
`--public` when stdin holds a public key; `op-missing` (3); `op-save-failed` (1), carrying `op`'s own message and
`changed: nothing`; `fingerprint-mismatch` (1), naming the item id with `changed: created item <id>` and
`next: op item delete <id> --archive`.

**Tests (`tests/key-save-1p.bats`, `# run-tests: parallel`):** a stub `op` on `PATH` records its argv and stdin to
`BATS_TEST_TMPDIR`. A throwaway key made once in `setup_file` (`ssh-keygen -t rsa -b 1024` is enough and is fast)
serves every test, which asserts:

- the stub's recorded argv never contains the private key's base64 body, and the JSON on its stdin does;
- no stderr line, on success or on any error, contains the key's base64 body;
- title, tags, notes, and purge-after date for `--retired` and without it, with the date fixed through `DATE_STUB`;
- `--public` stores the full line and no `private key` field;
- `fingerprint-mismatch` when the stub returns a different public key, naming the item id;
- `not-a-private-key` for a public key on stdin without `--public`;
- no em dash anywhere in the JSON.

**Docs:** AGENTS.md gains a short "Keys in 1Password" paragraph under Git Authentication naming the script, the vault,
and the RETIRED convention.

### U2. `scripts/hostkey-rotate.sh`: rotate one host's sshd key

**Goal:** the script S7 asks for, plus the client-side steps that keep `known_hosts` in step (KTD2, KTD11).

**Where it runs:** on the Linux server or the Mac, as Brett, where `op` works. Every verb takes `--host <alias>`;
`--host local` means this machine, so a missing flag never acts on the wrong host. For a remote host the script sends
itself to `bash -s` over SSH (KTD12), prefixing `sudo -n` unless the remote user is root (the NAS). Locally it uses
`sudo`, which on the Mac prompts for Touch ID, except in `check` (KTD12). The script is bash 3.2-compatible, because
`sudo`'s `secure_path` on the Mac resolves `/bin/bash`.

**Verbs:**

- **`check --host A`** (host side, read-only, never prompts). Prints the platform, OpenSSH version, the `HostKey` paths
  `sshd -T` reports, each `ssh_host_*_key` file with type, bits, and fingerprint, keys in `$TAILSCALE_VAR/ssh`, the keys
  served on the sshd port, and whether trash-cli runs there. It ends with a `state:` line (`original`, `staged`,
  `swapped`, `rotated`, or `drift`) and a `next:` line naming the next verb and whether its preconditions hold. Exit 0
  when the state is `rotated`: sshd serves exactly one RSA key of 4096 bits or more, tailscaled holds no RSA key of its
  own, and no retired file is left in the trash. Exit 1 otherwise.
- **`stage --host A`** (host side). Refuses on Dropbear (`unsupported-sshd`) and when tailscaled holds keys of its own
  (`tailscale-own-keys`). Streams each `ssh_host_*_key` private key over SSH into
  `scripts/key-save-1p.sh --retired --role host`, collecting each verified fingerprint. Generates the new key at
  `/etc/ssh/ssh_host_rsa_key.new` with `ssh-keygen -t rsa -b 4096 -N ''`, or reuses one already staged at 4096 bits.
  Writes the verified fingerprints to `/etc/ssh/hostkey-rotate.saved` (root, 0600). Prints old and new fingerprints and
  the `pin` commands.
- **`pin --host A`** (client side). Reads `/etc/ssh/ssh_host_rsa_key.pub` and, once staged, `ssh_host_rsa_key.new.pub`
  over a connection the client already trusts (no sudo; host public keys are world-readable), and appends
  `<A> ssh-rsa …` lines for any not yet present to `~/.ssh/known_hosts`. Caches every public key the host serves before
  its swap in `${XDG_STATE_HOME:-~/.local/state}/hostkey-rotate/<A>.old`. `--print` writes the lines to stdout instead,
  for a client without dotfiles. `--new-only` writes only the staged or current RSA-4096 line.
- **`swap --host A`** (host side). Refuses unless every `ssh_host_*_key` other than the staged one is listed in
  `hostkey-rotate.saved` (`old-keys-not-saved`). Copies the old RSA pair to `.retired`, then renames the staged pair over
  `/etc/ssh/ssh_host_rsa_key{,.pub}`, so the path always holds a valid RSA key. Installs
  `config/ssh/sshd_config.d/10-hostkey-rsa.conf` (`HostKey /etc/ssh/ssh_host_rsa_key`). Runs `sshd -t`, checks that
  `sshd -T` lists that one `HostKey`, reloads sshd, and reads back with `ssh-keyscan` on the host's own sshd port. Any
  failure restores the old pair, removes the drop-in, reloads, and exits 1 (`sshd-config-invalid`, `extra-hostkey`,
  `readback-mismatch`) with `changed: nothing`. On success it moves every old key file, the `.retired` pair, and the
  marker to root's trash with `trash-put`, records their original paths in `/etc/ssh/hostkey-rotate.trashed`, and, when
  Tailscale SSH is on, schedules a tailscaled restart five seconds later in a detached unit. Prints the new fingerprint.
  Rerun after an interruption, it reads the state from the files and finishes or rolls back.
- **`empty --host A`** (host side, S14's separate step). Refuses unless `check`'s served-key test passes on the sshd
  port and, when Tailscale SSH is on, on port 22 (`not-swapped`). Runs `trash-rm <original path>` for each path in
  `hostkey-rotate.trashed`, then checks each is gone from its path and from `trash-list` (`trash-not-empty` names any
  left), and trashes and empties the record itself the same way.
- **`prune --host A`** (client side). Removes from `~/.ssh/known_hosts` every line whose key is in the cached old set
  for `<A>`, under any name, hashed or not, then deletes the cache. Edits `known_hosts` through a temporary file in
  `~/.ssh` renamed over it, so a failure leaves the file as it was.

**Sample `check` output** (the shape U2's tests hold it to; values illustrative):

```text
host: raspberry (Linux, Raspberry Pi OS 12, OpenSSH_9.2p1)
hostkey: /etc/ssh/ssh_host_rsa_key RSA 4096 SHA256:…  (only HostKey in sshd -T)
served on 22 (tailscale): RSA 4096 SHA256:…
served on 5922 (sshd): RSA 4096 SHA256:…
unserved: /etc/ssh/ssh_host_ed25519_key ED25519 (regenerated by the OS; harmless)
trash-cli: trash-put 0.17.1.14
state: swapped
next: empty --host raspberry (ready: both ports serve only the new key)
```

**Platform specifics in `swap`:**

- Ubuntu and Raspberry Pi OS: drop-in under `/etc/ssh/sshd_config.d/`, which the stock `Include` reads first; reload
  with `systemctl reload ssh.service` when active. On Ubuntu 24.04 socket activation, a stopped `ssh.service` starts
  with the new config at the next connection.
- macOS: drop-in under `/etc/ssh/sshd_config.d/` (the Mac's `sshd_config` includes it at line 18, before Apple's
  `100-macos.conf`); no reload, because launchd starts sshd per connection.
- Unraid (the NAS): no `Include`, so `swap` inserts the `HostKey` line ahead of the first `Match` in both
  `/boot/config/ssh/sshd_config` and `/etc/ssh/sshd_config`. It also writes the new pair to `/boot/config/ssh/` and
  trashes the old ones there, because `rc.sshd` copies `/boot/config/ssh/*` into `/etc/ssh` at boot. Reload with
  `/etc/rc.d/rc.sshd reload`.
- trash-cli per platform as in KTD6: on the NAS and the Mac the script calls `uvx --from trash-cli`, and fails with
  `trash-missing` and the install line when neither trash-cli nor `uvx` runs there.
- On every platform, the OS regenerates missing default host keys: Debian's postinst, macOS's `sshd-keygen-wrapper`,
  Unraid's `ssh-keygen -A` at boot. Those files are never served, because the `HostKey` line names only the RSA key, and
  `check` lists them as unserved.

**Errors (closed set, KTD10):** `bad-usage` (2), `sudo-refused` (3), `host-key-unverified` (3), `unsupported-platform`
(3), `unsupported-sshd` (3), `tailscale-own-keys` (3), `not-staged` (3), `old-keys-not-saved` (3), `not-swapped` (3),
`trash-missing` (3), `sshd-config-invalid` (1), `extra-hostkey` (1), `readback-mismatch` (1), `trash-not-empty` (1),
`save-failed` (1, from U1), `internal` (1, the `ERR` trap). Each prints `changed:` and a `next:` line with the command
that resolves it.

**Tests (`tests/hostkey-rotate.bats`, `# run-tests: parallel`):**

- `HOSTKEY_ETC` and `HOSTKEY_BOOT` point the script at sandbox directories, the way `SYSCTL_PROC_DIR` does for
  `sysctl-deploy.sh`. Stubs, written once in `setup_file` and `chmod 555`: `sudo` (runs its arguments), `ssh` (runs the
  remote command locally, and records its `-o` options), `sshd` (`-t` reads a fail flag; `-T` prints the drop-in's
  `HostKey` lines), `ssh-keyscan` (prints the sandbox's served keys), `systemctl`, `systemd-run`, and `key-save-1p.sh`
  (records and succeeds), with `uname` through `stub_uname` from `tests/lib/platform.bash`. trash-cli runs for real,
  with `XDG_DATA_HOME` in the sandbox.
- Real `ssh-keygen` makes the keys, at RSA-1024 for the old set; the new key's size comes from `HOSTKEY_BITS`, which
  only the suite sets, so it stays fast.
- Cases: stage saves every old key and writes the marker; stage refuses Dropbear and own tailscaled keys; swap refuses an
  unsaved key file; swap rolls back on `sshd -t` failure and on a read-back mismatch, leaving the old pair in place;
  swap rerun after a kill between its rename and its reload finishes; swap on Unraid edits both configs ahead of the
  first `Match` and both key directories; swap leaves every old file in the trash and none at its path; `empty` refuses
  before the served-key test passes, then leaves nothing in the trash; `pin` writes alias lines for old and new keys and
  every `ssh` call carried `BatchMode=yes` and `StrictHostKeyChecking=yes`; `prune` removes hashed and plain lines by
  key match and leaves other hosts' lines; `check` exits 1 for a tailscaled RSA key and never calls `sudo` without
  `-n`; no verb runs without `--host`.

**Docs:** an AGENTS.md section "SSH Host Keys (`config/ssh/sshd_config.d/`)" under System-Level config, in the shape of
the sysctl and PAM sections: what the drop-in does, the six verbs, that Brett runs them, and that a host's own key
regeneration is harmless.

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
`HostKeyAlias bigdaddy`; `github.com` and `gist.github.com` take the same `HostKeyAlgorithms`. A pending host (S12)
is left untouched until R10.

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

1. **Where each host stands**, one screen per host:
   `for h in local raspberry pool bretts-air; do scripts/hostkey-rotate.sh check --host "$h"; done`. Every host should
   report `state: original` and `next: stage`. Exit 1 here is expected; read the `next:` lines.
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
6. trash-cli on every host (KTD6): on the Pi, `sudo apt install trash-cli`; on the NAS, copy uv's static musl binary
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
before the next starts, and any host can stop between steps.

1. `scripts/hostkey-rotate.sh stage --host <alias>`. Check: one `saved:` per old key file, and the new fingerprint.
2. Pin the staged key on every client: the R5.1 commands for this host only.
3. `scripts/hostkey-rotate.sh swap --host <alias>`. The swap restarts tailscaled on that host, which drops open
   Tailscale sessions to it, so run it over the LAN route or from another machine. For the Linux server, run it from the
   Mac over the LAN route; the Mac's tunnel LaunchAgent reconnects by itself.
4. Check: `scripts/hostkey-rotate.sh check --host <alias>` reports `state: swapped` and `next: empty … (ready)`, and
   `ssh -v <alias> true` from each client shows the new fingerprint over the tailnet and the LAN.
5. `scripts/hostkey-rotate.sh empty --host <alias>`. Check: `check` exits 0 with `state: rotated`.
6. `scripts/hostkey-rotate.sh prune --host <alias>` on the Linux server and the Mac. On the Pi:
   `ssh raspberry ssh-keygen -R <alias>`, then `scripts/hostkey-rotate.sh pin --host <alias> --new-only --print | ssh
   raspberry 'cat >> ~/.ssh/known_hosts'`.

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
3. Seed `github.com` from GitHub's published keys, not from a first connection, run on the Linux server:
   `gh api meta --jq '.ssh_keys[] | select(startswith("ssh-rsa")) | "github.com " + .' | ssh raspberry 'cat >>
   ~/.ssh/known_hosts'`.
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
3. **GPG:** on the Mac, export the secret key and a revocation certificate (reason 3, "no longer used") into one Secure
   Note, `RETIRED - GPG Key - BD20F0E3287686F6`, through stdin; check the note's fingerprint field against
   `C2A320E9355F7C112C5E0598BD20F0E3287686F6`. Delete GitHub GPG key 4742219. Run
   `gpg --delete-secret-and-public-key C2A320E9355F7C112C5E0598BD20F0E3287686F6` on the Mac and the Linux server. If R0
   found the key on a keyserver, publish the revocation there first.
4. **`authorized_keys`:**
   - Save each of the two unknown NAS lines first (S11), unless R0 found an owner:
     `ssh pool "grep -F '<base64 body>' /boot/config/ssh/root/authorized_keys" | scripts/key-save-1p.sh --public
     --retired --role authorized --machine pool --path /boot/config/ssh/root/authorized_keys`.
   - Remove those two lines and the `SHA256:n4Up…Cc4` line on the NAS, the `SHA256:n4Up…Cc4` line on the Linux server
     and the Pi, and the `bigdaddy_ed25519` line on the Mac. Each edit goes through a copy in the same directory renamed
     over the file, after `ssh-keygen -lf` on the copy lists only the lines that stay.
5. **Private files**, each by the delete procedure above:
   - The Mac: in 1Password, move the `brett_ed25519` SSH Key item from Private to `secrets-dev`, retitle it
     `RETIRED - SSH Key - login and signing brett_ed25519 (shared)`, tag `retired`, and add the notes of S6. Moving it
     out of Private stops the agent offering it. Then delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The Linux server:
     `scripts/key-save-1p.sh --retired --role machine --machine bigdaddy --path ~/.ssh/bigdaddy_ed25519 <
     ~/.ssh/bigdaddy_ed25519`, then delete `bigdaddy_ed25519` and `brett_ed25519` with their `.pub` files. The shared
     key's 1Password copy is the one moved above.
   - The Pi: delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The NAS: `ssh pool 'cat /boot/config/ssh/root/pool_ed25519' | scripts/key-save-1p.sh --retired --role machine
     --machine pool --path /boot/config/ssh/root/pool_ed25519`, then delete it and its `.pub`.
6. **Check:** `ssh-keygen -lf ~/.ssh/authorized_keys` lists only RSA keys on each host;
   `gh api users/brettdavies/keys`, `ssh_signing_keys`, and `gpg_keys` list only RSA-4096 keys and no GPG key;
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
   key files by the R9 procedure, or as D5 decides, and prune.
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
- **A failed swap** restores itself (U2). **A swap that succeeded but must be undone, before `empty`:** the old files are
  in root's trash: `trash-restore` them, remove the drop-in, reload, and restart tailscaled; clients still hold the old
  RSA line. **After `empty`:** restore the old files from their RETIRED items with `op read` piped into `sudo tee` on the
  host, then the same steps, and `pin` again.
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
- 2026-12-07 00:22 CST: `/plan-devex-review` ended (DX POLISH, run unattended, every question answered from
  evidence; outside voice disabled by config): overall 5/10 to 8/10, two CAP4 and two CAP6 error paths fixed, 12
  decisions in its ledger, 0 unresolved. Applied: clients pin each host's current RSA key before U4, so hosts rotate one
  at a time (KTD11); the scripts never prompt over SSH or trust a key on first use, and `check` never waits on sudo
  (KTD12); errors name values and what changed, and verbs resume (KTD10); `--host` is required; `check` prints `state:`
  and `next:`; R0 starts with a `check` sweep; R4 uses `ssh-copy-id`; R9 ends with a purge-date reminder. Brett's
  answers of 2026-12-07 folded in at the same time: D1 to D3 as S11 to S13, and the KTD6 override as S14 (trash, then
  `empty`), with R10 for a returning host and D5 raised for the router, which has no trash-cli.
- 2026-12-07 00:22 CST: `/plan-eng-review` started.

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
properly, and `check` on the Mac would have sat on a Touch ID prompt when an agent ran it. If `swap` lost its SSH session
halfway, the plan did not say what state the host was in or whether running it again was safe. Old key files were to be
removed with `rm -f`, so a swap that looked wrong ten minutes later had no undo short of 1Password.

### Competitive DX benchmark

| Tool                                | Start → result                                     | Time + evidence type                  | DX choice                                                 | Source                    |
| ----------------------------------- | -------------------------------------------------- | ------------------------------------- | --------------------------------------------------------- | ------------------------- |
| `ssh-audit`                         | install → report of the keys and algorithms served | under 1 min, estimated                | one command, a scored report, read-only                   | in-distribution knowledge |
| dev-sec `ssh_hardening` (Ansible)   | inventory → every host's `HostKey` list enforced   | minutes per run, estimated            | declarative config, idempotent, but no `known_hosts` step | in-distribution knowledge |
| Hand procedure (distribution wikis) | `ssh-keygen` → edit `sshd_config` → restart        | 10 to 15 min a host, estimated        | no pinning; clients meet a changed-key warning            | in-distribution knowledge |
| This plan, before review            | U2 merged → first host rotated                     | over 60 min, estimated                | every host staged before any swap                         | this plan, first draft    |
| This plan, after review             | U2 merged → `check` sweep / first host rotated     | about 2 min / about 30 min, estimated | `check` with `state:`/`next:`; one host at a time         | this plan                 |

Target, decided from the persona's tolerance: the `check` sweep in under 2 minutes, and the first host rotated within
30 minutes of starting R5.3. Neither is measured yet; R0.1 and the first R5.3 pass measure them.

### Magical moment

`check` across every host, at R0.1 and again at R9.6: one screen per host naming what it serves on each port, a `state:`
line, and a `next:` line with the verb to run and whether it is ready. Before the rotation it reads `original`, `next:
stage`; at the end every host reads `rotated` and exits 0. The vehicle is the existing `check` verb; the review added
only the two closing lines and the sample output in U2.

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
`next: run pin --host raspberry --print on a client that trusts it, and append the output here`. Blast radius: `pin`
and `prune` touch only `~/.ssh/known_hosts`; `swap` and `empty` touch only the host's key files and sshd config, and
`empty` is the one step that cannot be undone from the host. No verbose mode is planned; `check` is the diagnostic.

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

- [ ] **T1 (P1, human: ~1h / CC: ~10min)** U2: every `ssh` call carries `BatchMode=yes` and
  `StrictHostKeyChecking=yes`; `host-key-unverified`. Surfaced by Pass 3 (DX-5). Files: `scripts/hostkey-rotate.sh`,
  `tests/hostkey-rotate.bats`. Verify: the stub `ssh` records both options on every call.
- [ ] **T2 (P1, human: ~30min / CC: ~5min)** U2: `check` uses `sudo -n` on every host. Surfaced by Pass 3 (DX-6).
  Verify: the suite's `sudo` stub never sees a call without `-n` from `check`.
- [ ] **T3 (P1, human: ~2h / CC: ~20min)** U2: `changed:` on every error, the `ERR` trap, and `swap` resuming from the
  state it finds. Surfaced by Pass 3 (DX-8). Verify: the kill-between-rename-and-reload case.
- [ ] **T4 (P1, human: ~2h / CC: ~20min)** U2: trash-cli in `swap` and the `empty` verb with its gone-check. Surfaced by
  S14 (DX-10). Verify: the sandbox trash holds the old files after `swap` and nothing after `empty`.
- [ ] **T5 (P2, human: ~30min / CC: ~5min)** U2: `--host` required, `local` for this machine. Surfaced by Pass 2
  (DX-7). Verify: no verb runs without it.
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

## GSTACK REVIEW REPORT

| Review         | Trigger               | Why                             | Runs | Status   | Findings                                                                     |
| -------------- | --------------------- | ------------------------------- | ---- | -------- | ---------------------------------------------------------------------------- |
| CEO Review     | `/plan-ceo-review`    | Scope & strategy                | 0    | none     | none                                                                         |
| Outside Review | codex (plan-review)   | Independent 2nd opinion         | 1    | disabled | `codex_reviews` is disabled in gstack config                                 |
| Eng Review     | `/plan-eng-review`    | Architecture & tests (required) | 0    | pending  | next                                                                         |
| Design Review  | `/plan-design-review` | UI/UX gaps                      | 0    | n/a      | no UI scope                                                                  |
| DX Review      | `/plan-devex-review`  | Developer experience gaps       | 1    | clean    | score: 5/10 → 8/10, TTHW: over 60 min → about 30 min (first host), estimated |

- **OUTSIDE COVERAGE:** codex, plan-review phase, disabled by config; no outside model reviewed this plan.
- **VERDICT:** DX CLEARED; eng review required.

NO UNRESOLVED DECISIONS
