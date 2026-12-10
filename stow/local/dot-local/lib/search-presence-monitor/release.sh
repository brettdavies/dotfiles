# shellcheck shell=bash
# A release is a successful deployment in GitHub's production environment that state/last-release.json does not name.
# shellcheck disable=SC2034,SC2153 # globals are shared with the script that sources this file

spm_release_unreadable() {
  spm_fail release-check-failed "$1" "$SPM_REPO"
}

# spm_find_release: succeeds when a new release is live, leaving SPM_ID, SPM_SHA, and SPM_AT. With no record yet it
# records the live deployment and fails, so a lost file never replays an old release.
spm_find_release() {
  local body line state='' seen
  body=$(gh api "repos/$SPM_REPO/deployments?environment=production&per_page=1") \
    || spm_release_unreadable "gh could not list the production deployments of $SPM_REPO"
  line=$(jq -r 'if length == 0 then "" else .[0] | "\(.id) \(.sha)" end' <<<"$body") \
    || spm_release_unreadable "GitHub's deployment list for $SPM_REPO is not a list of deployments"
  [ -n "$line" ] || return 1
  read -r SPM_ID SPM_SHA <<<"$line"
  [[ $SPM_ID =~ ^[0-9]+$ && $SPM_SHA =~ ^[0-9a-f]{40}$ ]] \
    || spm_release_unreadable "GitHub's newest deployment of $SPM_REPO has no id and commit"
  body=$(gh api "repos/$SPM_REPO/deployments/$SPM_ID/statuses?per_page=1") \
    || spm_release_unreadable "gh could not read the status of deployment $SPM_ID"
  line=$(jq -r 'if length == 0 then "" else .[0] | "\(.state) \(.created_at)" end' <<<"$body") \
    || spm_release_unreadable "GitHub's statuses of deployment $SPM_ID are not a list of statuses"
  read -r state SPM_AT <<<"$line"
  [ "$state" = success ] || return 1
  if [ ! -f "$SPM_OUT/state/last-release.json" ]; then
    spm_record_release
    return 1
  fi
  seen=$(jq -r .deployment_id "$SPM_OUT/state/last-release.json") \
    || spm_release_unreadable "$SPM_OUT/state/last-release.json is not JSON"
  [ "$seen" != "$SPM_ID" ]
}

spm_record_release() {
  local file="$SPM_OUT/state/last-release.json"
  if ! {
    mkdir -p "$SPM_OUT/state" \
      && jq -n --argjson id "$SPM_ID" --arg sha "$SPM_SHA" --arg at "$SPM_AT" \
        '{deployment_id: $id, sha: $sha, deployed_at: $at, seen_at: (now | todate)}' >"$file.new" \
      && mv -f "$file.new" "$file"
  }; then
    spm_fail release-check-failed "$file could not be written" "$file"
  fi
}
