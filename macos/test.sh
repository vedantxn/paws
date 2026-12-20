#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -swift-version 6 -D REPLAY -parse-as-library Sources/Paws/{Intent,Workers,Chrome,SafariMail,Desktop,DesktopController,UniversalAgent,DesktopIntent,Office,WhatsApp,Session,Audio,LivePanel}.swift Tests/Scenarios.swift Tests/PawsTests/*.swift -o .build/replay
.build/replay
