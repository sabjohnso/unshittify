#!/usr/bin/env bash
# UserPromptSubmit hook. It prints a reminder of the prose rules. The
# harness adds the stdout of this hook to the context of the model, after
# the prompt of the user.
#
# The hook gives advice. It does not check the reply, and it blocks nothing.
# It does not read stdin, so no payload can remove the reminder. A prompt
# that asks for a brief reply gets the reminder too, because a brief reply
# is prose.
set -euo pipefail

REMINDER="Write the reply in Simplified Technical English (ASD-STE100) and with correct grammar. The communication:simplified-technical-english skill holds the rules."

main() {
  printf '%s\n' "$REMINDER"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main
fi
