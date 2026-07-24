#!/usr/bin/env bash
# Behavior tests for fm-spawn.sh concrete dispatch profile flags.
#
# These tests drive fm-spawn through meta writing and launch construction with a
# fake tmux pane and a real isolated git worktree. The fake tmux captures the
# literal launch command sent with `tmux send-keys -l`, so assertions pin the
# command firstmate would run without starting any real harness.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPAWN="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-dispatch-profile)

make_spawn_fakebin() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n'; exit 0 ;;
  list-windows) exit 0 ;;
  has-session|new-session|new-window|kill-window) exit 0 ;;
  send-keys)
    if [ -n "${FM_FAKE_LAUNCH_LOG:-}" ]; then
      prev=
      for a in "$@"; do
        if [ "$prev" = "-l" ]; then
          printf '%s\n' "$a" >> "$FM_FAKE_LAUNCH_LOG"
        fi
        prev=$a
      done
    fi
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  fm_fake_exit0 "$fakebin" treehouse
  printf '%s\n' "$fakebin"
}

make_spawn_case() {
  local name=$1 harness=$2 case_dir home proj wt fakebin launchlog id
  shift 2
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  launchlog="$case_dir/launch.log"
  fakebin=$(make_spawn_fakebin "$case_dir/fake")
  mkdir -p "$home/data" "$home/projects" "$home/state" "$home/config"
  printf '%s\n' "$harness" > "$home/config/crew-harness"
  fm_git_worktree "$proj" "$wt" "wt-$name"
  touch "$home/state/.last-watcher-beat"
  for id in "$@"; do
    mkdir -p "$home/data/$id"
    printf 'brief for %s\n' "$id" > "$home/data/$id/brief.md"
  done
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin|$launchlog"
}

enable_dispatch_profile() {
  local home=$1
  printf '%s\n' '{"rules":[{"when":"current events","use":{"harness":"grok","model":"grok-4","effort":"high"}}],"default":{"harness":"codex","model":"gpt-5","effort":"medium"}}' \
    > "$home/config/crew-dispatch.json"
}

make_seeded_secondmate_home() {
  local home=$1 id=$2
  mkdir -p "$home/bin" "$home/data"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf 'charter for %s\n' "$id" > "$home/data/charter.md"
}

run_spawn() {
  local home=$1 wt=$2 fakebin=$3 launchlog=$4
  shift 4
  : > "$launchlog"
  FM_ROOT_OVERRIDE='' FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$wt" TMUX="fake,1,0" \
    FM_FAKE_LAUNCH_LOG="$launchlog" GROK_HOME="$home/grok-home" PATH="$fakebin:$PATH" \
    "$SPAWN" "$@" 2>&1
}

read_case_record() {
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR LAUNCH_LOG <<EOF
$1
EOF
}

assert_meta_profile() {
  local meta=$1 harness=$2 model=$3 effort=$4
  assert_grep "harness=$harness" "$meta" "meta missing harness=$harness"
  assert_grep "model=$model" "$meta" "meta missing model=$model"
  assert_grep "effort=$effort" "$meta" "meta missing effort=$effort"
}

test_no_profile_keeps_claude_profile_defaults() {
  local rec id out status expected launch
  id=profile-off-z1
  rec=$(make_spawn_case profile-off claude "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "claude spawn without profile flags should succeed"
  assert_contains "$out" "spawned $id harness=claude" "spawn did not report claude"
  assert_meta_profile "$HOME_DIR/state/$id.meta" claude default default

  launch=$(cat "$LAUNCH_LOG")
  expected="CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude --dangerously-skip-permissions \"\$('${ROOT}/bin/fm-operational-input.sh' encode launch-brief < '$HOME_DIR/data/$id/brief.md')\""
  [ "$launch" = "$expected" ] || fail "no-profile claude launch did not use the canonical launch kind"$'\n'"expected: $expected"$'\n'"actual:   $launch"
  pass "no --model/--effort records defaults and types the claude launch instructions"
}

test_active_dispatch_profile_applies_default_for_ship() {
  local rec id out status
  id=profile-default-ship-z11
  rec=$(make_spawn_case profile-default-ship claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "ship spawn without profile axes should apply the dispatch default"
  assert_contains "$out" "notice: config/crew-dispatch.json contains rules" \
    "spawn did not warn that natural-language rules were skipped"
  assert_contains "$out" "the configured default profile was applied instead" \
    "spawn did not explain that the default profile was applied"
  assert_not_contains "$out" "harness=grok" "spawn should not evaluate the rule's grok profile"
  assert_contains "$out" "spawned $id harness=codex" "spawn did not report the configured default harness"
  assert_not_contains "$out" "bin/fm-dispatch-select.sh" \
    "the backgrounded selector must not leak a shell job-control notification into spawn output"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 medium
  pass "active crew-dispatch profile applies its default and loudly skips rules for ship spawns"
}

test_active_dispatch_profile_applies_default_for_scout() {
  local rec id out status
  id=profile-default-scout-z12
  rec=$(make_spawn_case profile-default-scout claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --scout)
  status=$?
  expect_code 0 "$status" "scout spawn without profile axes should apply the dispatch default"
  assert_contains "$out" "spawned $id harness=codex kind=scout" "scout did not report the configured default harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 medium
  pass "active crew-dispatch profile applies its default to scout spawns"
}

test_active_dispatch_profile_allows_explicit_harness() {
  local rec id out status launch
  id=profile-explicit-z13
  rec=$(make_spawn_case profile-explicit claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness codex --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "explicit harness should satisfy active dispatch-profile requirement"
  assert_contains "$out" "spawned $id harness=codex" "spawn did not report explicit codex harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5' -c 'model_reasoning_effort=\"high\"' --dangerously-bypass-approvals-and-sandbox" \
    "explicit harness launch did not thread model and effort"
  pass "active crew-dispatch profile allows an explicit resolved harness"
}

test_active_dispatch_profile_fills_partial_explicit_axes() {
  local rec id out status launch
  id=profile-partial-z13b
  rec=$(make_spawn_case profile-partial claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness codex)
  status=$?
  expect_code 0 "$status" "explicit harness matching the default should be filled with default model and effort"
  assert_contains "$out" "contains rules" "filling axes from the default should announce the skipped rules"
  assert_contains "$out" "spawned $id harness=codex" "spawn did not report the explicit harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 medium
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5' -c 'model_reasoning_effort=\"medium\"'" \
    "partial explicit profile did not receive default model and effort flags"
  pass "explicit harness equal to the default inherits its missing model and effort axes"
}

test_explicit_other_harness_does_not_inherit_default_model_and_effort() {
  local rec id out status launch
  id=profile-cross-harness-z13d
  rec=$(make_spawn_case profile-cross-harness claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness claude)
  status=$?
  expect_code 0 "$status" "explicit harness differing from the default should still spawn"
  assert_not_contains "$out" "contains rules" "no axis came from the default, so no rules-skipped notice belongs here"
  assert_contains "$out" "spawned $id harness=claude" "spawn did not report the explicit harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" claude default default
  launch=$(cat "$LAUNCH_LOG")
  assert_not_contains "$launch" "gpt-5" "codex-specific default model must not reach a claude launch"
  assert_not_contains "$launch" "--effort" "default effort must not be inherited across harnesses"
  pass "an explicit harness other than the default's keeps clean model and effort defaults"
}

test_rules_without_default_falls_back_to_static_crew_harness() {
  local rec id out status
  id=profile-no-default-z19
  rec=$(make_spawn_case profile-no-default claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"rules":[{"when":"current events","use":{"harness":"grok","model":"grok-4","effort":"high"}}]}' \
    > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "rules without a default should fall back to the static crew harness"
  assert_contains "$out" "no default profile was configured, so the static crew harness fallback will be used" \
    "spawn did not explain the static crew harness fallback"
  assert_contains "$out" "spawned $id harness=claude" "spawn did not use the static config/crew-harness value"
  assert_meta_profile "$HOME_DIR/state/$id.meta" claude default default
  pass "a rules-only dispatch file falls back to config/crew-harness instead of refusing the spawn"
}

test_malformed_dispatch_config_allows_fully_explicit_spawn() {
  local rec id out status
  id=profile-malformed-explicit-z20
  rec=$(make_spawn_case profile-malformed-explicit claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"default":' > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness codex --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "a fully explicit spawn never consults the default and must not be refused"
  assert_contains "$out" "warning: config/crew-dispatch.json is malformed" \
    "fully explicit spawn did not warn loudly about the broken dispatch file"
  assert_contains "$out" "spawned $id harness=codex" "fully explicit spawn did not use its explicit harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 high
  pass "a broken dispatch file cannot strand spawns that pin every profile axis"
}

enable_mixed_harness_default_array() {
  local home=$1
  printf '%s\n' '{"rules":[{"when":"current events","use":{"harness":"grok"}}],"default":[{"harness":"codex","model":"gpt-5.5","effort":"medium"},{"harness":"pi","model":"anthropic/claude-sonnet-5","effort":"medium"}]}' \
    > "$home/config/crew-dispatch.json"
}

# Quota that makes the unfiltered selector prefer the pi/anthropic candidate, so any
# run that inherits codex axes proves the harness filter ran before selection. Every
# invocation is recorded so a test can assert the quota path was never reached.
make_pi_favouring_quota_bin() {
  local case_dir=$1 quota="$1/quota.json"
  cat > "$quota" <<'JSON'
{"schemaVersion":2,"providers":[{"provider":"claude","state":{"status":"fresh"},"windows":[{"id":"five_hour","kind":"session","percentRemaining":90}]},{"provider":"codex","state":{"status":"fresh"},"windows":[{"id":"five_hour","kind":"session","percentRemaining":10}]}]}
JSON
  : > "$case_dir/quota-calls.log"
  cat > "$case_dir/quota-axi" <<JSON
#!/usr/bin/env bash
printf 'called\n' >> '$case_dir/quota-calls.log'
cat '$quota'
JSON
  chmod +x "$case_dir/quota-axi"
  printf '\000\000\000\000' > "$case_dir/random"
  printf '%s\n' "$case_dir/quota-axi"
}

make_hanging_quota_bin() {
  local case_dir=$1
  cat > "$case_dir/quota-axi" <<'SH'
#!/usr/bin/env bash
sleep 60
SH
  chmod +x "$case_dir/quota-axi"
  printf '\000\000\000\000' > "$case_dir/random"
  printf '%s\n' "$case_dir/quota-axi"
}

assert_no_quota_calls() {
  local case_dir=$1 message=$2
  [ ! -s "$case_dir/quota-calls.log" ] || fail "$message"
}

test_pinned_harness_filters_mixed_default_array_deterministically() {
  local rec id out status launch quota_axi
  rec=$(make_spawn_case profile-array-pinned claude \
    profile-array-pinned-z22a profile-array-pinned-z22b profile-array-pinned-z22c)
  read_case_record "$rec"
  enable_mixed_harness_default_array "$HOME_DIR"
  quota_axi=$(make_pi_favouring_quota_bin "$CASE_DIR")

  for id in profile-array-pinned-z22a profile-array-pinned-z22b profile-array-pinned-z22c; do
    out=$(FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" FM_DISPATCH_QUOTA_AXI="$quota_axi" \
      run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
      "$id" "$PROJ_DIR" --harness codex)
    status=$?
    expect_code 0 "$status" "pinned harness against a mixed default array should spawn"
    assert_contains "$out" "contains rules" "every pinned-harness run should report the skipped rules"
    assert_contains "$out" "spawned $id harness=codex" "pinned harness was not honored"
    assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5.5 medium
    launch=$(cat "$LAUNCH_LOG")
    assert_contains "$launch" "codex --model 'gpt-5.5' -c 'model_reasoning_effort=\"medium\"'" \
      "pinned harness did not inherit the matching default profile's axes"
    assert_not_contains "$launch" "anthropic/claude-sonnet-5" \
      "a non-matching default entry's model must never reach the launch"
  done
  assert_no_quota_calls "$CASE_DIR" \
    "filtering to one candidate leaves no real choice, so quota selection must not run"
  pass "a pinned harness filters a mixed default array to its own profile on every run"
}

test_pinned_harness_absent_from_default_array_inherits_nothing() {
  local rec id out status launch quota_axi
  rec=$(make_spawn_case profile-array-nomatch claude \
    profile-array-nomatch-z23a profile-array-nomatch-z23b)
  read_case_record "$rec"
  enable_mixed_harness_default_array "$HOME_DIR"
  quota_axi=$(make_pi_favouring_quota_bin "$CASE_DIR")

  for id in profile-array-nomatch-z23a profile-array-nomatch-z23b; do
    out=$(FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" FM_DISPATCH_QUOTA_AXI="$quota_axi" \
      run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
      "$id" "$PROJ_DIR" --harness claude)
    status=$?
    expect_code 0 "$status" "a pinned harness absent from the default array should still spawn"
    assert_not_contains "$out" "contains rules" "nothing was inherited, so no rules-skipped notice belongs here"
    assert_contains "$out" "spawned $id harness=claude" "pinned harness was not honored"
    assert_meta_profile "$HOME_DIR/state/$id.meta" claude default default
    launch=$(cat "$LAUNCH_LOG")
    assert_not_contains "$launch" "gpt-5.5" "a non-matching default entry's model must never reach the launch"
    assert_not_contains "$launch" "anthropic/claude-sonnet-5" \
      "a non-matching default entry's model must never reach the launch"
  done
  assert_no_quota_calls "$CASE_DIR" \
    "nothing could be inherited, so the selector and its quota call must be skipped"
  pass "a pinned harness with no matching default candidate inherits nothing on every run"
}

test_single_object_default_resolves_without_quota_selection() {
  local rec id out status quota_axi
  id=profile-single-object-z26
  rec=$(make_spawn_case profile-single-object claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"
  quota_axi=$(make_pi_favouring_quota_bin "$CASE_DIR")

  out=$(FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" FM_DISPATCH_QUOTA_AXI="$quota_axi" \
    run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "a single-object default should resolve directly"
  assert_contains "$out" "spawned $id harness=codex" "single-object default was not applied"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 medium
  assert_no_quota_calls "$CASE_DIR" "a single-object default is not a choice, so quota selection must not run"
  pass "a single-object default resolves with no quota selection at all"
}

test_fully_pinned_spawn_never_reaches_quota_selection() {
  local rec id out status quota_axi
  id=profile-pinned-noquota-z27
  rec=$(make_spawn_case profile-pinned-noquota claude "$id")
  read_case_record "$rec"
  enable_mixed_harness_default_array "$HOME_DIR"
  quota_axi=$(make_pi_favouring_quota_bin "$CASE_DIR")

  out=$(FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" FM_DISPATCH_QUOTA_AXI="$quota_axi" \
    run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness codex --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "a fully pinned spawn should not consult the default at all"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 high
  assert_no_quota_calls "$CASE_DIR" "a fully pinned spawn must never trigger quota selection"
  pass "a fully pinned spawn never reaches quota selection"
}

test_dispatch_selection_timeout_falls_back_to_first_candidate() {
  local rec id out status launch quota_axi
  id=profile-select-timeout-z28
  rec=$(make_spawn_case profile-select-timeout claude "$id")
  read_case_record "$rec"
  enable_mixed_harness_default_array "$HOME_DIR"
  quota_axi=$(make_hanging_quota_bin "$CASE_DIR")

  out=$(FM_SPAWN_DISPATCH_TIMEOUT=1 FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" \
    FM_DISPATCH_QUOTA_AXI="$quota_axi" \
    run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "a quota hang must never refuse the spawn"
  assert_contains "$out" "default selection timed out after 1s" \
    "the bounded selection did not report its timeout"
  assert_contains "$out" "spawned $id harness=codex" \
    "the timeout fallback did not use the first configured candidate"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5.5 medium
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5.5' -c 'model_reasoning_effort=\"medium\"'" \
    "the timeout fallback profile did not reach the launch"
  pass "a hanging quota command times out into the deterministic first candidate"
}

test_malformed_dispatch_config_allows_pinned_opencode_without_effort() {
  local rec id out status launch
  id=profile-malformed-opencode-z24
  rec=$(make_spawn_case profile-malformed-opencode claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"default":' > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness opencode --model anthropic/claude-sonnet-5)
  status=$?
  expect_code 0 "$status" "opencode has no effort axis, so harness plus model is fully pinned"
  assert_contains "$out" "warning: config/crew-dispatch.json is malformed" \
    "fully pinned opencode spawn did not warn about the broken dispatch file"
  assert_contains "$out" "spawned $id harness=opencode" "fully pinned opencode spawn did not use its explicit harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" opencode anthropic/claude-sonnet-5 default
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "opencode --model 'anthropic/claude-sonnet-5' --prompt" \
    "fully pinned opencode launch lost its model flag"
  pass "opencode plus a model counts as fully pinned because opencode has no effort axis"
}

test_malformed_dispatch_config_refuses_partially_pinned_spawn() {
  local rec id out status
  id=profile-malformed-partial-z25
  rec=$(make_spawn_case profile-malformed-partial claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"default":' > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --harness codex --model gpt-5)
  status=$?
  expect_code 1 "$status" "codex still has an unpinned effort axis, so the broken default must refuse"
  assert_contains "$out" "error: config/crew-dispatch.json is malformed" \
    "partially pinned spawn was not refused explicitly"
  assert_absent "$HOME_DIR/state/$id.meta" "refused spawn should not publish meta"
  pass "a harness that still has an open axis is refused while the dispatch file is broken"
}

test_malformed_dispatch_config_allows_raw_launch_command() {
  local rec id out status launch
  id=profile-malformed-raw-z21
  rec=$(make_spawn_case profile-malformed-raw claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"default":' > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" "custom-agent --flag")
  status=$?
  expect_code 0 "$status" "the raw launch escape hatch never consults the default and must not be refused"
  assert_contains "$out" "warning: config/crew-dispatch.json is malformed" \
    "raw launch command did not warn loudly about the broken dispatch file"
  launch=$(cat "$LAUNCH_LOG")
  [ "$launch" = "custom-agent --flag" ] || fail "raw launch command changed"$'\n'"actual: $launch"
  pass "a broken dispatch file still allows the raw launch-command escape hatch"
}

test_active_dispatch_profile_explicit_model_and_effort_win() {
  local rec id out status
  id=profile-explicit-axes-z13c
  rec=$(make_spawn_case profile-explicit-axes claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" --model explicit-model --effort high)
  status=$?
  expect_code 0 "$status" "explicit model and effort should win while default fills harness"
  assert_contains "$out" "spawned $id harness=codex" "default harness was not applied for missing harness axis"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex explicit-model high
  pass "explicit model and effort axes win while the missing harness axis uses the default"
}

test_active_dispatch_profile_allows_positional_harness() {
  local rec id out status
  id=profile-positional-z14
  rec=$(make_spawn_case profile-positional claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" codex --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "positional harness should satisfy active dispatch-profile requirement"
  assert_contains "$out" "spawned $id harness=codex" "spawn did not report positional codex harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 high
  pass "active crew-dispatch profile allows the legacy positional harness form"
}

test_active_dispatch_profile_allows_raw_launch_command() {
  local rec id out status launch
  id=profile-raw-z15
  rec=$(make_spawn_case profile-raw claude "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id" "$PROJ_DIR" "custom-agent --flag")
  status=$?
  expect_code 0 "$status" "raw launch command should satisfy active dispatch-profile requirement"
  assert_contains "$out" "spawned $id harness=custom-agent" "spawn did not report raw command harness"
  assert_meta_profile "$HOME_DIR/state/$id.meta" custom-agent default default
  launch=$(cat "$LAUNCH_LOG")
  [ "$launch" = "custom-agent --flag" ] || fail "raw launch command changed"$'\n'"actual: $launch"
  pass "active crew-dispatch profile allows the raw launch-command escape hatch"
}

test_claude_threads_model_and_effort() {
  local rec id out status launch
  id=profile-claude-z2
  rec=$(make_spawn_case profile-claude claude "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model sonnet --effort high)
  status=$?
  expect_code 0 "$status" "claude spawn with profile flags should succeed"
  assert_meta_profile "$HOME_DIR/state/$id.meta" claude sonnet high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "claude --dangerously-skip-permissions --model 'sonnet' --effort 'high'" \
    "claude launch did not thread model and effort flags"
  pass "claude receives --model and --effort profile flags"
}

test_codex_threads_model_and_effort() {
  local rec id out status launch
  id=profile-codex-z3
  rec=$(make_spawn_case profile-codex codex "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "codex spawn with profile flags should succeed"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5' -c 'model_reasoning_effort=\"high\"' --dangerously-bypass-approvals-and-sandbox" \
    "codex launch did not thread model and reasoning effort config"
  pass "codex receives --model and model_reasoning_effort profile flags"
}

test_codex_omits_invalid_max_effort() {
  local rec id out status launch
  id=profile-codex-max-z4
  rec=$(make_spawn_case profile-codex-max codex "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model gpt-5 --effort max)
  status=$?
  expect_code 0 "$status" "codex spawn with unsupported max effort should omit the effort flag"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5 max
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5' --dangerously-bypass-approvals-and-sandbox" \
    "codex launch did not preserve the model flag when max effort was omitted"
  assert_not_contains "$launch" "model_reasoning_effort" "codex launch must omit unsupported max reasoning effort"
  pass "codex omits unsupported max effort instead of passing a bad config value"
}

test_grok_threads_model_and_reasoning_effort() {
  local rec id out status launch
  id=profile-grok-z5
  rec=$(make_spawn_case profile-grok grok "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model grok-4 --effort high)
  status=$?
  expect_code 0 "$status" "grok spawn with profile flags should succeed"
  assert_meta_profile "$HOME_DIR/state/$id.meta" grok grok-4 high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "grok --always-approve --model 'grok-4' --reasoning-effort 'high'" \
    "grok launch did not thread model and reasoning-effort flags"
  assert_not_contains "$launch" "--effort" "grok launch must use --reasoning-effort, not --effort"
  pass "grok receives --model and --reasoning-effort profile flags"
}

test_grok_omits_invalid_max_reasoning_effort() {
  local rec id out status launch
  id=profile-grok-max-z6
  rec=$(make_spawn_case profile-grok-max grok "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model grok-4 --effort max)
  status=$?
  expect_code 0 "$status" "grok spawn with unsupported max reasoning effort should omit the effort flag"
  assert_meta_profile "$HOME_DIR/state/$id.meta" grok grok-4 max
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "grok --always-approve --model 'grok-4' \"\$('${ROOT}/bin/fm-operational-input.sh' encode launch-brief < " \
    "grok launch did not preserve the model flag and typed brief when max effort was omitted"
  assert_not_contains "$launch" "--reasoning-effort" "grok launch must omit unsupported max reasoning effort"
  assert_not_contains "$launch" "--effort" "grok launch must not fall back to --effort for reasoning effort"
  pass "grok omits unsupported max reasoning effort"
}

test_grok_omits_invalid_xhigh_reasoning_effort() {
  local rec id out status launch
  id=profile-grok-xhigh-z6b
  rec=$(make_spawn_case profile-grok-xhigh grok "$id")
  read_case_record "$rec"

  # grok 0.2.99 rejects xhigh (accepted set is only low|medium|high).
  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model grok-4 --effort xhigh)
  status=$?
  expect_code 0 "$status" "grok spawn with unsupported xhigh reasoning effort should omit the effort flag"
  assert_meta_profile "$HOME_DIR/state/$id.meta" grok grok-4 xhigh
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "grok --always-approve --model 'grok-4' \"\$('${ROOT}/bin/fm-operational-input.sh' encode launch-brief < " \
    "grok launch did not preserve the model flag and typed brief when xhigh effort was omitted"
  assert_not_contains "$launch" "--reasoning-effort" "grok launch must omit unsupported xhigh reasoning effort"
  assert_not_contains "$launch" "--effort" "grok launch must not fall back to --effort for reasoning effort"
  pass "grok omits unsupported xhigh reasoning effort"
}

test_opencode_threads_model_and_ignores_effort_axis() {
  local rec id out status launch
  id=profile-opencode-z7
  rec=$(make_spawn_case profile-opencode opencode "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" --model anthropic/claude-sonnet-4-5 --effort high)
  status=$?
  expect_code 0 "$status" "opencode spawn with model and ignored effort should succeed"
  assert_meta_profile "$HOME_DIR/state/$id.meta" opencode anthropic/claude-sonnet-4-5 high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "opencode --model 'anthropic/claude-sonnet-4-5' --prompt" \
    "opencode launch did not thread model"
  assert_not_contains "$launch" "--effort" "opencode launch must not pass unsupported --effort"
  assert_not_contains "$launch" "--variant" "opencode launch must not pass run-only --variant"
  assert_not_contains "$launch" "--thinking" "opencode launch must not pass pi thinking flag"
  pass "opencode receives --model and omits the unsupported effort axis"
}

test_pi_threads_model_and_max_effort() {
  local rec id out status launch
  id=profile-pi-z8
  rec=$(make_spawn_case profile-pi pi "$id")
  read_case_record "$rec"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR" \
    --model openai-codex/gpt-5.6-sol --effort max)
  status=$?
  expect_code 0 "$status" "pi spawn with max effort should succeed"
  assert_meta_profile "$HOME_DIR/state/$id.meta" pi openai-codex/gpt-5.6-sol max
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "pi --model 'openai-codex/gpt-5.6-sol' --thinking 'max' -e" \
    "pi launch did not thread the requested model and max thinking level"
  assert_contains "$launch" "FM_FIRSTMATE_PI_LAUNCH_BRIEF='" \
    "pi launch did not retain its legacy positional-brief source binding for Calm"
  pass "pi receives --model and --thinking max profile flags"
}

test_quota_selected_default_array_reaches_spawn() {
  local rec id quota random out status launch
  id=profile-selected-default-z17
  rec=$(make_spawn_case profile-selected-default claude "$id")
  read_case_record "$rec"
  cat > "$HOME_DIR/config/crew-dispatch.json" <<'JSON'
{"default":[{"harness":"claude","model":"claude-sonnet-5","effort":"low"},{"harness":"codex","model":"gpt-5.5","effort":"high"}]}
JSON
  quota="$CASE_DIR/quota.json"
  random="$CASE_DIR/random"
  printf '\000\000\000\000' > "$random"
  cat > "$quota" <<'JSON'
{"schemaVersion":2,"providers":[{"provider":"claude","state":{"status":"fresh"},"windows":[{"id":"five_hour","kind":"session","percentRemaining":10}]},{"provider":"codex","state":{"status":"fresh"},"windows":[{"id":"five_hour","kind":"session","percentRemaining":90}]}]}
JSON

  cat > "$CASE_DIR/quota-axi" <<JSON
#!/usr/bin/env bash
cat '$quota'
JSON
  chmod +x "$CASE_DIR/quota-axi"

  out=$(FM_DISPATCH_RANDOM_SOURCE="$random" FM_DISPATCH_QUOTA_AXI="$CASE_DIR/quota-axi" \
    run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?

  expect_code 0 "$status" "quota-selected default-array profile should reach spawn without explicit axes"
  assert_contains "$out" "selection basis: quota-selected" "spawn did not expose the selector's quota basis"
  assert_not_contains "$out" "bin/fm-dispatch-select.sh" \
    "the backgrounded selector must not leak a shell job-control notification into spawn output"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex gpt-5.5 high
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "codex --model 'gpt-5.5' -c 'model_reasoning_effort=\"high\"'" \
    "quota-selected default profile did not reach the concrete launch"
  pass "top-level default array resolves through quota selection into the real spawn path"
}

test_batch_forwards_shared_profile_flags() {
  local rec id1 id2 out status
  id1=profile-batch-a-z9
  id2=profile-batch-b-z10
  rec=$(make_spawn_case profile-batch claude "$id1" "$id2")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id1=$PROJ_DIR" "$id2=$PROJ_DIR" --harness codex --model gpt-5 --effort high)
  status=$?
  expect_code 0 "$status" "batch spawn with shared profile flags should succeed"
  assert_contains "$out" "spawned $id1 harness=codex" "first batch task did not use shared harness"
  assert_contains "$out" "spawned $id2 harness=codex" "second batch task did not use shared harness"
  assert_meta_profile "$HOME_DIR/state/$id1.meta" codex gpt-5 high
  assert_meta_profile "$HOME_DIR/state/$id2.meta" codex gpt-5 high
  pass "batch dispatch forwards shared --harness, --model, and --effort to every pair"
}

test_batch_applies_one_identical_default_profile_to_every_pair() {
  local rec id1 id2 out status quota_axi calls
  id1=profile-batch-array-a-z29
  id2=profile-batch-array-b-z30
  rec=$(make_spawn_case profile-batch-array claude "$id1" "$id2")
  read_case_record "$rec"
  enable_mixed_harness_default_array "$HOME_DIR"
  quota_axi=$(make_pi_favouring_quota_bin "$CASE_DIR")

  out=$(FM_DISPATCH_RANDOM_SOURCE="$CASE_DIR/random" FM_DISPATCH_QUOTA_AXI="$quota_axi" \
    run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" \
    "$id1=$PROJ_DIR" "$id2=$PROJ_DIR")
  status=$?
  expect_code 0 "$status" "batch spawn against an array default should succeed"
  assert_contains "$out" "spawned $id1 harness=pi" "first batch pair did not use the resolved default"
  assert_contains "$out" "spawned $id2 harness=pi" "second batch pair did not use the resolved default"
  assert_meta_profile "$HOME_DIR/state/$id1.meta" pi anthropic/claude-sonnet-5 medium
  assert_meta_profile "$HOME_DIR/state/$id2.meta" pi anthropic/claude-sonnet-5 medium
  calls=$(wc -l < "$CASE_DIR/quota-calls.log" | tr -d '[:space:]')
  [ "$calls" = 1 ] || fail "batch should resolve the dispatch default exactly once; quota-axi ran $calls times"
  pass "a batch resolves the dispatch default once and gives every pair the identical profile"
}

test_malformed_dispatch_config_refuses_unprofiled_spawn() {
  local rec id out status
  id=profile-malformed-z18
  rec=$(make_spawn_case profile-malformed claude "$id")
  read_case_record "$rec"
  printf '%s\n' '{"default":' > "$HOME_DIR/config/crew-dispatch.json"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$PROJ_DIR")
  status=$?
  expect_code 1 "$status" "malformed dispatch config should refuse the spawn"
  assert_contains "$out" "config/crew-dispatch.json is malformed" \
    "malformed dispatch config refusal was not explicit"
  assert_absent "$HOME_DIR/state/$id.meta" "malformed dispatch config should refuse before meta is written"
  pass "malformed dispatch config never silently falls through to an unprofiled spawn"
}

test_active_dispatch_profile_does_not_block_secondmate_launch() {
  local rec id sm out status
  id=profile-secondmate-z16
  rec=$(make_spawn_case profile-secondmate codex "$id")
  read_case_record "$rec"
  enable_dispatch_profile "$HOME_DIR"
  sm="$CASE_DIR/secondmate-home"
  make_seeded_secondmate_home "$sm" "$id"

  out=$(run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$LAUNCH_LOG" "$id" "$sm" --secondmate)
  status=$?
  expect_code 0 "$status" "secondmate spawn should be exempt from the dispatch-profile explicit harness requirement"
  assert_contains "$out" "spawned $id harness=codex kind=secondmate" "secondmate launch did not use secondmate harness resolution"
  assert_grep "kind=secondmate" "$HOME_DIR/state/$id.meta" "secondmate meta missing kind=secondmate"
  assert_meta_profile "$HOME_DIR/state/$id.meta" codex default default
  pass "active crew-dispatch profile does not block secondmate launches"
}

test_no_profile_keeps_claude_profile_defaults
test_active_dispatch_profile_applies_default_for_ship
test_active_dispatch_profile_applies_default_for_scout
test_active_dispatch_profile_allows_explicit_harness
test_active_dispatch_profile_fills_partial_explicit_axes
test_explicit_other_harness_does_not_inherit_default_model_and_effort
test_rules_without_default_falls_back_to_static_crew_harness
test_active_dispatch_profile_explicit_model_and_effort_win
test_active_dispatch_profile_allows_positional_harness
test_active_dispatch_profile_allows_raw_launch_command
test_claude_threads_model_and_effort
test_codex_threads_model_and_effort
test_codex_omits_invalid_max_effort
test_grok_threads_model_and_reasoning_effort
test_grok_omits_invalid_max_reasoning_effort
test_grok_omits_invalid_xhigh_reasoning_effort
test_opencode_threads_model_and_ignores_effort_axis
test_pi_threads_model_and_max_effort
test_quota_selected_default_array_reaches_spawn
test_pinned_harness_filters_mixed_default_array_deterministically
test_pinned_harness_absent_from_default_array_inherits_nothing
test_single_object_default_resolves_without_quota_selection
test_fully_pinned_spawn_never_reaches_quota_selection
test_dispatch_selection_timeout_falls_back_to_first_candidate
test_batch_forwards_shared_profile_flags
test_batch_applies_one_identical_default_profile_to_every_pair
test_malformed_dispatch_config_refuses_unprofiled_spawn
test_malformed_dispatch_config_allows_fully_explicit_spawn
test_malformed_dispatch_config_allows_pinned_opencode_without_effort
test_malformed_dispatch_config_refuses_partially_pinned_spawn
test_malformed_dispatch_config_allows_raw_launch_command
test_active_dispatch_profile_does_not_block_secondmate_launch

echo "# all fm-spawn-dispatch-profile tests passed"
