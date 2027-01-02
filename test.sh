#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"; mkdir -p .build
swiftc -swift-version 5 -o .build/slate-tests Sources/Core.swift Sources/Ingest.swift Sources/Safety.swift Sources/CaptureOne.swift Sources/Resolve.swift Tests/main.swift && .build/slate-tests
