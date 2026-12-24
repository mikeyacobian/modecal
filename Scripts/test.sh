#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/ModuleCache
swiftc -module-cache-path build/ModuleCache Shared/ModeInteraction.swift Tests/ModeInteractionTests.swift -o build/ModeInteractionTests
build/ModeInteractionTests
swiftc -module-cache-path build/ModuleCache Shared/CalendarModel.swift Shared/Agenda.swift Shared/CalendarStore.swift Shared/FocusSyncPayload.swift Shared/Settings.swift Shared/WeatherModel.swift Shared/WeatherService.swift Tests/CalendarLogicTests.swift -o build/CalendarLogicTests
build/CalendarLogicTests
swiftc -module-cache-path build/ModuleCache Shared/CalendarModel.swift Shared/Agenda.swift Shared/CalendarStore.swift Shared/FocusSyncPayload.swift Shared/Settings.swift Shared/WeatherModel.swift Shared/WeatherService.swift Shared/TimelineView.swift Tests/WatchLayoutTests.swift -o build/WatchLayoutTests
build/WatchLayoutTests
