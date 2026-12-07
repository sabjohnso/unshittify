#!/usr/bin/env bats
# Tests of hooks/remind-prose-rules.sh, the UserPromptSubmit hook that adds
# a reminder of the prose rules to the context after each prompt. The hook
# gives advice. It makes no decision, so no test reads a transcript.

load helpers

setup() {
  HOOK="${HOOKS_DIR}/remind-prose-rules.sh"
}

prompt_payload() { stdin_payload hook_event_name=UserPromptSubmit cwd=/work; }

@test "the hook prints a reminder of Simplified Technical English and correct grammar" {
  run_hook "$HOOK" "$(prompt_payload)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Simplified Technical English"* ]]
  [[ "$output" == *"ASD-STE100"* ]]
  [[ "$output" == *"grammar"* ]]
}

@test "the reminder names the skill that holds the rules" {
  run_hook "$HOOK" "$(prompt_payload)"
  [[ "$output" == *"communication:simplified-technical-english"* ]]
}

# The harness reads a JSON object on stdout as a decision. The reminder is
# plain text, so the harness adds it to the context and blocks nothing.
@test "the reminder is plain text and not a JSON decision" {
  run_hook "$HOOK" "$(prompt_payload)"
  [ -n "$output" ]
  ! printf '%s' "$output" | jq -e 'type == "object"' >/dev/null 2>&1
}

# Law: the output is invariant under the payload. The hook has no input that
# can remove the reminder, so a payload that it cannot parse, an empty one,
# and one of a different event all give the same text and the status 0.
@test "law: each payload gives the same reminder and the status 0" {
  local reference payload
  run_hook "$HOOK" "$(prompt_payload)"
  reference="$output"
  for payload in \
    '' \
    'not json' \
    '[]' \
    'null' \
    '{' \
    '{"hook_event_name":"Stop","stop_hook_active":true}' \
    '{"prompt":"Briefly, what is the time?"}' \
    "$(stdin_payload hook_event_name=UserPromptSubmit cwd='/a b/c')" \
    $'{"prompt":"line one\\nline two"}\n{"second":"object"}'; do
    run_hook "$HOOK" "$payload"
    [ "$status" -eq 0 ] || { echo "status $status for payload: $payload"; return 1; }
    [ "$output" = "$reference" ] || { echo "different output for payload: $payload"; return 1; }
  done
}

# The harness can close the pipe before the hook reads it. The hook does not
# read stdin, so a closed stdin gives the same reminder.
@test "a closed stdin gives the reminder" {
  run bash "$HOOK" <&-
  [ "$status" -eq 0 ]
  [[ "$output" == *"Simplified Technical English"* ]]
}
