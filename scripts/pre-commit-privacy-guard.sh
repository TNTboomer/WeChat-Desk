#!/bin/bash
# WeChat Desk pre-commit privacy & repository hygiene guard.
# Blocks staged files or added lines containing private identifiers, raw keys,
# database/archive binaries, or local-only agent collaboration docs.
set -euo pipefail

mode="${1:---staged}"

block() {
  echo "PRIVACY GUARD BLOCKED: $1" >&2
  exit 1
}

if [[ "$mode" == "--staged" ]]; then
  files=$(git diff --cached --name-only --diff-filter=ACMR)
  diff_content=$(git diff --cached --unified=0 --diff-filter=ACMR -- . ':!scripts/pre-commit-privacy-guard.sh')
else
  # Test mode: check a specific file path passed as $2
  files="$2"
  diff_content=$(cat "$2" 2>/dev/null || true)
fi

# 1. Forbidden filenames / extensions
while IFS= read -r f; do
  [[ -z "$f" ]] && continue
  base=$(basename "$f")
  case "$base" in
    AGENTS.md|CLAUDE.md|STATUS.md|DECISIONS.md|HANDOFF.md)
      block "local-only doc '$f' must never enter public Git" ;;
  esac
  case "$f" in
    *.db|*.db-wal|*.db-shm|*.sqlite|*.sqlite3|*.jsonl|*.ndjson|*.zip|*.dmg|dist/*|logs/*)
      block "forbidden data/binary artifact '$f'" ;;
  esac
done <<< "$files"

# 2. Content checks on added lines only (in --staged mode)
if [[ "$mode" == "--staged" ]]; then
  added=$(printf '%s\n' "$diff_content" | grep '^+' | grep -v '^+++' || true)
else
  added="$diff_content"
fi

# Block real local home directory paths or local hostnames
if printf '%s\n' "$added" | grep -iqE '/Users/[A-Za-z0-9._-]+|HanM\.local'; then
  block "personal identity or local home directory path detected"
fi

# Block wxid_ identifiers unless explicitly marked as synthetic corpus/test line
bad_wxid=$(printf '%s\n' "$added" | grep -E '\bwxid_[A-Za-z0-9_-]+' | grep -v 'privacy-allow-synthetic' || true)
if [[ -n "$bad_wxid" ]]; then
  block "possible wxid identifier detected (use synthetic marker only in GoldenCorpus/tests)"
fi

# Block raw 64-hex key literals (standalone 64 lowercase/uppercase hex chars)
bad_key=$(printf '%s\n' "$added" | grep -E '(^|[^A-Fa-f0-9])[A-Fa-f0-9]{64}([^A-Fa-f0-9]|$)' | grep -v 'privacy-allow-checksum' | grep -vE 'SHA-256|sha256|digest' || true)
if [[ -n "$bad_key" ]]; then
  block "possible 64-hex encryption key detected"
fi

echo "PRIVACY_GUARD_OK"
