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

| #   | Decision                                                                                                                                                                                                                                                                                      | From       |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------- |
| S1  | RSA-4096 for every replacement key.                                                                                                                                                                                                                                                           | Brief      |
| S2  | One key pair per dev machine: a login key `brett_auth_rsa` and a signing key `brett_sign_rsa`, same file names on every machine, different material. Private keys are never copied between machines. Revoking a machine revokes only its two keys.                                            | Q1, Q4     |
| S3  | The dev machines are the Mac, the Linux server, and the Pi.                                                                                                                                                                                                                                   | Q4         |
| S4  | The Mac's private keys live in the 1Password Private vault, which its agent serves. The Linux server's and the Pi's are backed up in `secrets-dev`, which the Mac's agent does not read.                                                                                                      | Q4         |
| S5  | GPG key `BD20F0E3287686F6` is retired with no replacement.                                                                                                                                                                                                                                    | Q2         |
| S6  | "Retire" means: save to 1Password first, as a Secure Note in `secrets-dev` titled `RETIRED - …`, tagged `retired`, with the purge-after date (six months on) in its notes; verify the saved copy; then delete the key from every computer. Nothing is purged from 1Password before that date. | Q2, item 3 |
| S7  | Host keys rotate in phase one: a new RSA-4096 key on every host, through a script Brett runs, which saves the old keys to 1Password, generates the new key, serves only it, deletes the old files, reloads sshd, and prints the new fingerprint.                                              | Q3         |
| S8  | System OpenSSH only: Ubuntu 24.04's 9.6p1 stays, no Homebrew `openssh`.                                                                                                                                                                                                                       | Brief      |
| S9  | The Pi moves to SSH for GitHub, and signs with its own key.                                                                                                                                                                                                                                   | Q4         |
| S10 | The backfill pass over pre-2024-12-10 commits and the sweep for unpushed commits signed with the old key both run before the old signing key is deleted.                                                                                                                                      | Items 1, 2 |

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
token, which reads all of `secrets-dev`, on the Pi instead. This is an interpretation of S2, sent to the coordinating
session to confirm (D3).

**KTD6. Deletion uses `rm`, not `trash`.** `trash` moves a file into a trash directory on the same disk, which keeps the
key. The scripts delete key files with `rm -f`, after the 1Password copy is verified. ZFS on the NAS and SSDs elsewhere
do not overwrite in place, so `shred` would add nothing.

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
mode.

### High-Level Technical Design

```text
R0 inventory confirm ─┬─ R1 new user keys (3 machines) ─ R2 1P backups ─ R3 GitHub ─ R4 authorized_keys mesh
                      │                                                                       │
U1 key-save-1p ───────┤                                                         U3 merge + pull (user keys, signing)
U2 hostkey-rotate ────┘                                                                       │
                                                                                         R7 verify per machine
R5a stage each host (old keys → 1P, new RSA-4096 aside)                                       │
R5b pin each client (alias lines: old RSA + new RSA)                                          │
U4 merge + pull (HostKeyAlias, RSA-only)                                                      │
R5c swap each host (serve only new RSA, delete old files, restart tailscaled)                 │
R5d prune each client (drop old lines) ──────────────────────────────────────────────────────┤
R8 Pi to SSH                                                                                   │
                                                                          R9 retire: GitHub, authorized_keys, disks, GPG
```

The user-key track (R1 to R4, U3, R7) and the host-key track (R5, U4) are independent until R9. Every step before R9
adds a key or a line beside the old one; R9 is the only step that removes access.

### Assumptions

To verify at execution, each with the step that checks it:

- `op read "op://<vault>/<item>/private key?ssh-format=openssh"` returns an OpenSSH-format private key from an SSH Key
  item (R2, for the Mac's `.pub` export only; the Mac's private keys never leave 1Password).
- `op item create` reads an item template from stdin (`--template /dev/stdin` or `-`); U1 confirms with `--dry-run`.
- 1Password's `op-ssh-sign` signs with an RSA key (R7.3; undocumented, so it is a stop condition).
- OpenSSH on the Mac uses an agent key for an `IdentityFile` whose private file is absent and whose `.pub` exists
  (R7.1).
- The router's Dropbear is 2020.79 or newer, so it serves `rsa-sha2-256`; OpenSSH 9.x clients refuse `ssh-rsa` SHA-1
  host signatures (R0).

### Open decisions

Sent to the coordinating session; each has a recommendation, and the plan works with it until answered.

- **D1. The two unidentified Ed25519 keys in the NAS's root `authorized_keys`** (`SHA256:cgyf…wQo`, `SHA256:WHiV…xJE`).
  Neither matches a key found on Brett's machines or on GitHub. Recommendation: remove both at R9 unless R0 identifies
  an owner; any tool that used one gets an RSA-4096 key of its own.
- **D2. The router and the second LAN server answered "No route to host" on 2026-12-06.** Recommendation: R0 tries
  again; if either is still down, R9 proceeds without it, since retiring the old private key everywhere makes its
  `authorized_keys` line inert, and the host gets U2 and the mesh lines when it returns.
- **D3. KTD5's reading of "never copied"** (the Pi's keys stream through the Linux server's `op` into `secrets-dev`).
  Recommendation: accept.
- **D4. The ML-DSA path conflicts with S8.** See [ML-DSA path](#ml-dsa-path). No action now.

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
| two NAS root keys       | Ed25519                       | `SHA256:cgyf…wQo`, `SHA256:WHiV…xJE` | unknown                                                            | the NAS's root `authorized_keys` (D1)                                                                                 |

The NAS keeps root's `authorized_keys` at `/boot/config/ssh/root/authorized_keys`; `/root/.ssh` links to it. The Linux
server runs no ssh-agent. The Mac's agent is 1Password's, serving the Private vault.

### Host keys

| Host                  | sshd                                 | Ed25519           | ECDSA P-256       | RSA (bits)             | Other                               |
| --------------------- | ------------------------------------ | ----------------- | ----------------- | ---------------------- | ----------------------------------- |
| the Linux server      | OpenSSH 9.6p1, Tailscale SSH on 22   | `SHA256:EaL2…AzA` | `SHA256:MmMt…AqE` | `SHA256:kGfS…9to` 3072 |                                     |
| the Pi                | OpenSSH 9.2p1, Tailscale SSH on 22   | `SHA256:W4OR…2xc` | `SHA256:Eblf…5CY` | `SHA256:4Hy5…Ze0` 3072 |                                     |
| the NAS               | OpenSSH 10.4p1 on 5922, Tailscale 22 | `SHA256:byJF…Ffc` | `SHA256:mdSW…sRE` | `SHA256:h//8…cxg` 3072 | `mldsa44_ed25519` `SHA256:uQDc…hWY` |
| the Mac               | OpenSSH 10.3p1 (launchd)             | `SHA256:bopx…BIA` | `SHA256:YPBu…Kqk` | `SHA256:Ro6T…0JU`      | no Tailscale SSH (no `sshHostKeys`) |
| the router            | Dropbear (version unknown)           | unreachable       | unreachable       | unreachable            | R0                                  |
| the second LAN server | unknown                              | unreachable       | unreachable       | unreachable            | R0                                  |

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

**Goal:** one command that stores a private key in `secrets-dev` with the conventions of S6, then reads the stored copy
back and checks its fingerprint, without the key reaching an argv, an environment variable, or a file.

**Interface:**

```text
scripts/key-save-1p.sh --role <login|signing|host|machine> --machine <name> --path <path-on-that-machine>
                       [--retired] [--dry-run] < private-key
```

- Reads the OpenSSH private key on stdin. Derives the public key and fingerprint with `ssh-keygen -y` and `-l` reading
  the key from a pipe on a file descriptor, never a temporary file.
- Title: `SSH Key - <role> <basename of path> (<machine>)`, or `RETIRED - SSH Key - …` with `--retired`.
- Tags: `ssh`, `<machine>`, plus `retired` with `--retired`.
- Fields: `private key` (concealed), `public key`, `fingerprint`, `key type`, `machine`, `path` (text).
- Notes: what the key does, where it is installed, the date saved, and with `--retired` the retired date and
  `Purge after: <date six months on>`.
- Category Secure Note, vault `secrets-dev`, set in one constant at the top of the script.
- After `op item create`, reads the item's `public key` field back and compares its fingerprint with the derived one.
- Prints `saved: <fingerprint> <item id> <title>` on success.

**Errors:** `bad-usage` (2); `not-a-private-key` (3), when `ssh-keygen -y` cannot read stdin; `op-missing` (3);
`op-save-failed` (1); `fingerprint-mismatch` (1), which also names the item id so the operator can archive it.

**Tests (`tests/key-save-1p.bats`, `# run-tests: parallel`):** a stub `op` on `PATH` records its argv and stdin to
`BATS_TEST_TMPDIR`. Each test generates a throwaway key in `setup_file` (`ssh-keygen -t rsa -b 1024` is enough and is
fast) and asserts:

- the stub's recorded argv never contains the private key's base64 body, and the JSON on its stdin does;
- title, tags, notes, and purge-after date for `--retired` and without it, with the date fixed through `DATE_STUB`;
- `fingerprint-mismatch` when the stub returns a different public key;
- `not-a-private-key` for a public key on stdin;
- no em dash anywhere in the JSON.

**Docs:** AGENTS.md gains a short "Keys in 1Password" paragraph under Git Authentication naming the script, the vault,
and the RETIRED convention.

### U2. `scripts/hostkey-rotate.sh`: rotate one host's sshd key

**Goal:** the script S7 asks for, plus the client-side steps that keep `known_hosts` in step (KTD2).

**Where it runs:** on the Linux server or the Mac, as Brett, where `op` works. `--host <alias>` drives a remote host
over SSH, sending the script itself to `bash -s` and prefixing `sudo -n` unless the remote user is root (the NAS). With
no `--host` it acts on the local machine through `sudo`, which on the Mac prompts for Touch ID. The script is bash
3.2-compatible, because `sudo`'s `secure_path` on the Mac resolves `/bin/bash`.

**Verbs:**

| Verb    | Side   | What it does                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ------- | ------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `check` | host   | Read-only. Prints the platform, OpenSSH version, the `HostKey` paths `sshd -T` reports, each `ssh_host_*_key` file with type, bits, and fingerprint, any keys in `$TAILSCALE_VAR/ssh`, and the keys served on the sshd port. Exit 0 when sshd serves exactly one RSA key of 4096 bits or more and tailscaled holds no RSA key of its own, 1 otherwise.                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `stage` | host   | Refuses on Dropbear (`unsupported-sshd`) and when tailscaled holds keys of its own (`tailscale-own-keys`). Streams each `ssh_host_*_key` private key over SSH into `scripts/key-save-1p.sh --retired --role host`, collecting each verified fingerprint. Generates the new key at `/etc/ssh/ssh_host_rsa_key.new` with `ssh-keygen -t rsa -b 4096 -N ''`, or reuses one already staged at 4096 bits. Writes the verified fingerprints to `/etc/ssh/hostkey-rotate.saved` (root, 0600). Prints old and new fingerprints and the `pin` command.                                                                                                                                                                                                                                                                     |
| `pin`   | client | Reads `/etc/ssh/ssh_host_rsa_key.pub` and, when staged, `ssh_host_rsa_key.new.pub` over the current, authenticated connection (no sudo; host public keys are world-readable), and appends `<alias> ssh-rsa …` lines for each to `~/.ssh/known_hosts`. Caches every old public key of the host in `${XDG_STATE_HOME:-~/.local/state}/hostkey-rotate/<alias>.old`. `--print` writes the lines to stdout instead, for a client without dotfiles. `--new-only` writes only the new key's line.                                                                                                                                                                                                                                                                                                                        |
| `swap`  | host   | Refuses unless every `ssh_host_*_key` other than the staged one is listed in `hostkey-rotate.saved` (`old-keys-not-saved`). Moves the old RSA pair aside, moves the staged pair to `/etc/ssh/ssh_host_rsa_key{,.pub}`, and installs `config/ssh/sshd_config.d/10-hostkey-rsa.conf` (`HostKey /etc/ssh/ssh_host_rsa_key`). Runs `sshd -t`, then checks that `sshd -T` lists that one `HostKey`, reloads sshd, and reads back with `ssh-keyscan` on the host's own sshd port. Any failure restores the old pair, removes the drop-in, reloads, and exits 1 (`sshd-config-invalid`, `extra-hostkey`, `readback-mismatch`). On success it deletes every old key file and the marker, and, when Tailscale SSH is on, schedules a tailscaled restart five seconds later in a detached unit. Prints the new fingerprint. |
| `prune` | client | Removes from `~/.ssh/known_hosts` every line whose key is in the cached old set for `<alias>`, under any name, hashed or not, then deletes the cache.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |

**Platform specifics in `swap`:**

- Ubuntu and Raspberry Pi OS: drop-in under `/etc/ssh/sshd_config.d/`, which the stock `Include` reads first; reload
  with `systemctl reload ssh.service` when active. On Ubuntu 24.04 socket activation, a stopped `ssh.service` starts
  with the new config at the next connection.
- macOS: drop-in under `/etc/ssh/sshd_config.d/` (the Mac's `sshd_config` includes it at line 18, before Apple's
  `100-macos.conf`); no reload, because launchd starts sshd per connection.
- Unraid (the NAS): no `Include`, so `swap` inserts the `HostKey` line ahead of the first `Match` in both
  `/boot/config/ssh/sshd_config` and `/etc/ssh/sshd_config`. It also writes the new pair to `/boot/config/ssh/` and
  deletes the old ones there, because `rc.sshd` copies `/boot/config/ssh/*` into `/etc/ssh` at boot. Reload with
  `/etc/rc.d/rc.sshd reload`.
- On every platform, the OS regenerates missing default host keys: Debian's postinst, macOS's `sshd-keygen-wrapper`,
  Unraid's `ssh-keygen -A` at boot. Those files are never served, because the `HostKey` line names only the RSA key, and
  `check` reports them so a later run can delete them.

**Errors (closed set):** `bad-usage` (2), `sudo-refused` (3), `unsupported-platform` (3), `unsupported-sshd` (3),
`tailscale-own-keys` (3), `not-staged` (3), `old-keys-not-saved` (3), `sshd-config-invalid` (1), `extra-hostkey` (1),
`readback-mismatch` (1), `save-failed` (1, from U1). Each prints a `next:` line with the command that resolves it.

**Tests (`tests/hostkey-rotate.bats`, `# run-tests: parallel`):**

- `HOSTKEY_ETC` and `HOSTKEY_BOOT` point the script at sandbox directories, the way `SYSCTL_PROC_DIR` does for
  `sysctl-deploy.sh`. Stubs, written once in `setup_file` and `chmod 555`: `sudo` (runs its arguments), `ssh` (runs the
  remote command locally), `sshd` (`-t` reads a fail flag; `-T` prints the drop-in's `HostKey` lines), `ssh-keyscan`
  (prints the sandbox's served keys), `systemctl`, `systemd-run`, and `key-save-1p.sh` (records and succeeds), with
  `uname` through `stub_uname` from `tests/lib/platform.bash`.
- Real `ssh-keygen` makes the keys, at RSA-1024 for the old set; `stage` is tested with the bit size taken from
  `HOSTKEY_BITS`, which only the suite sets, so it stays fast.
- Cases: stage saves every old key and writes the marker; stage refuses Dropbear and own tailscaled keys; swap refuses
  an unsaved key file; swap rolls back on `sshd -t` failure and on a read-back mismatch, leaving the old pair in place;
  swap on Unraid edits both configs ahead of the first `Match` and both key directories; `pin` writes alias lines for
  old and new keys; `prune` removes hashed and plain lines by key match and leaves other hosts' lines; `check` exits 1
  for a tailscaled RSA key.

**Docs:** an AGENTS.md section "SSH Host Keys (`config/ssh/sshd_config.d/`)" under System-Level config, in the shape of
the sysctl and PAM sections: what the drop-in does, the five verbs, that Brett runs it, and that a host's own key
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

**Gate:** R5a and R5b done: every in-service host is staged, and every client has its alias lines for every such host.

**Changes (`stow/ssh/dot-ssh/config`, encrypted):** each owned host's `Host` block gains `HostKeyAlias <alias>` (the
alias `pin` wrote) and `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`; `bd-tunnel` and `bd-dev` take
`HostKeyAlias bigdaddy`; `github.com` and `gist.github.com` take the same `HostKeyAlgorithms`. A host D2 leaves out of
service is left untouched until it returns.

**Tests (`tests/ssh-config.bats`):**

- The public aliases resolve `hostkeyalias` to their canonical alias (`bigdaddy` for `bd-tunnel` and `bd-dev`) and
  `hostkeyalgorithms rsa-sha2-512,rsa-sha2-256`.
- Every name in `named_hosts` that resolves a `hostkeyalias` also resolves the RSA-only algorithms, which covers the
  hosts the public test cannot name.
- `github.com` and `gist.github.com` resolve the RSA-only algorithms.

### U5. The Pi moves to SSH

No repo change unless R0 finds one is needed; the steps are R8. The dotfiles gitconfig's
`url."git@github.com:".insteadOf` and gh's per-host `git_protocol: ssh` in `hosts.yml` are what move a host to SSH.
`stow/gh/dot-config/gh/config.yml` sets `git_protocol: https` globally, but `hosts.yml`'s `github.com` entry overrides
it. The Pi currently shows HTTPS remotes, a signing config, and no `github.com` line in `known_hosts`, so either the git
package is not stowed there or its checkout predates the `insteadOf`; R0 tells which.

### U6. Operator runbook

The [Runbook](#runbook) below. Brett runs it; the steps marked "slot" can be handed to an agent slot on the Linux
server.

---

## Runbook

Commands run from the Linux server's `~/dotfiles` unless a step says otherwise. `<router>` and `<lan-server>` stand for
the two aliases in the encrypted SSH config.

### R0. Confirm the inventory

1. 1Password, on the Mac: list the SSH Key items the agent serves (`ssh-add -l` with the 1Password socket) and confirm
   only `brett_ed25519` is there.
2. The router and the second LAN server: `ssh <router> 'dropbear -V 2>&1; ls /etc/dropbear'` and
   `ssh <lan-server> 'ssh -V; uname -a'`. Dropbear older than 2020.79 has no `rsa-sha2-256`: stop and decide whether to
   upgrade OpenWrt first. Still unreachable: apply D2.
3. The NAS: identify the two unknown root keys (D1), and confirm nothing uses `pool_ed25519`
   (`rg -l pool_ed25519 /boot/config` and the NAS's known_hosts lines, `ssh-keygen -lf`).
4. The Pi: `readlink ~/.gitconfig; ls ~/dotfiles; gh config get git_protocol -h github.com`; which host its ECDSA
   `known_hosts` line is for.
5. Tailscale SSH: on each of the Linux server, the Pi, and the NAS, `sudo ls "$TAILSCALE_VAR/ssh"` (Linux default
   `/var/lib/tailscale/ssh`; on the NAS, the plugin's state directory) is empty or absent. `hostkey-rotate.sh check`
   reports the same.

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

Append each machine's `brett_auth_rsa.pub` to `authorized_keys` on every other owned host, leaving old lines in place:

| Host                  | Lines added                   | File                                    |
| --------------------- | ----------------------------- | --------------------------------------- |
| the Linux server      | the Mac's, the Pi's           | `~/.ssh/authorized_keys`                |
| the Mac               | the Linux server's, the Pi's  | `~/.ssh/authorized_keys`                |
| the Pi                | the Mac's, the Linux server's | `~/.ssh/authorized_keys`                |
| the NAS               | all three                     | `/boot/config/ssh/root/authorized_keys` |
| the router            | all three                     | `/etc/dropbear/authorized_keys`         |
| the second LAN server | all three                     | `/root/.ssh/authorized_keys`            |

Check, from each machine to each host, with the new key only:
`ssh -o IdentitiesOnly=yes -o IdentityFile=~/.ssh/brett_auth_rsa -o PreferredAuthentications=publickey <alias> true`.
The Tailscale routes accept any tailnet identity, so the check uses the LAN route (port 5922) where one exists.

### R5. Rotate the host keys

Per host, in this order: the Pi, the NAS, the second LAN server, the Linux server, the Mac, then the router by hand.

- **R5a, stage:** `scripts/hostkey-rotate.sh stage --host <alias>` (no `--host` on the Mac itself). Check: one `saved:`
  per old key file, and the new fingerprint.
- **R5b, pin:** on the Linux server and the Mac, `scripts/hostkey-rotate.sh pin --host <alias>`; for the Pi,
  `scripts/hostkey-rotate.sh pin --host <alias> --print | ssh raspberry 'cat >> ~/.ssh/known_hosts'`.
- **U4 merges** once every in-service host is staged and pinned on every client, then `git pull` on the Linux server and
  the Mac. Check: `ssh -v <alias> true` on each client shows `kex: host key algorithm: rsa-sha2-512` and matches the old
  RSA key.
- **R5c, swap:** `scripts/hostkey-rotate.sh swap --host <alias>`. Check:
  `scripts/hostkey-rotate.sh check --host <alias>` exits 0 after tailscaled's restart, and `ssh -v <alias> true` shows
  the new fingerprint, over the tailnet and the LAN.
- **R5d, prune:** `scripts/hostkey-rotate.sh prune --host <alias>` on the Linux server and the Mac; on the Pi,
  `ssh raspberry ssh-keygen -R <alias>` and then `pin --new-only --print` piped as in R5b.
- **The router (by hand):** save each `/etc/dropbear/dropbear_*_host_key` to 1Password with `key-save-1p.sh --retired`
  after converting with `dropbearconvert dropbear openssh`; `dropbearkey -t rsa -s 4096` to a new file; set the UCI
  `keyfile` list to it alone; pin, restart dropbear, check, delete the old files, prune.

The swap restarts tailscaled, which drops open Tailscale sessions to that host. Run each swap from a LAN session or from
another machine.

### R6. Merge U3 and switch signing

1. Merge U3, then `git pull` on the Linux server and the Mac.
2. On the Linux server and the Pi, edit `~/.config/git/local`: `signingkey = ~/.ssh/brett_sign_rsa`. `stow-deploy`
   copies the template only when the file is absent, so an existing file needs the edit.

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

1. If R0 found the dotfiles checkout and the git package on the Pi: `git pull` and
   `scripts/stow-deploy --headless --only git gh`. Otherwise:
   `git config --global url.git@github.com:.insteadOf https://github.com/` and
   `gh config set -h github.com git_protocol ssh`.
2. Seed `github.com` in the Pi's `known_hosts` from GitHub's published keys, not from a first connection: `gh api meta
   --jq '.ssh_keys[] | select(startswith("ssh-rsa")) | "github.com " + .' | ssh raspberry 'cat >> ~/.ssh/known_hosts'`.
3. Check on the Pi: `git -C <repo> ls-remote origin HEAD` succeeds over SSH, and R7.3 and R7.4 pass.

### R9. Retire

Only after R7 passes on all three machines.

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
4. **`authorized_keys`:** remove the `SHA256:n4Up…Cc4` line from the Linux server, the Pi, and the NAS (both NAS paths
   are the same file); remove `bigdaddy_ed25519` from the Mac's; apply D1 on the NAS.
5. **Private files:**
   - The Mac: in 1Password, move the `brett_ed25519` SSH Key item from Private to `secrets-dev`, retitle it
     `RETIRED - SSH Key - login and signing brett_ed25519 (shared)`, tag `retired`, and add the notes of S6. Moving it
     out of Private stops the agent offering it. Then delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The Linux server: `key-save-1p.sh --retired --role machine --machine bigdaddy --path ~/.ssh/bigdaddy_ed25519`, then
     delete `bigdaddy_ed25519` and `brett_ed25519` with their `.pub` files. The shared key's 1Password copy is the one
     moved above.
   - The Pi: delete `~/.ssh/brett_ed25519` and its `.pub`.
   - The NAS: `ssh pool 'cat /boot/config/ssh/root/pool_ed25519' | scripts/key-save-1p.sh --retired --role machine
     --machine pool --path /boot/config/ssh/root/pool_ed25519`, then delete it and its `.pub`.
6. **Check:** `rg -l 'ssh-ed25519|ecdsa-sha2-nistp256' ~/.ssh/authorized_keys` finds nothing on each host;
   `gh api users/brettdavies/keys`, `ssh_signing_keys`, and `gpg_keys` list only RSA-4096 keys and no GPG key;
   `scripts/hostkey-rotate.sh check --host <alias>` exits 0 for every host.

---

## Retirement policy

| Key                    | Leaves GitHub                  | Leaves `authorized_keys` | Leaves disks         | Why this order                                                      |
| ---------------------- | ------------------------------ | ------------------------ | -------------------- | ------------------------------------------------------------------- |
| old login (`n4Up…Cc4`) | R9.1, after R7 on all machines | R9.4                     | R9.5                 | Removing access last keeps every caller working until its key moved |
| old signing (same key) | R9.2, after backfill and sweep | n/a                      | R9.5                 | KTD8: verification records persist only once created                |
| GPG `BD20F0E3287686F6` | R9.3                           | n/a                      | R9.3, both keyrings  | KTD9: it signed nothing                                             |
| `bigdaddy_ed25519`     | never registered               | R9.4, the Mac            | R9.5                 | KTD1: the Linux server's `brett_auth_rsa` takes its job             |
| `pool_ed25519`         | never registered               | none found               | R9.5                 | R0 confirms nothing uses it                                         |
| host keys              | n/a                            | n/a                      | R5c, after R5a saves | S7; clients pinned before the swap                                  |

Every row is saved to 1Password before its disk copies go, and stays there until its purge-after date.

## Rollback

- **Before R9:** every step only added. Revert U3 or U4 with a revert PR to `dev` and `git pull`; the old keys are still
  registered and authorized, and clients still hold the old RSA alias line until R5d.
- **A failed swap** restores itself (U2). **A swap that succeeded but must be undone:** restore the old files from their
  RETIRED items with `op read` piped into `sudo tee` on the host, remove the drop-in, reload, and `pin` again.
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
