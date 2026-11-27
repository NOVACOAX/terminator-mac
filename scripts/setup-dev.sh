#!/bin/bash
# One-time developer setup: turns on the repo's git hooks (the pre-push hook builds before main is pushed).
set -euo pipefail
cd "$(dirname "$0")/.."
git config core.hooksPath scripts/git-hooks
chmod +x scripts/git-hooks/*
echo "Git hooks enabled (core.hooksPath = scripts/git-hooks)."
echo
echo "Optional: to keep macOS permissions (notifications, etc.) across local rebuilds, sign your dev builds"
echo "with your own certificate by exporting this before running scripts/build-app.sh:"
echo "  export TERMINATOR_SIGN_IDENTITY=\"Apple Development: Your Name (TEAMID)\""
echo "(list yours with: security find-identity -v -p codesigning). Releases are always ad-hoc signed."
