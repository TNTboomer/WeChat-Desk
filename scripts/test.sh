#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p .build/cache
xcrun swiftc -module-cache-path "$PWD/.build/cache" Sources/Core/Client.swift Tests/ClientTests.swift -o .build/client-tests
.build/client-tests "$@"
xcrun swiftc -module-cache-path "$PWD/.build/cache" Sources/Core/MessageParser.swift Sources/Core/InsightsEngine.swift Tests/CoreTests.swift -o .build/core-tests
.build/core-tests
PYTHONPATH=scripts /usr/bin/python3 -B -m unittest discover -s Tests -v
if command -v node >/dev/null 2>&1; then
  node --test Tests/view.cjs
else
  echo "SKIP: node not found; skipped Tests/view.cjs"
fi
xcrun swiftc -module-cache-path "$PWD/.build/cache" Sources/Core/Backup.swift Tests/BackupTests.swift -o .build/backup-tests
.build/backup-tests
