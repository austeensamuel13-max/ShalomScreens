# Tools

| Script | What it does |
|---|---|
| `make_app.sh [debug\|release]` | Builds `Release/Churchfront Screens.app` (ad hoc signed). |
| `build_release.sh` | Builds, signs and notarizes a release, and packages the Claude connector. |
| `make_mcpb.sh` | Packages the Claude connector (`cuescreens-mcp`) as an `.mcpb` bundle. |
| `release.entitlements` | Entitlements for the signed release. |
| `make_icons.swift` | Draws the app icon (`Resources/AppIcon.icns`, `Design/Icon/app-icon-1024.png`). |
| `make_logo.swift` | Draws the Screens mark in each brand colour (`Design/Logo`). |
| `make_motion.swift` | Renders generic, seamlessly looping motion backgrounds for testing and demos. |

## dev

Helpers for working on the app. None of them is part of a build.

| Script | What it does |
|---|---|
| `bridge.py` | Calls a connector tool in the running app through its local bridge. |
| `playback_sim.py` | A stand-in playback app that drives the app through Churchfront Sync. |
| `pco_mock.py` | A stand-in Planning Center Services API for testing the import. |
| `midi_sections_test.swift` | Headless test for MIDI section markers and MIDI clock. |
| `lightkey_osc_test.swift` | Headless test for Lightkey cues sent over OSC. |
| `run_selftests.sh [SUITE ...]` | Runs the debug build's self-tests on a throwaway library (default `BUGFIX`) and prints what failed. |
