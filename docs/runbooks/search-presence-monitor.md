# Search presence monitor

The Linux server measures anc.dev's standing in Google, Bing, Brave, Common Crawl, and Anthropic's web search with
`search-presence-monitor`, which runs the search-presence skill. Each run writes a dated report and a Google
request-indexing queue, and fails its systemd unit when something gets worse.

## What runs when

| Timer                           | When             | What the run does                                                              |
| ------------------------------- | ---------------- | ------------------------------------------------------------------------------ |
| `search-presence-weekly.timer`  | Monday 09:30 UTC | Every check at full depth. Sends nothing                                       |
| `search-presence-release.timer` | Every 30 minutes | Acts only on a new successful production deployment: IndexNow, then the checks |

Both read `search-presence.toml` from `~/dev/agentnative-site` and run the skill from
`~/.claude/skills/search-presence`.

A `systemctl --user` command run from an agent session needs the user bus named first:

```bash
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$UID}
```

## Sync the checkouts

The skill comes from `~/dev/agent-skills` and the config from `~/dev/agentnative-site`, and a merge in either repo
reaches the monitor only once its checkout moves. After a change to the skill or the config:

```bash
git -C ~/dev/agent-skills fetch -q origin && git -C ~/dev/agent-skills merge --ff-only origin/main
git -C ~/dev/agentnative-site fetch -q origin && git -C ~/dev/agentnative-site merge --ff-only origin/dev
uv run --script ~/.claude/skills/search-presence/scripts/fleet.py validate \
  --config ~/dev/agentnative-site/search-presence.toml
```

## Turn it on

[Sync the checkouts](#sync-the-checkouts), record the [IndexNow baseline](#record-the-indexnow-baseline) and
[the current release](#record-the-current-release), then:

```bash
cd ~/dotfiles && git pull --ff-only && scripts/stow-deploy --headless --only local &&
  systemctl --user enable --now search-presence-weekly.timer search-presence-release.timer
systemctl --user list-timers 'search-presence-*'
```

Run the first weekly pass by hand. It takes over half an hour, most of it Bing's pace:

```bash
systemctl --user start --no-block search-presence-weekly.service
systemctl --user show -p ActiveState -p Result -p ExecMainStatus -p ExecMainExitTimestamp search-presence-weekly.service
```

It has finished once `ActiveState` is `inactive` or `failed` and `ExecMainExitTimestamp` is later than the moment you
started it. Until then, `Result` and `ExecMainStatus` can describe an earlier run, and a unit that has never run reads
`success` and 0.

## Keys

The monitor reads each key from the `secrets-dev` vault through the 1password skill's `read_field.sh`, and takes the
service account token from the `OP_SERVICE_ACCOUNT_TOKEN` line of `~/.secrets`. It asks for each item by the ID in
`stow/local/dot-local/lib/search-presence-monitor/keys.sh`, so an item that is deleted and created again needs its new
ID there.

| 1Password item                              | Fields                       | ID in `keys.sh`      |
| ------------------------------------------- | ---------------------------- | -------------------- |
| `OpenSEO API Key - Claude Code (openseo)`   | `credential`, `hostname`     | `SPM_OPENSEO_ITEM`   |
| `Bing Webmaster API Key - Personal Account` | `credential`                 | `SPM_BING_ITEM`      |
| `Brave Search API Key (Free)`               | `credential`                 | `SPM_BRAVE_ITEM`     |
| `Anthropic API Key - Streams`               | `credential`, `workspace_id` | `SPM_ANTHROPIC_ITEM` |

## Outputs

Everything lands in `~/dev/agentnative-site/.context/search-presence/`. `<name>` is `<date>-weekly` or
`<date>-release-<commit>`, with `-2` added for a second run that day.

| Path                        | Holds                                                                      |
| --------------------------- | -------------------------------------------------------------------------- |
| `reports/<name>.md`         | The report: what got worse, then findings and the request-indexing queue   |
| `reports/<name>.worse.json` | What got worse, as JSON                                                    |
| `queue.tsv`                 | The pages to request indexing for, in business order. Rebuilt each run     |
| `requests.tsv`              | The requests made by hand, with Google's status before and after           |
| `brave-submissions.tsv`     | Pages submitted to Brave through its form: `url`, `date`, `result`, `note` |
| `alert.md`                  | Present only while something is [unacknowledged](#the-alert)               |
| `submit/<name>.json`        | A release run's IndexNow report                                            |
| `logs/<name>.log`           | Everything the skill's scripts printed                                     |
| `state/last-release.json`   | The last release the monitor acted on                                      |

To request indexing, work `queue.tsv` from the top in Search Console, then record what you requested with the
`request_log.py add` command the report prints.

## The alert

A run writes `alert.md` when something got worse, or when a release run could not send IndexNow or finish a step. While
the file exists, every run of either unit fails, and each agent session on the server starts by naming the failed unit
with its status text.

To acknowledge it, read the file and both units' state first, because the reset also clears a weekly run's own failure:

```bash
cat ~/dev/agentnative-site/.context/search-presence/alert.md
systemctl --user show -p Result -p StatusText search-presence-weekly.service search-presence-release.service
```

Then:

```bash
trash ~/dev/agentnative-site/.context/search-presence/alert.md &&
  systemctl --user reset-failed search-presence-weekly.service search-presence-release.service
```

## Errors

`search-presence-monitor` exits 0 when nothing got worse, 1 when something did or `alert.md` is waiting, 2 when it could
not run, and 75 when a release run found another run holding a lock (the unit counts that as success and the next tick
retries). An exit of 2 names one of these reasons, on stderr or, with `--json`, in `reason`. The units' journal has the
line:

```bash
journalctl --user -u 'search-presence-*' -p err -n 50
```

### usage

An argument is missing or wrong, and `value` names it. `search-presence-monitor --help` lists them. When a unit reports
it, fix its `ExecStart=` in `stow/local/dot-config/systemd/user/` and run `systemctl --user daemon-reload`.

### item-unreadable

A 1Password field could not be read. `value` is the item's title, the message names the field, and no check ran. This
reads one field as the monitor does, by the item's ID and with the token from `~/.secrets`, and prints `readable` when
it works. Put the item's variable from [Keys](#keys) and the field from the message in place of `SPM_OPENSEO_ITEM` and
`credential`:

```bash
bash -c '. ~/.local/lib/search-presence-monitor/keys.sh
  OP_SERVICE_ACCOUNT_TOKEN=$(spm_token ~/.secrets) ~/.claude/skills/1password/scripts/read_field.sh \
    "$SPM_OPENSEO_ITEM" credential >/dev/null && echo readable'
```

When it does not, check that the `OP_SERVICE_ACCOUNT_TOKEN` line in `~/.secrets` is current, and that the ID in
`keys.sh` is still the item's. Once it reads, the release unit retries on its next tick. A weekly run that failed waits
until Monday unless you start it again with `systemctl --user start --no-block search-presence-weekly.service`.

### config-missing

`~/dev/agentnative-site` has no `search-presence.toml`. [Sync the checkouts](#sync-the-checkouts), which ends by
validating the file. The release unit retries on its next tick. A weekly run that failed waits until Monday unless you
start it again with `systemctl --user start --no-block search-presence-weekly.service`.

### release-check-failed

The newest production deployment could not be read from GitHub, or `state/last-release.json` could not be read or
written. The message says which:

- **`last-release.json is not JSON`:** the state file is damaged.
  [Record the current release](#record-the-current-release) again. The `gh api` command the error prints does not repair
  it.
- **`last-release.json could not be written`:** `value` is the file's path, and there is no command to run. Free disk
  space or fix that directory's permissions soon, because until the write works each release tick runs the same release
  again.
- **Anything else:** GitHub could not be read, and `value` is the repository. Run this as the user the units run as;
  `gh auth status` shows whether its login still works:

```bash
gh api 'repos/brettdavies/agentnative-site/deployments?environment=production&per_page=1'
```

### step-failed

A step of the run failed, and `value` names it: `fleet`, `request_log`, `queue`, `worse`, `render`, `submit`, or
`monitor-lock` (a weekly run waited two hours for another run to finish). The message carries the skill script's reason,
`logs/<name>.log` has everything it printed, and with `--json`, `cause` holds its whole error. Fix what they name,
[acknowledge the alert](#the-alert) if the run left one (every run fails while `alert.md` exists), then run the checks
again:

```bash
systemctl --user start --no-block search-presence-weekly.service
```

A release run records its deployment even when a step fails, so starting the release unit again does nothing for that
release. The weekly run repeats every check. A failed IndexNow send does not stop the run: it adds a
`step-failed: submit` line to `alert.md`, and the next release's run sends the unsent pages.

## Run a skill script by hand

A skill script that talks to OpenSEO takes its key and URL from the environment of that one command:

```bash
rf=~/.claude/skills/1password/scripts/read_field.sh
item="OpenSEO API Key - Claude Code (openseo)"
OPENSEO_API_KEY=$("$rf" "$item" credential) OPENSEO_URL="https://$("$rf" "$item" hostname)/mcp" \
  uv run --script ~/.claude/skills/search-presence/scripts/<script>.py <arguments>
```

## Record the IndexNow baseline

IndexNow sends only pages whose content changed since the last accepted send, so a site it has never sent for needs a
starting point. Until one is recorded, a release run sends nothing and adds `indexnow-first-run` to `alert.md`. This
records every current page as already sent, and sends nothing. `--crawler-hints` takes the value the release unit has:

```bash
rf=~/.claude/skills/1password/scripts/read_field.sh
item="OpenSEO API Key - Claude Code (openseo)"
OPENSEO_API_KEY=$("$rf" "$item" credential) OPENSEO_URL="https://$("$rf" "$item" hostname)/mcp" \
  uv run --script ~/.claude/skills/search-presence/scripts/submit.py \
  --config ~/dev/agentnative-site/search-presence.toml \
  --channel indexnow --crawler-hints on --first-run baseline --apply --json
```

## Record the current release

The release run acts on a deployment `state/last-release.json` does not name. With no file, its first run records the
newest deployment and acts on nothing, so writing the file before the timers are on means a release that lands in
between still gets acted on. This writes it for the newest production deployment, and writes nothing while that
deployment is still running:

```bash
api=repos/brettdavies/agentnative-site/deployments
read -r id sha < <(gh api "$api?environment=production&per_page=1" --jq '.[0] | "\(.id) \(.sha)"')
read -r state at < <(gh api "$api/$id/statuses?per_page=1" --jq '.[0] | "\(.state) \(.created_at)"')
dir=~/dev/agentnative-site/.context/search-presence/state
[ "$state" = success ] && mkdir -p "$dir" && jq -n --argjson id "$id" --arg sha "$sha" --arg at "$at" \
  '{deployment_id: $id, sha: $sha, deployed_at: $at, seen_at: (now | todate)}' >"$dir/last-release.json"
```

## Crawler Hints

The release unit passes the anc.dev zone's Crawler Hints state in `--crawler-hints`. After turning Crawler Hints on or
off for the zone, change that flag in `stow/local/dot-config/systemd/user/search-presence-release.service`, merge it,
pull on the server, and run `systemctl --user daemon-reload`. To read the zone's current state:

```bash
token=$(~/.claude/skills/1password/scripts/read_field.sh "CF Token - Wrangler ($(hostname -s))" credential)
CF_HINTS_TOKEN="$token" uv run --script ~/.claude/skills/search-presence/scripts/crawler_access.py \
  hints --zone anc.dev --token-env CF_HINTS_TOKEN
```

## Budgets

| Resource                      | Limit                                                 | What the monitor uses                                   |
| ----------------------------- | ----------------------------------------------------- | ------------------------------------------------------- |
| Search Console URL Inspection | 2,000 a day per property, shared by every client      | Under 500 on its worst day                              |
| Request indexing              | A small unpublished daily allowance                   | Done by hand down `queue.tsv`; stop when Google says so |
| Bing URL info                 | Throttles bursts                                      | One lookup every 8 s; a full pass is about 33 minutes   |
| Brave Search API, free key    | 1 a second, 2,000 a month                             | About 150 a month                                       |
| Answer engines                | 10 USD a month across the API lanes                   | About 4.40 USD a month at 8 releases                    |
| IndexNow                      | No published rate; resending unchanged pages is wrong | One send per release, changed pages only                |
| GitHub API                    | 5,000 an hour                                         | 2 calls every 30 minutes                                |

Nothing the monitor runs calls DataForSEO, and no answer-engine lane runs but Anthropic and the free Brave key.

## Reconnect Search Console

An `api-error` whose next step is `webmaster-console` means OpenSEO has lost its Search Console connection. Sign in to
OpenSEO, open the anc.dev project's Integrations, connect with Google, and bind the `anc.dev` property. The one-time
setup behind that button is in [the OpenSEO runbook](openseo.md#search-console).

## Pause

```bash
systemctl --user disable --now search-presence-weekly.timer search-presence-release.timer
```

A stow deploy leaves a disabled timer off, and `bash scripts/host-jobs-enable.sh` leaves these two alone. To resume:

```bash
systemctl --user enable --now search-presence-weekly.timer search-presence-release.timer
```
