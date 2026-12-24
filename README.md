# ModeCal

ModeCal is an Apple Watch and iPhone app that shows the day as a left-to-right timeline on the watch face and in a widget.

## What it does

- Shows today's calendar events as a horizontal timeline you can scroll through.
- Switches which calendars are shown based on the active Focus mode, for example Work or Family, and lets you pick a mode by hand.
- Lets you choose which calendars belong to each mode from the iPhone app.
- Shows hourly weather along the timeline, using WeatherKit with an Open-Meteo fallback.
- Keeps calendar data on the device. It reads calendars through EventKit and never creates or changes events.

## Project layout

- `ModeCal/`: the Apple Watch app
- `ModeCalWidget/`: the watch widget
- `ModeCalPhone/`: the iPhone companion app for modes, calendars and settings
- `ModeCalPhoneUITests/`: UI tests for the iPhone app
- `Shared/`: code shared by the watch, widget and phone
- `Tests/`: logic and layout tests run by `Scripts/test.sh`
- `Config/`: Info.plist and entitlements files
- `Assets/`: the app icon and icon variants
- `Scripts/`: build, test and icon scripts

## Build

1. Open `ModeCal.xcodeproj` in Xcode.
2. Select your own development team under Signing & Capabilities for each target. The project does not set a team.
3. ModeCal uses an App Group (`group.com.mikeyacobian.modecal.codex`) and the WeatherKit capability. If you build with your own team, register matching identifiers or change the bundle IDs and App Group to your own.
4. Build the `ModeCal` scheme for a watchOS simulator or the `ModeCalPhone` scheme for an iOS simulator. `Scripts/build.sh` builds both for the simulator.

Run the logic and layout tests with `Scripts/test.sh`. The simulator layout scripts in `Scripts/` read simulator IDs from the `MODECAL_SIM_49MM`, `MODECAL_SIM_42MM` and `MODECAL_SIM_46MM` environment variables.

The sample calendars and events in demo mode are made up.
