#!/bin/bash
# Fails (exit 1) if tracked or staged files contain machine- or person-specific strings.
# The patterns live in the git-ignored file .personal-patterns at the repo root
# (one extended regex per line), so they are never committed themselves.
set -u
root="$(git rev-parse --show-toplevel)" || exit 2
cd "$root" || exit 2
patterns="$root/.personal-patterns"
if [ ! -f "$patterns" ]; then
    echo "check-personal-data: .personal-patterns not found, nothing to check" >&2
    exit 0
fi
args=()
while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    args+=(-e "$line")
done < "$patterns"
if [ "${#args[@]}" -eq 0 ]; then
    echo "check-personal-data: .personal-patterns is empty, nothing to check" >&2
    exit 0
fi
# Tracked files (working-tree content) plus anything staged but not yet committed.
status=0
out="$(git grep -nIiE "${args[@]}" -- . ':(exclude).personal-patterns' 2>/dev/null)"
cached="$(git grep -nIiE --cached "${args[@]}" -- . ':(exclude).personal-patterns' 2>/dev/null)"
if [ -n "$out$cached" ]; then
    printf '%s\n' "$out" "$cached" | sed '/^$/d' | sort -u
    status=1
fi
exit "$status"
