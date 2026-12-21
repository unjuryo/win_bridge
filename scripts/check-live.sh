#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -module-cache-path .build/cache Sources/Core.swift Sources/RendererLease.swift Tests/LiveStatus.swift -o .build/status
cp windows/Power.ps1 .build/
.build/status
