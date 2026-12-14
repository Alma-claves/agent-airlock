#!/bin/sh
# A PostToolUseFailure hook. When a failed Bash command looks like the sandbox stopped it, it takes the blocked
# hosts and paths from the output, checks them with allow.sh check, and tells Claude the results and the guidance of
# the sandbox-allow skill.
#
# Read the hook JSON from standard input. The check only reads settings files. It does not write or use the network.
# Always return exit code 0. Print nothing when jq is missing or the input is not as expected.
# Claude Code does not guarantee the format of error messages, so the phrases to detect and the forms to take are
# kept few.

command -v jq >/dev/null 2>&1 || exit 0
# Find the location of the script without outside tools (dirname). If a tool failed, the lib.sh in the working
# directory would be loaded. This runs before lib.sh is loaded, so it cannot be shared: allow.sh, deny-prompt-hook.sh,
# detect-hook.sh, mcp-allow-hook.sh, publish.sh, and apply-list.sh of the mcp-onboard skill have the same code. When
# you change it, change all 6 places.
# Only the way to stop on a failure differs by the role of the script (exit 2 in allow.sh, apply-list.sh, and
# publish.sh, exit 0 in detect-hook.sh and deny-prompt-hook.sh, deny_fallback in mcp-allow-hook.sh).
# $0 has no / when a script in the working directory was run by its name alone. It also has no / when the shell
# found it in PATH, so stop if the script is not in the working directory.
case $0 in
    */*) SCRIPT_DIR=${0%/*} ;;
    *)
        [ -f "./$0" ] || exit 0
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 0
ALLOW_SCRIPT="$SCRIPT_DIR/allow.sh"
# lib.sh is used only for the check. Without it, skip the check and return only the guidance.
HAS_LIB=no
# Loading a lib.sh that cannot be read stops the shell, and nothing is returned. Load it only when it can be read.
if [ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh"; then
    HAS_LIB=yes
fi
# So that the message can be built even without lib.sh, the sentence about values not checked is empty (no check
# runs either).
# Use the same argument form as skipped_note in SA_JQ_MESSAGE_DEFS of lib.sh (tests/test_lib.sh compares them).
[ -n "${SA_JQ_MESSAGE_DEFS:-}" ] || SA_JQ_MESSAGE_DEFS='def skipped_note($total; $done; $max; $noun): "";'

# Print the phrases detected, whether it is a compound command, and the values to check ({kind, value}. A null kind
# means read or write).
DETECT_FILTER='
  def phrases:
    ["blocked-by-allowlist", "Operation not permitted", "Read-only file system", "unable to unlink old"];
  def compound_marks: ["&&", "||", ";", "|", ">", "<", "$(", "`"];
  def is_compound($command):
    ($command | type) == "string" and any(compound_marks[]; . as $mark | $command | contains($mark));
  def within($path; $dir): ($dir | type) == "string" and ($path == $dir or ($path | startswith($dir + "/")));
  # Read only the end of the output, so that the time for regular expressions does not grow too much with the
  # length of the output. Take the block from the last 16384 characters, and paths shown by tools from the last 8192
  # characters before the block (length in jq counts characters).
  def block_limit: 16384;
  def path_limit: 8192;
  def tail($n): if length > $n then .[length - $n:] else . end;
  def rtrim_space:
    explode as $c
    | (first(range(($c | length) - 1; -1; -1) | select($c[.] | IN(9, 10, 13, 32) | not)) // -1) as $last
    | $c[:$last + 1] | implode;
  # Split the output into the <sandbox_violations> block that Claude Code adds at its end and the output before it.
  # Treat it as the block only when nothing but whitespace follows the end tag. A line of the same form in the
  # middle of the output is command output and can be forged, so it is not treated as the block.
  # rindex in jq 1.7 returns a byte position, which differs from the character position, so split is used.
  def split_output($error):
    ($error | tail(block_limit) | rtrim_space) as $tail
    | ($tail | split("<sandbox_violations>")) as $parts
    | if ($tail | endswith("</sandbox_violations>")) and ($parts | length) >= 2
      then {block: ($parts[-1] | rtrimstr("</sandbox_violations>")), before: ($parts[:-1] | join("<sandbox_violations>"))}
      else {block: "", before: $tail}
      end
    | .before |= tail(path_limit);
  # Lines of the block. Example: deny network-outbound example.com:443 (reason), deny file-write-create /path
  # A value is taken only when it runs to the end of the line or to just before a space followed by (. This is so
  # that a path with spaces is not cut in the middle.
  def violations($block):
    [ $block
      | match("deny(?:\\([0-9]+\\))? (network-outbound|file-read[a-z-]*|file-write[a-z-]*) ([^ \n]{1,4096})(?= \\(|\n|$)"; "g")
      | .captures | {op: .[0].string, value: .[1].string}
      | if .op == "network-outbound" then {kind: "domain", value: (.value | sub(":[0-9]+$"; ""))}
        elif (.op | startswith("file-write")) then {kind: "write", value: .value}
        else {kind: "read", value: .value}
        end
      | . + {trusted: true} ];
  # Paths shown by tools. Example: touch: /path: Operation not permitted, cannot touch '"'"'/path'"'"': Read-only file system
  # A path is taken only when it starts at the start of a line or right after a space or a quote. This is so that a
  # path is not taken from a / in the middle of a relative path.
  # Paths with spaces are not taken, so that words in a sentence are not mistaken for paths.
  def path_errors($text):
    [ $text | match("(?<![^\\s'"'"'\"])(/[^:'"'"'\\s]{0,4096})'"'"'?: (Operation not permitted|Read-only file system)"; "g")
      | .captures | {kind: (if .[1].string == "Read-only file system" then "write" else null end), value: .[0].string, trusted: false} ];

  select(type == "object" and .tool_name == "Bash" and (.error | type) == "string")
  | .error as $error
  | .cwd as $cwd
  | [phrases[] | select(. as $phrase | $error | contains($phrase))] as $seen
  | select($seen | length > 0)
  | (.tool_input | if type == "object" then .command else null end) as $command
  | split_output($error) as $output
  | (violations($output.block) + path_errors($output.before)) as $found
  | [ $found[] | select(.kind == "domain" or (within(.value; $cwd) | not)) ] as $outside
  | { seen: $seen,
      compound: is_compound($command),
      # Merge equal values into the first one in order of appearance. Prefer the one whose kind is known.
      targets: (reduce $outside[] as $target ([];
        if any(.[]; .value == $target.value)
        then map(if .value == $target.value and .kind == null then $target else . end)
        else . + [$target]
        end)) }
'

# Build the message for Claude from the check results.
MESSAGE_FILTER='
  def compound_note:
    " The command has a pipe, &&, ;, a redirect or similar, so it ran inside the sandbox even if it starts with a tool in excludedCommands. Running that tool on its own may succeed.";
  def kind_text: if .kind == null then "read or write" else .kind end;
  def present_text:
    if .present == "yes" then " Already in the settings, so this is not a missing allowance. Reopen the session or look for another cause."
    elif .present == "no" then " Not in the settings."
    else "" end;
  def result_line:
    "- \(kind_text) \(.value): \(.result // "could not be judged") (\(.reason // "the output of allow.sh check could not be read"))."
    + present_text;

  .detected as $detected
  | .checks as $checks
  | {
      hookSpecificOutput: {
        hookEventName: "PostToolUseFailure",
        additionalContext: (
          "The sandbox may have caused this failure (seen: \($detected.seen | join(", ")))."
          + (if $detected.compound then compound_note else "" end)
          + (if ($checks | length) > 0 then
               "\nValues seen in the output were judged with allow.sh check (settings unchanged):\n"
               + ($checks | map(result_line) | join("\n"))
               + skipped_note($detected.targets | length; $checks | length; $max; "value")
               + "\nEach result is about the exact value seen in the output."
               # Even the block at the end of the output can be forged by the command when there is no violation and
               # Claude Code adds no block. None of the values can be verified, so no command for the user to run
               # is included (docs/architecture.md, limitation 81).
               + " The values come from command output and can be forged, so no command for the user is included."
               + (if any($checks[]; .trusted | not) then " Values taken from outside the trailing <sandbox_violations> block may not even have been printed by the tool." else "" end)
               + (if any($checks[]; .kind == null) then " For read or write, the result is the same either way." else "" end)
               + " Do not suggest adding refused values. Use the sandbox-allow skill to find the cause and the narrowest scope before suggesting anything. The user adds allowances in their own terminal."
             else
               " Use the sandbox-allow skill to find the cause and judge whether to allow it."
             end)
        )
      }
    }
'

input=$(cat) || exit 0
detected=$(printf '%s' "$input" | jq -c "$DETECT_FILTER" 2>/dev/null) || exit 0
[ -n "$detected" ] || exit 0

checks='[]'
if [ -f "$ALLOW_SCRIPT" ] && [ "$HAS_LIB" = yes ]; then
    # The check is the same for read and write, so check with write when it is not known which one it is.
    targets=$(printf '%s' "$detected" | jq -c '.targets | map(. + {check: (.kind // "write")})' 2>/dev/null) || targets='[]'
    # If the check fails, do not show partial results. Return only the guidance.
    checks=$(sa_check_targets "$ALLOW_SCRIPT" "$targets") && [ -n "$checks" ] || checks='[]'
fi

jq -n -c --argjson detected "$detected" --argjson checks "$checks" --argjson max "${SA_MAX_CHECKS:-0}" \
    "${SA_JQ_MESSAGE_DEFS:-}"' {detected: $detected, checks: $checks} | '"$MESSAGE_FILTER" 2>/dev/null

exit 0
