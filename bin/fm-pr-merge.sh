#!/usr/bin/env bash
# Merge a task's PR after recording pr= and any available pr_head= through
# bin/fm-pr-check.sh, so teardown can verify landed work after squash merges.
# The full canonical GitHub PR URL is parsed by bin/fm-pr-lib.sh and the derived
# owner/repository and PR number are passed to gh-axi as separate arguments.
#
# Merge method defaults to --squash when the caller passes none of --squash,
# --merge, --rebase, or --method after the optional -- separator. Extra args
# must not include --repo or -R because the repository comes only from the URL.
# Before merging, bin/fm-pr-base-check.sh must pass against the task's project
# clone. Pass --override-pr-base-check after the optional -- separator only for
# a deliberate, visible override; the flag is not passed to gh-axi.
# Usage: fm-pr-merge.sh <task-id> <pr-url> [-- <extra args>]
#   --override-pr-base-check  merge after a failed base-content guard.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

if [ "$#" -lt 2 ]; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
ID=$1
RAW_URL=$2
# bin/fm-pr-lib.sh parses GitLab merge request URLs so the watcher can follow
# them, but this path still addresses only GitHub by owner/repository. The
# provider check holds that refusal exactly as it was until merge parity lands.
if ! fm_pr_task_id_valid "$ID" || ! fm_pr_url_parse "$RAW_URL" \
  || [ "$FM_PR_PROVIDER" != github ]; then
  echo "error: invalid PR merge request" >&2
  exit 2
fi
URL=$FM_PR_URL
PR_OWNER=$FM_PR_OWNER
PR_REPO=$FM_PR_REPO
PR_NUMBER=$FM_PR_NUMBER
shift 2
[ "${1:-}" = "--" ] && shift

OVERRIDE_BASE_CHECK=false
merge_extra_args=()
for arg in "$@"; do
  if [ "$arg" = "--override-pr-base-check" ]; then
    OVERRIDE_BASE_CHECK=true
  else
    merge_extra_args+=("$arg")
  fi
done

caller_has_merge_method() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --squash|--merge|--rebase|--method|--method=*) return 0 ;;
    esac
  done
  return 1
}

reject_repo_overrides() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --repo|--repo=*|-R|-R?*)
        echo "error: extra merge arguments must not override the repository" >&2
        return 1
        ;;
    esac
  done
}

if [ "${#merge_extra_args[@]}" -gt 0 ]; then
  reject_repo_overrides "${merge_extra_args[@]}" || exit 1
fi

# Task-derived paths are constructed only after the canonical ID validation.
META="$STATE/$ID.meta"
if [ ! -f "$META" ] || [ -L "$META" ]; then
  echo "error: task metadata is unavailable" >&2
  exit 1
fi

"$SCRIPT_DIR/fm-pr-check.sh" "$ID" "$URL"
grep -qxF "pr=$URL" "$META" || {
  echo "error: PR metadata recording failed" >&2
  exit 1
}

PROJECT=$(grep '^project=' "$META" | tail -1 | cut -d= -f2- || true)
if [ -z "$PROJECT" ] || [ ! -d "$PROJECT" ]; then
  echo "error: PR base check project clone is unavailable" >&2
  exit 1
fi
if (cd "$PROJECT" && "$SCRIPT_DIR/fm-pr-base-check.sh" "$URL"); then
  :
else
  base_check_rc=$?
  if [ "$OVERRIDE_BASE_CHECK" = false ]; then
    echo "error: PR base check failed; refusing merge" >&2
    exit "$base_check_rc"
  fi
  echo "warning: PR base check failed; proceeding with --override-pr-base-check" >&2
fi

merge_args=()
has_merge_method=false
if [ "${#merge_extra_args[@]}" -gt 0 ] \
  && caller_has_merge_method "${merge_extra_args[@]}"; then
  has_merge_method=true
fi
if [ "$has_merge_method" = false ]; then
  merge_args=(--squash)
fi

gh-axi pr merge "$PR_NUMBER" --repo "$PR_OWNER/$PR_REPO" \
  "${merge_args[@]+"${merge_args[@]}"}" "${merge_extra_args[@]+"${merge_extra_args[@]}"}"
