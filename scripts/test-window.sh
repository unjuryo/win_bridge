#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -D WINDOW_TESTS -module-cache-path .build/cache Sources/*.swift Tests/Window.swift -o .build/window-tests
.build/window-tests "$@"
