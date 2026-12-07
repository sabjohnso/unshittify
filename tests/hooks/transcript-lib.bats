#!/usr/bin/env bats
# Unit tests for the shared transcript helpers in hooks/lib/transcript.sh.
# Each test sources the library directly (it defines functions only and runs
# nothing) and calls find_turn_start_line or tool_use_events_since_line
# against synthetic transcript fixtures.

load helpers

setup() {
  # shellcheck source=/dev/null
  source "${HOOKS_DIR}/lib/transcript.sh"
}

# --- find_turn_start_line -------------------------------------------------

@test "the last genuine user prompt is the boundary, also when a marker follows it" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event 'do the thing')" \
    "$(tool_use_event Skill skill=communication:review-prose)" \
    "$(last_prompt_marker)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "a tool_result user message is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event 'do the thing')" \
    "$(tool_result_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "an isMeta injection is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event 'do the thing')" \
    "$(meta_injection_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "a prompt with array content is a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(tool_use_event Read)" \
    "$(user_prompt_array_event 'do the thing')")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 2 ]
}

@test "the most recent genuine prompt wins" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event 'first prompt')" \
    "$(tool_use_event Edit)" \
    "$(user_prompt_event 'second prompt')")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 3 ]
}

@test "the function falls back to the last-prompt marker when no genuine prompt exists" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(last_prompt_marker)" \
    "$(tool_use_event Edit)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "an empty transcript returns 1 and is silent" {
  transcript="$(mktemp "$(fixture_dir)/empty.XXXXXX.jsonl")"
  : > "$transcript"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "a transcript that is not empty and has no prompt or marker returns 1 and warns" {
  transcript="$(write_transcript "$(tool_use_event Edit)")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no user prompt or last-prompt marker in non-empty transcript"* ]]
}

# --- tool_use_events_since_line, anchored at the boundary ------------------
# These tests compose find_turn_start_line and tool_use_events_since_line as
# the hooks do. There is no wrapper for it. The hooks need the boundary on
# its own for the brevity check. So each hook composes the two calls itself,
# and its suite pins the composition end to end.

@test "the function emits one shaped event per tool_use after the start of the turn" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n%s\n' \
    "$(user_prompt_event 'do and review')" \
    "$(tool_use_event Edit)" \
    "$(tool_use_event Skill skill=development:review-nst)" \
    "$(tool_use_event Agent subagent_type=nst-reviewer)")")"
  start="$(find_turn_start_line "$transcript")"
  run tool_use_events_since_line "$transcript" "$start"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '"name":"Edit"')" -eq 1 ]
  [[ "$output" == *'"skill":"development:review-nst"'* ]]
  [[ "$output" == *'"subagent_type":"nst-reviewer"'* ]]
}

@test "the shaped event carries the path of a file edit tool" {
  # Write and Edit name their file in file_path. NotebookEdit names it in
  # notebook_path. Both reach the one file_path field of the shaped event.
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event 'write it')" \
    "$(tool_use_event Write file_path=/tmp/draft.md)" \
    '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"NotebookEdit","input":{"notebook_path":"/tmp/n.ipynb"}}]}}')")"
  start="$(find_turn_start_line "$transcript")"
  run tool_use_events_since_line "$transcript" "$start"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"name":"Write"'*'"file_path":"/tmp/draft.md"'* ]]
  [[ "$output" == *'"name":"NotebookEdit"'*'"file_path":"/tmp/n.ipynb"'* ]]
}

@test "the function excludes the tool_use events before the turn boundary" {
  # A review from an earlier turn (before the current prompt) must not count.
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n%s\n' \
    "$(tool_use_event Skill skill=development:review-nst)" \
    "$(user_prompt_event 'now do the work')" \
    "$(tool_use_event Edit)" \
    "$(tool_use_event Skill skill=development:review-tdd)")")"
  start="$(find_turn_start_line "$transcript")"
  run tool_use_events_since_line "$transcript" "$start"
  [ "$status" -eq 0 ]
  [[ "$output" != *'"skill":"development:review-nst"'* ]]
  [[ "$output" == *'"skill":"development:review-tdd"'* ]]
  [[ "$output" == *'"name":"Edit"'* ]]
}

# A half-written final line is the normal case, not a rare one. The harness
# appends to the transcript while the hook reads it. When the scan loses the
# events it already found because the last line is incomplete, it tells
# enforce-code-review.sh that nothing was edited. That is fail-open.
@test "the scan skips a malformed line, and the events around it remain" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n%s\n' \
    "$(user_prompt_event 'do the work')" \
    "$(tool_use_event Edit)" \
    '{"type":"assistant","message":{"content":[{"type":"tool_' \
    "$(tool_use_event Read)")")"
  start="$(find_turn_start_line "$transcript" 2>/dev/null)"
  result="$(tool_use_events_since_line "$transcript" "$start" 2>/dev/null)"
  [[ "$result" == *'"name":"Edit"'* ]]
  [[ "$result" == *'"name":"Read"'* ]]
}

@test "the scan reports a malformed line after the boundary on stderr" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event 'do the work')" \
    "$(tool_use_event Edit)" \
    'this is not json')")"
  start="$(find_turn_start_line "$transcript")"
  run tool_use_events_since_line "$transcript" "$start"
  [[ "$output" == *"malformed"* ]]
}

@test "a warning never reaches stdout as an event" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event 'do the work')" \
    "$(tool_use_event Edit)" \
    'this is not json')")"
  start="$(find_turn_start_line "$transcript" 2>/dev/null)"
  result="$(tool_use_events_since_line "$transcript" "$start" 2>/dev/null)"
  run bash -c 'printf "%s" "$1" | jq -e -c . >/dev/null' _ "$result"
  [ "$status" -eq 0 ]
}

# --- tool_use_events_since_line --------------------------------------------

@test "tool_use_events_since_line starts at the given line, not the turn boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(tool_use_event Edit)" \
    "$(user_prompt_event 'do the work')" \
    "$(tool_use_event Read)")")"
  run tool_use_events_since_line "$transcript" 3
  [ "$status" -eq 0 ]
  [[ "$output" == *'"name":"Read"'* ]]
  [[ "$output" != *'"name":"Edit"'* ]]
}

# --- agent_invoked_since_line -----------------------------------------------

@test "agent_invoked_since_line succeeds on an exact subagent_type match" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event)" \
    "$(tool_use_event Task subagent_type=communication:prose-reviewer)")")"
  run agent_invoked_since_line "$transcript" 1 communication:prose-reviewer
  [ "$status" -eq 0 ]
}

@test "agent_invoked_since_line fails on a near-miss name" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event)" \
    "$(tool_use_event Task subagent_type=communication:prose-reviewer-preview)")")"
  run agent_invoked_since_line "$transcript" 1 communication:prose-reviewer
  [ "$status" -ne 0 ]
}

@test "agent_invoked_since_line fails when only a skill with the same name ran" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event)" \
    "$(tool_use_event Skill skill=communication:prose-reviewer)")")"
  run agent_invoked_since_line "$transcript" 1 communication:prose-reviewer
  [ "$status" -ne 0 ]
}

@test "agent_invoked_since_line gives the same result for duplicate calls" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_event)" \
    "$(tool_use_event Task subagent_type=communication:prose-reviewer)" \
    "$(tool_use_event Task subagent_type=communication:prose-reviewer)")")"
  run agent_invoked_since_line "$transcript" 1 communication:prose-reviewer
  [ "$status" -eq 0 ]
}

@test "agent_invoked_since_line ignores the calls before the start line" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(tool_use_event Task subagent_type=communication:prose-reviewer)" \
    "$(user_prompt_event)" \
    "$(tool_use_event Edit)")")"
  run agent_invoked_since_line "$transcript" 2 communication:prose-reviewer
  [ "$status" -ne 0 ]
}

# --- transcript_judgeable ---------------------------------------------------

@test "transcript_judgeable fails on an empty path" {
  run transcript_judgeable ""
  [ "$status" -ne 0 ]
}

@test "transcript_judgeable fails on a file that does not exist" {
  run transcript_judgeable /nonexistent/transcript.jsonl
  [ "$status" -ne 0 ]
}

@test "transcript_judgeable succeeds on an existing file" {
  transcript="$(write_transcript "$(user_prompt_event)")"
  run transcript_judgeable "$transcript"
  [ "$status" -eq 0 ]
}

# --- harness injections are not turn boundaries ---------------------------
#
# A boundary must be a message that the USER sent. The harness records
# several of its own messages in the user role with plain string content.
# Each one that counts as a boundary discards, with no error, the evidence
# of all that the assistant did before it in the same turn.
#
# The task-notification case is the one that causes damage, and it is not
# hypothetical. The harness writes it after the Agent tool_use that started
# the subagent. So a hook that anchors on the last user message that
# qualifies can never see a review that was delegated asynchronously.

@test "a task notification is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(typed_prompt_event 'review this project')" \
    "$(tool_use_event Agent subagent_type=communication:prose-reviewer)" \
    "$(task_notification_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "a delegated review stays visible after its completion notification" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(typed_prompt_event 'review this project')" \
    "$(tool_use_event Agent subagent_type=communication:prose-reviewer)" \
    "$(task_notification_event)")")"
  start_line="$(find_turn_start_line "$transcript")"
  run agent_invoked_since_line "$transcript" "$start_line" communication:prose-reviewer
  [ "$status" -eq 0 ]
}

@test "a slash-command marker is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(typed_prompt_event 'do the thing')" \
    "$(slash_command_marker_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

# The content rule is the fallback for transcripts recorded before the
# origin field existed. So it must find the wrapper tag wherever the harness
# put it inside the leading whitespace. ltrimstr removes its argument exactly
# once. A second leading newline (or a leading space) left the tag unseen,
# and the injection then acted as a boundary. That moved the turn start
# FORWARD, past the delegation, in the one direction this rule must never
# move it.

@test "a wrapper tag behind two newlines is not a boundary" {
  injection="$(jq -nc '{type:"user", message:{role:"user",
    content:"\n\n<task-notification>\n<status>completed</status>\n</task-notification>"}}')"
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(typed_prompt_event 'review this project')" \
    "$(tool_use_event Agent subagent_type=communication:prose-reviewer)" \
    "$injection")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "a wrapper tag behind a leading space is not a boundary" {
  injection="$(jq -nc '{type:"user", message:{role:"user",
    content:" <system-reminder>context</system-reminder>"}}')"
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(typed_prompt_event 'review this project')" \
    "$(tool_use_event Agent subagent_type=communication:prose-reviewer)" \
    "$injection")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "local command stdout is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(typed_prompt_event 'do the thing')" \
    "$(local_command_stdout_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "a typed prompt after a task notification is still a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(typed_prompt_event 'first prompt')" \
    "$(task_notification_event)" \
    "$(typed_prompt_event 'second prompt')")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 3 ]
}

@test "a plain string prompt with no origin field is still a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(tool_use_event Read)" \
    "$(user_prompt_event 'an older-format prompt with no origin recorded')")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 2 ]
}

# --- the boundary rule only ever moves the boundary earlier -----------------
#
# The code and CLAUDE.md state that the rejection rules in
# find_turn_start_line only move the turn start EARLIER. That is what makes a
# wrong judgement cost a redundant review and not a missed one. A stated
# invariant with no test is exactly the gap that this suite closes.

@test "the rejection of a harness message never moves the boundary later" {
  local injection
  for injection in "$(task_notification_event)" \
                   "$(slash_command_marker_event)" \
                   "$(local_command_stdout_event)"; do
    transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
      "$(typed_prompt_event 'the real prompt')" \
      "$(tool_use_event Agent subagent_type=communication:prose-reviewer)" \
      "$injection")")"
    run find_turn_start_line "$transcript"
    [ "$status" -eq 0 ]
    [ "$output" -le 3 ]
    [ "$output" -eq 1 ]
  done
}

@test "harness messages added at the end do not change the boundary" {
  local one many
  one="$(write_transcript "$(printf '%s\n%s\n' \
    "$(typed_prompt_event 'the real prompt')" \
    "$(task_notification_event)")")"
  many="$(write_transcript "$(printf '%s\n%s\n%s\n%s\n' \
    "$(typed_prompt_event 'the real prompt')" \
    "$(task_notification_event a1)" \
    "$(task_notification_event a2)" \
    "$(task_notification_event a3)")")"
  [ "$(find_turn_start_line "$one")" -eq "$(find_turn_start_line "$many")" ]
}

# --- one transcript object is one boundary verdict --------------------------
#
# The boundary is a LINE NUMBER, so the output of the classifier and the
# lines of the file must stay in step. A user message can carry several text
# blocks. A classifier that reads the blocks and not the message emits one
# verdict per block, and every line number after it moves forward. The
# boundary then lands after the tool calls of the turn. That is fail-open for
# both enforce hooks.

@test "a prompt of several text blocks is one boundary, not one per block" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_multiblock_event 4 'do the work')" \
    "$(tool_use_event Edit)" \
    "$(tool_use_event Skill skill=development:review-tdd)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "all the events after a multi-block prompt are visible" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(user_prompt_multiblock_event 4 'do the work')" \
    "$(tool_use_event Edit)" \
    "$(tool_use_event Skill skill=development:review-tdd)")")"
  start="$(find_turn_start_line "$transcript")"
  run tool_use_events_since_line "$transcript" "$start"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"name":"Edit"'* ]]
  [[ "$output" == *'"skill":"development:review-tdd"'* ]]
}

@test "the boundary never points past the end of the transcript" {
  local prompt
  for prompt in "$(user_prompt_event 'a plain string prompt')" \
                "$(typed_prompt_event 'a typed prompt')" \
                "$(user_prompt_array_event 'a one-block prompt')" \
                "$(user_prompt_multiblock_event 2)" \
                "$(user_prompt_multiblock_event 4)" \
                "$(user_prompt_multiblock_event 9)"; do
    transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
      "$prompt" \
      "$(tool_use_event Edit)" \
      "$(tool_use_event Read)")")"
    run find_turn_start_line "$transcript"
    [ "$status" -eq 0 ]
    [ "$output" -le "$(wc -l < "$transcript")" ]
  done
}

# --- the last-prompt fallback matches records, not quoted text --------------

@test "a tool_result that embeds the last-prompt marker is not a boundary" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(tool_use_event Edit)" \
    "$(tool_result_embedding_marker_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 1 ]
}

@test "an embedded last-prompt marker never moves the boundary past a real one" {
  transcript="$(write_transcript "$(printf '%s\n%s\n%s\n' \
    "$(last_prompt_marker)" \
    "$(tool_use_event Edit)" \
    "$(tool_result_embedding_marker_event)")")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

# --- schema drift in the boundary scan is visible ---------------------------
#
# The boundary classifier is the more important of the two scans. Every
# hook anchors on it. It must report a line that it cannot read. It must not
# treat that line as "nothing here" with no error.

@test "the boundary scan reports a line it could not parse" {
  transcript="$(write_transcript "$(printf '%s\n%s\n' \
    "$(user_prompt_event 'do the work')" \
    'this is not json')")"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [[ "$output" == *"malformed"* ]]
}

# --- a partially written final line ----------------------------------------
#
# The harness appends while the hook reads, so the final line is often
# incomplete. Whatever the scan makes of it, the boundary must not land after
# the events of the turn that it opens.

@test "a prompt on an unterminated final line does not push the boundary past it" {
  transcript="$(mktemp "$(fixture_dir)/partial.XXXXXX.jsonl")"
  printf '%s\n' "$(tool_use_event Edit)" > "$transcript"
  printf '%s' "$(user_prompt_event 'the newest prompt')" >> "$transcript"
  run find_turn_start_line "$transcript"
  [ "$status" -eq 0 ]
  [ "$output" -le 2 ]
}

# --- the boundary invariant, over generated transcripts ---------------------
#
# transcript.sh states the rule as a law. The rejection of a message that
# the harness wrote only moves the turn start EARLIER. An earlier
# boundary can only let a hook see more of the turn, never less. CLAUDE.md
# repeats it. Fixed examples pinned it: three injection strings against one
# transcript shape, and six prompt shapes that the same two lines always
# followed. That is what once let the boundary run past the end of a file of
# three lines.
#
# The generator below varies what the examples held constant. It varies the
# length of the transcript and the number and order of the harness messages
# at the end. It also varies whether malformed lines are between them. It
# uses the seeded LCG
# idiom from enforce-code-review-internals.bats, so a failed trial occurs
# again on a rerun.

BOUNDARY_SEED=20260830
BOUNDARY_TRIALS=12

boundary_prng_reset() { BOUNDARY_STATE="$BOUNDARY_SEED"; }

boundary_prng_next() {
  BOUNDARY_STATE=$(( (BOUNDARY_STATE * 1103515245 + 12345) % 2147483648 ))
  BOUNDARY_VALUE=$(( (BOUNDARY_STATE / 65536) % $1 ))
}

# One line of each kind that the harness writes and the boundary rule must
# reject. Two more shapes fooled the rule before: a tool_result that
# quotes the marker text, and a prompt with several text blocks.
harness_line() {
  case "$1" in
    0) task_notification_event ;;
    1) slash_command_marker_event ;;
    2) local_command_stdout_event ;;
    3) meta_injection_event ;;
    4) tool_result_embedding_marker_event ;;
    *) tool_result_event ;;
  esac
}

@test "law: the boundary never points past the end of the transcript" {
  boundary_prng_reset
  for _ in $(seq "$BOUNDARY_TRIALS"); do
    boundary_prng_next 4
    local blocks=$(( BOUNDARY_VALUE + 1 ))
    boundary_prng_next 5
    local injections="$BOUNDARY_VALUE"
    boundary_prng_next 3
    local trailing=$(( BOUNDARY_VALUE + 1 ))

    local lines
    lines="$(user_prompt_multiblock_event "$blocks")"
    for _ in $(seq 0 "$injections"); do
      boundary_prng_next 6
      lines="$(printf '%s\n%s' "$lines" "$(harness_line "$BOUNDARY_VALUE")")"
    done
    for _ in $(seq "$trailing"); do
      lines="$(printf '%s\n%s' "$lines" "$(tool_use_event Edit)")"
    done

    local transcript total start
    transcript="$(write_transcript "$lines")"
    total="$(wc -l < "$transcript")"
    start="$(find_turn_start_line "$transcript")"

    [ -n "$start" ] || {
      echo "no boundary (seed $BOUNDARY_SEED, blocks=$blocks injections=$injections)" >&2
      return 1
    }
    [ "$start" -ge 1 ] || {
      echo "boundary $start below 1 (seed $BOUNDARY_SEED)" >&2
      return 1
    }
    [ "$start" -le "$total" ] || {
      echo "boundary $start past EOF $total (seed $BOUNDARY_SEED, blocks=$blocks injections=$injections trailing=$trailing)" >&2
      return 1
    }
  done
}

@test "law: a harness message added at the end never moves the boundary later" {
  boundary_prng_reset
  for _ in $(seq "$BOUNDARY_TRIALS"); do
    boundary_prng_next 4
    local blocks=$(( BOUNDARY_VALUE + 1 ))

    local base
    base="$(printf '%s\n%s' \
      "$(user_prompt_multiblock_event "$blocks")" \
      "$(tool_use_event Edit)")"

    local before after grown
    before="$(find_turn_start_line "$(write_transcript "$base")")"

    grown="$base"
    boundary_prng_next 4
    local extra=$(( BOUNDARY_VALUE + 1 ))
    for _ in $(seq "$extra"); do
      boundary_prng_next 6
      grown="$(printf '%s\n%s' "$grown" "$(harness_line "$BOUNDARY_VALUE")")"
    done
    after="$(find_turn_start_line "$(write_transcript "$grown")")"

    [ "$after" -le "$before" ] || {
      echo "boundary moved later: $before -> $after (seed $BOUNDARY_SEED, blocks=$blocks extra=$extra)" >&2
      return 1
    }
  done
}

# --- turn_requests_brevity ------------------------------------------------
# The one-turn opt-out of the user from the code review gate: a genuine prompt
# whose text opens with "Briefly" or "briefly". Only positive evidence
# counts. A marker fallback or a "briefly" in the middle of a sentence must
# never stand a gate down.

@test "a prompt that starts with Briefly requests brevity" {
  transcript="$(write_transcript "$(user_prompt_event 'Briefly, what does this function do?')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -eq 0 ]
}

@test "a prompt that starts with lowercase briefly requests brevity" {
  transcript="$(write_transcript "$(user_prompt_event 'briefly explain the turn boundary')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -eq 0 ]
}

@test "a prompt with array content that starts with Briefly requests brevity" {
  transcript="$(write_transcript "$(user_prompt_array_event 'Briefly describe the fix')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -eq 0 ]
}

@test "a prompt with leading whitespace before Briefly requests brevity" {
  transcript="$(write_transcript "$(user_prompt_event '  Briefly: is this correct?')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -eq 0 ]
}

@test "briefly in the middle of a sentence does not request brevity" {
  transcript="$(write_transcript "$(user_prompt_event 'Explain briefly what this does')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -ne 0 ]
}

@test "a prompt that starts with Brief alone does not request brevity" {
  transcript="$(write_transcript "$(user_prompt_event 'Brief me on the hooks')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -ne 0 ]
}

@test "a last-prompt marker boundary never requests brevity" {
  transcript="$(write_transcript "$(printf '%s\n%s' \
    "$(last_prompt_marker)" \
    "$(tool_use_event Edit)")")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -ne 0 ]
}

@test "a line that jq cannot parse never requests brevity" {
  transcript="$(write_transcript 'Briefly - not json at all')"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -ne 0 ]
}

@test "a word that only starts with briefly does not request brevity" {
  transcript="$(write_transcript "$(user_prompt_event 'Brieflyish notes are fine here')")"
  run turn_requests_brevity "$transcript" 1
  [ "$status" -ne 0 ]
}

@test "Briefly with punctuation or the end of the text after it requests brevity" {
  local text
  for text in 'Briefly' 'Briefly.' 'briefly: the gist' 'Briefly, please'; do
    transcript="$(write_transcript "$(user_prompt_event "$text")")"
    turn_requests_brevity "$transcript" 1 || {
      echo "did not match: $text" >&2
      return 1
    }
  done
}

@test "law: a record that the harness wrote and that starts with Briefly never requests brevity" {
  # The opt-out needs a GENUINE prompt. Every shape that the harness writes
  # and the boundary classifier rejects must also fail this check, also when
  # its text opens with the trigger word. Otherwise a subagent completion or
  # an injected instruction could stand the gates down for the user.
  local line
  for line in \
    "$(meta_injection_event 'Briefly injected instructions')" \
    "$(task_notification_event)" \
    "$(slash_command_marker_event '/briefly')" \
    "$(local_command_stdout_event)" \
    "$(tool_result_event)" \
    "$(tool_result_embedding_marker_event)"; do
    transcript="$(write_transcript "$line")"
    if turn_requests_brevity "$transcript" 1; then
      echo "harness record requested brevity: $line" >&2
      return 1
    fi
  done
}

# --- turn_prompt_text -----------------------------------------------------

@test "turn_prompt_text returns the text of a string prompt unchanged" {
  transcript="$(write_transcript "$(user_prompt_event 'the exact words the user typed')")"
  run turn_prompt_text "$transcript" 1
  [ "$status" -eq 0 ]
  [ "$output" = "the exact words the user typed" ]
}

@test "turn_prompt_text returns the text of an array prompt unchanged" {
  transcript="$(write_transcript "$(user_prompt_array_event 'array words the user typed')")"
  run turn_prompt_text "$transcript" 1
  [ "$status" -eq 0 ]
  [ "$output" = "array words the user typed" ]
}

@test "turn_prompt_text prints nothing for a record that is not a prompt" {
  transcript="$(write_transcript "$(last_prompt_marker)")"
  run turn_prompt_text "$transcript" 1
  [ -z "$output" ]
}
