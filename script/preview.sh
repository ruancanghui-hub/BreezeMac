#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source script/environment.sh
swift build --disable-sandbox --target BreezeCore
swiftc -D BREEZE_PREVIEW -whole-module-optimization -Onone -parse-as-library -I .build/debug/Modules .build/debug/BreezeCore.build/*.swift.o $(find Sources/BreezeMac -name '*.swift' ! -name BreezeMacApp.swift) script/RenderPreview.swift -o .build/previewer
.build/previewer "$@"
