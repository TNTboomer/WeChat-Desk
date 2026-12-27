#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache
xcrun swiftc -module-cache-path "$PWD/.build/cache" Sources/Client.swift Tests/ClientTests.swift -o .build/client-tests
.build/client-tests "$@"
PYTHONPATH=scripts /usr/bin/python3 -B -m unittest discover -s Tests
node --test Tests/view.cjs
xcrun swiftc -module-cache-path "$PWD/.build/cache" Sources/Backup.swift Tests/BackupTests.swift -o .build/backup-tests
.build/backup-tests
