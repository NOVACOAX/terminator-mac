#!/bin/bash
# Builds the release zip and publishes a GitHub release for v$(cat VERSION).
#   scripts/release.sh [--dry-run | --replace]
# Needs a clean working tree on `main` and a logged-in `gh` (in CI, GH_TOKEN). Normally run by
# .github/workflows/release.yml. Does nothing if the release already exists, unless --replace.
# --dry-run builds the zip but prints the `gh release create` command instead of running it.
# --replace rebuilds the zip and replaces the assets of an existing release (the tag is not moved).
set -euo pipefail
cd "$(dirname "$0")/.."

dry=0
replace=0
case "${1:-}" in
    --dry-run) dry=1 ;;
    --replace) replace=1 ;;
    "") ;;
    *) echo "release: unknown option '$1'" >&2; exit 2 ;;
esac

version="$(tr -d '[:space:]' < VERSION)"
tag="v$version"

branch="$(git rev-parse --abbrev-ref HEAD)"
if [ "$branch" != "main" ]; then
    echo "release: must be on main (on '$branch')" >&2
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo "release: working tree is not clean" >&2
    exit 1
fi

# Already released? Distinguish "no such release" from a failed lookup.
exists=0
if view_out="$(gh release view "$tag" 2>&1)"; then
    if [ "$replace" -eq 0 ]; then
        echo "release: $tag already released"
        exit 0
    fi
    exists=1
elif ! printf '%s' "$view_out" | grep -qi "not found"; then
    if [ "$dry" -eq 1 ]; then
        echo "release: (dry run) could not look up $tag on GitHub, assuming it is unreleased: $view_out"
    else
        echo "release: could not check whether $tag exists: $view_out" >&2
        exit 1
    fi
fi

notes="build/release-notes-$version.md"
mkdir -p build
awk -v v="$version" '
    /^## / { if (on) exit; on = ($2 == v) ; next }
    on { print }
' CHANGELOG.md | sed -e '/./,$!d' > "$notes"
if [ ! -s "$notes" ]; then
    echo "release: CHANGELOG.md has no '## $version' section" >&2
    exit 1
fi

scripts/build-app.sh --release

zip="build/Terminator-$version.zip"
rm -f "$zip" "$zip.sha256"
ditto -c -k --keepParent build/Terminator.app "$zip"
(cd build && shasum -a 256 "Terminator-$version.zip" > "Terminator-$version.zip.sha256")
bytes="$(stat -f %z "$zip")"
echo "release: $zip is $((bytes / 1024)) KB"
if [ "$bytes" -gt $((10 * 1024 * 1024)) ]; then
    echo "release: zip is larger than 10 MB" >&2
    exit 1
fi

if [ "$exists" -eq 1 ]; then
    gh release upload "$tag" "$zip" "$zip.sha256" --clobber
    echo "release: replaced the assets of $tag"
    exit 0
fi
if [ "$replace" -eq 1 ]; then
    echo "release: --replace given but $tag does not exist yet; publishing it"
fi

head_sha="$(git rev-parse HEAD)"
# The release tag must point at a commit GitHub has: wait for the push of main to land.
waited=0
while true; do
    remote_sha="$(git ls-remote origin refs/heads/main | cut -f1)"
    [ "$remote_sha" = "$head_sha" ] && break
    if [ "$dry" -eq 1 ]; then
        echo "release: (dry run) origin/main is not at HEAD yet; a real run would wait for it"
        break
    fi
    if [ "$waited" -ge 300 ]; then
        echo "release: gave up waiting for origin/main to reach $head_sha" >&2
        exit 1
    fi
    sleep 5
    waited=$((waited + 5))
done

cmd=(gh release create "$tag" "$zip" "$zip.sha256" --target "$head_sha" --title "Terminator $version" --notes-file "$notes")
if [ "$dry" -eq 1 ]; then
    printf 'release: (dry run) would run:'
    printf ' %q' "${cmd[@]}"
    printf '\n'
    exit 0
fi
"${cmd[@]}"
echo "release: published $tag"
