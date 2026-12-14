#!/usr/bin/env bash
# Shared helpers for the Stop test gate's "did this session touch the repo" check.
#
# Sourced, never executed. session-context.sh records a fingerprint of the
# working tree when a session starts; stop-tests-must-pass.sh compares against
# it and skips the test run when nothing changed. A content fingerprint, not a
# transcript scan, because Bash can edit files without an Edit/Write call.

# Print one hash covering HEAD, tracked changes and untracked files (ignored
# files excluded). Prints nothing outside a git work tree.
tree_fingerprint() {
    local dir=$1
    git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
    {
        git -C "$dir" rev-parse HEAD 2>/dev/null
        git -C "$dir" diff HEAD --binary 2>/dev/null
        git -C "$dir" ls-files -o --exclude-standard -z 2>/dev/null |
            (cd "$dir" && xargs -0 -r sha1sum 2>/dev/null)
    } | sha1sum | cut -d' ' -f1
}

# Where a session's start fingerprint lives. Keyed on session and directory, so
# a session that changes cwd does not compare against the wrong repo.
tree_fingerprint_file() {
    local session=$1 dir=$2 key
    key=$(printf '%s\n%s' "$session" "$dir" | sha1sum | cut -d' ' -f1)
    printf '/tmp/claude-stop-gate-%s/%s\n' "$(id -u)" "$key"
}
