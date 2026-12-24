#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
# Ad hoc simulator signing preserves App Group registration without selecting a team.
xcodebuild -project ModeCal.xcodeproj -scheme ModeCal -configuration Debug \
  -sdk watchsimulator -destination 'generic/platform=watchOS Simulator' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- COPY_PHASE_STRIP=NO \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' build
xcodebuild -project ModeCal.xcodeproj -scheme ModeCalPhone -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- COPY_PHASE_STRIP=NO \
  OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' build
