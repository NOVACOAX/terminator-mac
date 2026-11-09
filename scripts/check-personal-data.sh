#!/bin/bash
# Fails if tracked or staged files contain machine- or person-specific strings.
# The patterns live in the git-ignored file .personal-patterns at the repo root
# (one extended regex per line; blank, whitespace-only and '#' lines are skipped),
# so they are never committed themselves.
# Exit status: 0 clean (or no patterns file), 1 match found, 2 error (e.g. invalid regex).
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
    [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    args+=(-e "$line")
done < "$patterns"
if [ "${#args[@]}" -eq 0 ]; then
    echo "check-personal-data: .personal-patterns has no patterns, nothing to check" >&2
    exit 0
fi

found=0
all=""
# Tracked files (working-tree content), then the staged versions.
# git grep: 0 = matches, 1 = no match, anything else = error (stderr passes through).
for mode in "" "--cached"; do
    out="$(git grep -nIiE $mode "${args[@]}" -- . ':(exclude).personal-patterns')"
    rc=$?
    if [ "$rc" -eq 0 ]; then
        all+="$out"$'\n'
        found=1
    elif [ "$rc" -ne 1 ]; then
        echo "check-personal-data: git grep failed (status $rc); check .personal-patterns" >&2
        exit 2
    fi
done
[ "$found" -eq 1 ] && printf '%s\n' "$all" | sed '/^$/d' | sort -u
exit "$found"
