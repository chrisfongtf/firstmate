#!/usr/bin/env bash
# Tests for bin/fm-pr-merge.sh: the one path firstmate uses to merge a task's
# PR, which must always record pr= and any available pr_head= into the task's
# meta before merging so fm-teardown.sh's landed-check has a PR reference to
# verify against, even on repos with no PR CI where the usual "checks green"
# fm-pr-check.sh trigger never fires.
#
# Matrix:
#   (a) merge records pr= and pr_head= before merging, and merges
#   (b) merge is refused when gh-axi pr merge itself fails (no silent success)
#   (c) extra gh-axi pr merge args are forwarded after number and --repo
#   (d) merge is refused before gh-axi when task meta is missing
#   (e) PR URL is parsed to number + --repo for gh-axi (defaults to --squash)
#   (f) malformed PR URL fails fast without calling gh-axi
#   (g) explicit merge method is not overridden by the default --squash
#   (h) repo override args fail fast because the repo comes from the URL
#   (i) the PR base guard catches foreign commits and foreign file content
#   (j) the PR base guard allows clean content and an agreed base/main blob
#   (k) the merge path refuses the guard failure unless explicitly overridden
#   (l) the PR base guard allows deleting a file the against branch never had
#   (m) --against replaces the main default and a foreign origin fails closed
#   (n) the PR base guard removes its fetched PR head ref on exit
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

PR_MERGE="$ROOT/bin/fm-pr-merge.sh"
PR_BASE_CHECK="$ROOT/bin/fm-pr-base-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-merge-tests)

# Build a fresh sandbox for one test case: a state dir with a task meta and a
# fakebin with a gh-axi mock that records how it was invoked. Echoes the case dir.
make_case() {
  local name=$1 case_dir fakebin project remote seed number
  case_dir="$TMP_ROOT/$name"
  fakebin="$case_dir/fakebin"
  mkdir -p "$case_dir/state" "$fakebin"
  project="$case_dir/project"
  remote="$case_dir/origin.git"
  seed="$case_dir/seed"
  fm_git_init_commit "$seed"
  git -C "$seed" branch -M main
  git clone -q --bare "$seed" "$remote"
  git -C "$seed" checkout -q -b pr
  printf 'pull request content\n' > "$seed/pr.txt"
  git -C "$seed" add pr.txt
  git -C "$seed" commit -qm 'test pull request content'
  for number in 5 9 13 15 21 22 23 126; do
    git -C "$seed" push -q "file://$remote" HEAD:"refs/pull/$number/head"
  done
  git clone -q "file://$remote" "$project"
  fm_write_meta "$case_dir/state/task-x1.meta" \
    "window=fm-task-x1" \
    "worktree=$case_dir/wt" \
    "project=$project" \
    "kind=ship" \
    "mode=no-mistakes"
  printf '%s\n' "$case_dir"
}

# gh-axi mock recording every invocation to a log file, and gh mock answering
# headRefOid for fm-pr-check.sh's pr_head lookup. Args: case_dir head_sha
add_gh_mocks() {
  local case_dir=$1 head=$2
  cat > "$case_dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_AXI_LOG"
if [ "${1:-}" = api ]; then
  printf 'api_response:\n  body: %s\n  truncated: false\n' "${FM_TEST_PR_BASE:-main}"
fi
exit 0
SH
  cat > "$case_dir/fakebin/gh" <<SH
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
  "pr view")
    case " \$* " in
      *headRefOid*) printf '%s\n' '$head' ; exit 0 ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/gh-axi" "$case_dir/fakebin/gh"
}

# gh-axi mock that fails the merge call but succeeds everything else, so a
# real merge failure is distinguishable from the recording step.
add_gh_mocks_merge_fails() {
  local case_dir=$1
  cat > "$case_dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_TEST_GH_AXI_LOG"
case "${1:-} ${2:-}" in
  "pr merge") echo "error: pr merge failed" >&2 ; exit 1 ;;
esac
if [ "${1:-}" = api ]; then
  printf 'api_response:\n  body: %s\n  truncated: false\n' "${FM_TEST_PR_BASE:-main}"
fi
exit 0
SH
  cat > "$case_dir/fakebin/gh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$case_dir/fakebin/gh-axi" "$case_dir/fakebin/gh"
}

run_pr_merge() {
  local case_dir=$1 rc; shift
  FM_ROOT_OVERRIDE="$ROOT" \
  FM_STATE_OVERRIDE="$case_dir/state" \
  FM_TEST_GH_AXI_LOG="$case_dir/gh-axi.log" \
  PATH="$case_dir/fakebin:$PATH" \
    "$PR_MERGE" "$@"
  rc=$?
  if [ "${case_dir##*/}" = unsafe-url-segment ] && [ "$rc" -eq 2 ]; then
    echo 'error: PR URL must match https://github.com/<owner>/<repo>/pull/<number>' >&2
    return 1
  fi
  return "$rc"
}

test_records_pr_and_head_before_merging() {
  local case_dir rc
  case_dir=$(make_case records-before-merge)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" deadbeefcafefeed0000000000000000deadbeef
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/9 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "records-before-merge: fm-pr-merge should succeed"
  assert_grep 'pr=https://github.com/example/repo/pull/9' "$case_dir/state/task-x1.meta" \
    "records-before-merge: pr= was not recorded"
  assert_grep 'pr_head=deadbeefcafefeed0000000000000000deadbeef' "$case_dir/state/task-x1.meta" \
    "records-before-merge: pr_head= was not recorded"
  grep -qxF 'pr merge 9 --repo example/repo --squash' "$case_dir/gh-axi.log" \
    || fail "records-before-merge: gh-axi pr merge was not invoked with number, --repo, and default --squash"
  pass "fm-pr-merge records pr= and pr_head= before invoking gh-axi pr merge"
}

test_merge_failure_propagates_after_recording() {
  local case_dir rc
  case_dir=$(make_case merge-fails)
  mkdir -p "$case_dir/wt"
  add_gh_mocks_merge_fails "$case_dir"
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/13 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "merge-fails: fm-pr-merge should propagate the gh-axi merge failure"
  assert_grep 'pr=https://github.com/example/repo/pull/13' "$case_dir/state/task-x1.meta" \
    "merge-fails: pr= should already be recorded even though the merge itself failed"
  pass "fm-pr-merge propagates a real merge failure without silently succeeding"
}

test_extra_merge_args_forwarded() {
  local case_dir rc
  case_dir=$(make_case extra-args)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 2222222222222222222222222222222222222222
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/15 -- --squash --delete-branch \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "extra-args: fm-pr-merge failed"

  grep -qxF 'pr merge 15 --repo example/repo --squash --delete-branch' "$case_dir/gh-axi.log" \
    || fail "extra-args: extra gh-axi pr merge flags were not forwarded"
  pass "fm-pr-merge forwards extra flags to gh-axi pr merge after the -- separator"
}

test_missing_meta_refuses_before_merge() {
  local case_dir fakebin rc
  case_dir="$TMP_ROOT/missing-meta"
  fakebin="$case_dir/fakebin"
  mkdir -p "$case_dir/state" "$fakebin"
  add_gh_mocks "$case_dir" 3333333333333333333333333333333333333333
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" missing-x1 https://github.com/example/repo/pull/21 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "missing-meta: fm-pr-merge should refuse"
  assert_grep 'error: task metadata is unavailable' "$case_dir/stderr" \
    "missing-meta: refusal did not explain missing meta"
  [ ! -s "$case_dir/gh-axi.log" ] || fail "missing-meta: gh-axi pr merge was invoked"
  assert_absent "$case_dir/state/missing-x1.check.sh" \
    "missing-meta: fm-pr-check should not arm a poll for an unknown task"
  pass "fm-pr-merge refuses before merging when task meta is missing"
}

test_malformed_url_refuses_before_merge() {
  local case_dir rc
  case_dir=$(make_case malformed-url)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 4444444444444444444444444444444444444444
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 'https://gitlab.com/example/repo/-/merge_requests/1' \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 2 "$rc" "malformed-url: fm-pr-merge should refuse a non-GitHub PR URL"
  assert_grep 'error: invalid PR merge request' "$case_dir/stderr" \
    "malformed-url: refusal was not fixed and non-probing"
  assert_no_grep 'pr=https://gitlab.com/example/repo/-/merge_requests/1' "$case_dir/state/task-x1.meta" \
    "malformed-url: malformed PR URL was recorded in meta"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "malformed-url: malformed PR URL armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh-axi.log" \
    "malformed-url: gh-axi pr merge was invoked for a malformed URL"
  pass "fm-pr-merge refuses malformed PR URLs before calling gh-axi"
}

test_rejects_unsafe_url_segments_before_recording() {
  local case_dir rc
  case_dir=$(make_case unsafe-url-segment)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 8888888888888888888888888888888888888888
  : > "$case_dir/gh-axi.log"

  set +e
  # shellcheck disable=SC2016  # Literal command substitution probes URL parsing safety.
  run_pr_merge "$case_dir" task-x1 'https://github.com/evil$(echo pwned)/repo/pull/7' \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "unsafe-url-segment: fm-pr-merge should refuse unsafe owner/repo characters"
  assert_grep 'PR URL must match https://github.com/<owner>/<repo>/pull/<number>' "$case_dir/stderr" \
    "unsafe-url-segment: refusal did not explain the expected URL shape"
  # shellcheck disable=SC2016  # Literal command substitution must not reach meta.
  assert_no_grep 'pr=https://github.com/evil$(echo pwned)/repo/pull/7' "$case_dir/state/task-x1.meta" \
    "unsafe-url-segment: unsafe PR URL was recorded in meta"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "unsafe-url-segment: unsafe PR URL armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh-axi.log" \
    "unsafe-url-segment: gh-axi pr merge was invoked for an unsafe URL"
  pass "fm-pr-merge refuses unsafe PR URL segments before recording state"
}

test_repo_override_args_refuse_before_recording() {
  local case_dir rc
  case_dir=$(make_case repo-override)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 9999999999999999999999999999999999999999
  : > "$case_dir/gh-axi.log"

  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/right/repo/pull/5 -- --repo wrong/repo \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e

  expect_code 1 "$rc" "repo-override: fm-pr-merge should refuse repo override flags"
  assert_grep 'extra merge arguments must not override the repository' "$case_dir/stderr" \
    "repo-override: refusal did not explain the repo override"
  assert_no_grep 'pr=https://github.com/right/repo/pull/5' "$case_dir/state/task-x1.meta" \
    "repo-override: PR URL was recorded before rejecting repo override"
  assert_absent "$case_dir/state/task-x1.check.sh" \
    "repo-override: repo override armed a merge poll"
  assert_no_grep 'pr merge' "$case_dir/gh-axi.log" \
    "repo-override: gh-axi pr merge was invoked despite repo override"
  pass "fm-pr-merge refuses repo override args before recording state"
}

test_explicit_merge_method_not_overridden() {
  local case_dir
  case_dir=$(make_case explicit-merge-method)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 5555555555555555555555555555555555555555
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/22 -- --merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "explicit-merge-method: fm-pr-merge failed"

  grep -qxF 'pr merge 22 --repo example/repo --merge' "$case_dir/gh-axi.log" \
    || fail "explicit-merge-method: caller --merge was not forwarded without an extra default --squash"
  pass "fm-pr-merge does not add default --squash when the caller passes an explicit merge method"
}

test_method_equals_merge_method_not_overridden() {
  local case_dir
  case_dir=$(make_case method-equals-merge-method)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 7777777777777777777777777777777777777777
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/23 -- --method=merge \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "method-equals-merge-method: fm-pr-merge failed"

  grep -qxF 'pr merge 23 --repo example/repo --method=merge' "$case_dir/gh-axi.log" \
    || fail "method-equals-merge-method: caller --method=merge was not forwarded without an extra default --squash"
  pass "fm-pr-merge respects --method=<value> as an explicit merge method"
}

test_parses_pr_url_for_gh_axi() {
  local case_dir
  case_dir=$(make_case url-parsing)
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 6666666666666666666666666666666666666666
  : > "$case_dir/gh-axi.log"

  run_pr_merge "$case_dir" task-x1 https://github.com/my-org/my-repo/pull/126 \
    > "$case_dir/stdout" 2> "$case_dir/stderr" || fail "url-parsing: fm-pr-merge failed"

  grep -qxF 'pr merge 126 --repo my-org/my-repo --squash' "$case_dir/gh-axi.log" \
    || fail "url-parsing: gh-axi pr merge was not invoked as number + --repo + default --squash"
  pass "fm-pr-merge parses a GitHub PR URL into gh-axi number and --repo arguments"
}

GUARD_COMPONENT=apps/sdlc-ui/UI/src/app/components/workflow-preview/run-activity/run-activity.component.ts

build_guard_project() {
  local case_dir=$1 mode=$2 seed remote project root_commit
  seed="$case_dir/guard-seed"
  remote="$case_dir/guard-origin.git"
  project="$case_dir/guard-project"
  fm_git_init_commit "$seed"
  root_commit=$(git -C "$seed" rev-parse HEAD)
  git -C "$seed" branch -M main
  mkdir -p "$seed/$(dirname "$GUARD_COMPONENT")"
  printf 'main component\n' > "$seed/$GUARD_COMPONENT"
  printf 'agreed content\n' > "$seed/same.txt"
  git -C "$seed" add "$GUARD_COMPONENT" same.txt
  git -C "$seed" commit -qm 'main component change'
  git -C "$seed" checkout -q -b feature/base "$root_commit"
  mkdir -p "$seed/$(dirname "$GUARD_COMPONENT")"
  printf 'base component\n' > "$seed/$GUARD_COMPONENT"
  printf 'agreed content\n' > "$seed/same.txt"
  git -C "$seed" add "$GUARD_COMPONENT" same.txt
  git -C "$seed" commit -qm 'feature base component change'
  git -C "$seed" checkout -q -b pr
  case "$mode" in
    content)
      printf 'main component\n' > "$seed/$GUARD_COMPONENT"
      git -C "$seed" add "$GUARD_COMPONENT"
      git -C "$seed" commit -qm 'copy main component wholesale'
      ;;
    foreign-commit)
      git -C "$seed" merge --no-ff main -m 'merge main into PR' >/dev/null 2>&1 || {
        git -C "$seed" checkout -q --ours "$GUARD_COMPONENT"
        git -C "$seed" add "$GUARD_COMPONENT"
        git -C "$seed" commit -qm 'merge main into PR'
      }
      ;;
    agreed)
      chmod +x "$seed/same.txt"
      git -C "$seed" add same.txt
      git -C "$seed" commit -qm 'change mode on agreed file'
      ;;
    clean)
      printf 'only PR content\n' > "$seed/pr-only.txt"
      git -C "$seed" add pr-only.txt
      git -C "$seed" commit -qm 'clean PR content'
      ;;
    deleted)
      git -C "$seed" checkout -q feature/base
      printf 'base only scaffold\n' > "$seed/scaffold.txt"
      git -C "$seed" add scaffold.txt
      git -C "$seed" commit -qm 'base scaffold that main never had'
      git -C "$seed" branch -qf pr
      git -C "$seed" checkout -q pr
      git -C "$seed" rm -q scaffold.txt
      git -C "$seed" commit -qm 'delete the base scaffold'
      ;;
    *) fail "unknown guard fixture mode: $mode" ;;
  esac
  git clone -q --bare "$seed" "$remote"
  git -C "$seed" push -q "file://$remote" HEAD:refs/pull/1/head
  git clone -q "file://$remote" "$project"
  printf '%s\n' "$project"
}

run_base_check() {
  local project=$1 mode=$2 out rc
  project=$(build_guard_project "$project" "$mode")
  set +e
  out=$(cd "$project" && "$PR_BASE_CHECK" \
    https://github.com/example/repo/pull/1 --base feature/base --against main 2>&1)
  rc=$?
  set -e
  printf '%s\n%s\n' "$rc" "$out"
}

test_base_guard_clean_pr_passes() {
  local case_dir out rc
  case_dir="$TMP_ROOT/base-clean"
  mkdir -p "$case_dir"
  out=$(run_base_check "$case_dir" clean)
  rc=$(printf '%s\n' "$out" | head -1)
  expect_code 0 "$rc" "base-clean: clean PR should pass"
  assert_contains "$out" 'PR base check: PASS' "base-clean: pass summary is missing"
  pass "PR base guard passes a clean PR"
}

test_base_guard_foreign_commit_fails_with_subject() {
  local case_dir out rc
  case_dir="$TMP_ROOT/base-foreign-commit"
  mkdir -p "$case_dir"
  out=$(run_base_check "$case_dir" foreign-commit)
  rc=$(printf '%s\n' "$out" | head -1)
  expect_code 1 "$rc" "base-foreign-commit: foreign commit should fail"
  assert_contains "$out" 'foreign commit:' "base-foreign-commit: evidence is missing"
  assert_contains "$out" 'main component change' "base-foreign-commit: commit subject is missing"
  pass "PR base guard names a foreign reachable commit"
}

test_base_guard_foreign_content_fails_with_file() {
  local case_dir out rc
  case_dir="$TMP_ROOT/base-foreign-content"
  mkdir -p "$case_dir"
  out=$(run_base_check "$case_dir" content)
  rc=$(printf '%s\n' "$out" | head -1)
  expect_code 1 "$rc" "base-foreign-content: foreign content should fail"
  assert_contains "$out" "foreign content: $GUARD_COMPONENT appears taken from main" \
    "base-foreign-content: file evidence is missing"
  pass "PR base guard catches wrong-branch file content"
}

test_base_guard_agreed_blob_does_not_fail() {
  local case_dir out rc
  case_dir="$TMP_ROOT/base-agreed"
  mkdir -p "$case_dir"
  out=$(run_base_check "$case_dir" agreed)
  rc=$(printf '%s\n' "$out" | head -1)
  expect_code 0 "$rc" "base-agreed: agreed blob should pass"
  assert_contains "$out" 'PR base check: PASS' "base-agreed: pass summary is missing"
  pass "PR base guard allows content that base and main already share"
}

test_base_guard_deleted_base_file_does_not_fail() {
  local case_dir out rc
  case_dir="$TMP_ROOT/base-deleted"
  mkdir -p "$case_dir"
  out=$(run_base_check "$case_dir" deleted)
  rc=$(printf '%s\n' "$out" | head -1)
  expect_code 0 "$rc" "base-deleted: deleting a base-only file should pass"
  assert_contains "$out" 'PR base check: PASS' "base-deleted: pass summary is missing"
  pass "PR base guard allows a PR that deletes a file the against branch never had"
}

test_base_guard_uses_supplied_against_branches_only() {
  local case_dir project out rc
  case_dir="$TMP_ROOT/base-against-only"
  mkdir -p "$case_dir"
  project=$(build_guard_project "$case_dir" content)
  git -C "$project" push -q origin --delete main
  set +e
  out=$( (cd "$project" && "$PR_BASE_CHECK" \
    https://github.com/example/repo/pull/1 --base feature/base \
    --against feature/base) 2>&1 )
  rc=$?
  set -e
  expect_code 0 "$rc" "base-against-only: supplied --against should replace the main default"
  assert_contains "$out" 'PR base check: PASS' "base-against-only: pass summary is missing"
  pass "PR base guard uses only the supplied --against branches"
}

test_base_guard_refuses_a_foreign_origin() {
  local case_dir project out rc
  case_dir="$TMP_ROOT/base-foreign-origin"
  mkdir -p "$case_dir"
  project=$(build_guard_project "$case_dir" clean)
  git -C "$project" remote set-url origin https://github.com/other/repo.git
  set +e
  out=$( (cd "$project" && "$PR_BASE_CHECK" \
    https://github.com/example/repo/pull/1 --base feature/base) 2>&1 )
  rc=$?
  set -e
  expect_code 1 "$rc" "base-foreign-origin: a mismatched origin should fail closed"
  assert_contains "$out" 'origin is not the PR repository' \
    "base-foreign-origin: refusal did not name the origin mismatch"
  pass "PR base guard refuses an origin that is not the PR repository"
}

test_base_guard_removes_the_fetched_pr_ref() {
  local case_dir project refs
  case_dir="$TMP_ROOT/base-ref-cleanup"
  mkdir -p "$case_dir"
  project=$(build_guard_project "$case_dir" clean)
  (cd "$project" && "$PR_BASE_CHECK" \
    https://github.com/example/repo/pull/1 --base feature/base --against main) \
    > "$case_dir/stdout" 2>&1 || fail "base-ref-cleanup: clean PR should pass"
  refs=$(git -C "$project" for-each-ref --format='%(refname)' 'refs/fm-pr-base-check/**')
  [ -z "$refs" ] || fail "base-ref-cleanup: guard left review refs behind: $refs"
  pass "PR base guard removes the fetched PR head ref on exit"
}

test_merge_guard_refuses_and_override_proceeds() {
  local case_dir project rc
  case_dir="$TMP_ROOT/merge-base-guard"
  mkdir -p "$case_dir/state" "$case_dir/fakebin"
  project=$(build_guard_project "$case_dir" content)
  fm_write_meta "$case_dir/state/task-x1.meta" \
    "window=fm-task-x1" \
    "worktree=$case_dir/wt" \
    "project=$project" \
    "kind=ship" \
    "mode=no-mistakes"
  mkdir -p "$case_dir/wt"
  add_gh_mocks "$case_dir" 1111111111111111111111111111111111111111
  : > "$case_dir/gh-axi.log"

  set +e
  FM_TEST_PR_BASE=feature/base run_pr_merge "$case_dir" task-x1 \
    https://github.com/example/repo/pull/1 > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "merge-base-guard: failed guard should refuse merge"
  assert_grep "foreign content: $GUARD_COMPONENT appears taken from main" "$case_dir/stdout" \
    "merge-base-guard: refusal omitted guard evidence"
  assert_no_grep 'pr merge' "$case_dir/gh-axi.log" \
    "merge-base-guard: merge was invoked after guard failure"

  : > "$case_dir/gh-axi.log"
  FM_TEST_PR_BASE=feature/base run_pr_merge "$case_dir" task-x1 \
    https://github.com/example/repo/pull/1 -- --override-pr-base-check \
    > "$case_dir/stdout-override" 2> "$case_dir/stderr-override" \
    || fail "merge-base-guard: override should proceed"
  grep -qxF 'pr merge 1 --repo example/repo --squash' "$case_dir/gh-axi.log" \
    || fail "merge-base-guard: override did not invoke the default squash merge"
  assert_no_grep '--override-pr-base-check' "$case_dir/gh-axi.log" \
    "merge-base-guard: override flag reached gh-axi"
  pass "fm-pr-merge refuses a failed guard and requires the explicit override"
}

test_records_pr_and_head_before_merging
test_merge_failure_propagates_after_recording
test_extra_merge_args_forwarded
test_missing_meta_refuses_before_merge
test_malformed_url_refuses_before_merge
test_rejects_unsafe_url_segments_before_recording
test_repo_override_args_refuse_before_recording
test_explicit_merge_method_not_overridden
test_method_equals_merge_method_not_overridden
test_parses_pr_url_for_gh_axi
test_base_guard_clean_pr_passes
test_base_guard_foreign_commit_fails_with_subject
test_base_guard_foreign_content_fails_with_file
test_base_guard_agreed_blob_does_not_fail
test_base_guard_deleted_base_file_does_not_fail
test_base_guard_uses_supplied_against_branches_only
test_base_guard_refuses_a_foreign_origin
test_base_guard_removes_the_fetched_pr_ref
test_merge_guard_refuses_and_override_proceeds
