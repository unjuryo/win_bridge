#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
for file in scripts/*.sh; do bash -n "$file"; done
swiftc -module-cache-path .build/cache Sources/Core.swift Sources/RendererLease.swift Sources/FrameHUD.swift Sources/Refresh.swift Tests/Suite.swift -o .build/tests
.build/tests
swiftc -module-cache-path .build/cache Sources/Core.swift Sources/RendererLease.swift Tests/RendererLeaseTests.swift -o .build/renderer-tests
.build/renderer-tests
swiftc -module-cache-path .build/cache Sources/StreamDiagnostics.swift Tests/StreamDiagnosticsTests.swift -o .build/stream-tests
.build/stream-tests
swiftc -module-cache-path .build/cache Sources/{Core,RendererLease,Refresh,StreamDiagnostics,SessionLog}.swift Tests/LogTests.swift -o .build/log-tests
.build/log-tests
if command -v pwsh >/dev/null; then pwsh -NoProfile -File Tests/Power.ps1
elif [[ -x .research/ps/pwsh ]]; then .research/ps/pwsh -NoProfile -File Tests/Power.ps1
else echo 'PowerShell tests skipped (pwsh absent)'; fi
if command -v python3 >/dev/null && python3 -c 'import sys; sys.exit(sys.version_info < (3,10))'; then
  python3 -B Tests/MeterTests.py
else echo 'FrameHUD tests skipped (Python 3.10+ absent)'; fi
