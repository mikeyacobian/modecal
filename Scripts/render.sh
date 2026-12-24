#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/ModuleCache screenshots
swiftc -module-cache-path build/ModuleCache -target arm64-apple-macosx14.0 \
  Shared/CalendarModel.swift Shared/WeatherModel.swift Shared/TimelineView.swift Scripts/RenderFallback.swift \
  -o build/RenderFallback
build/RenderFallback screenshots
