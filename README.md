# Churchfront Screens

[![Build](https://github.com/Churchfront/churchfront-screens/actions/workflows/build.yml/badge.svg)](https://github.com/Churchfront/churchfront-screens/actions/workflows/build.yml)

A native Mac presentation app for churches: lyrics, scripture, sermon slides, media and announcements across every
screen in the room, the stage and the stream. It can be set up and run by talking to it through Claude.

Made by [Churchfront](https://churchfront.com).

## Download

The signed, notarized app is free with a Churchfront account: [churchfront.com/churchfront-screens](https://churchfront.com/churchfront-screens/).
It runs on Macs with Apple silicon (M1 or later), macOS 14 or later. Building from source is below.

## What it does

- **Services:** songs, sermons, scripture and announcements in a service order, with arrangements, chord charts and
  notes. The KJV Bible is built in.
- **Screens and looks:** any number of screens, each showing its own layers (media, slide, announcements, overlays,
  messages). A look decides what each screen shows, so the stream can get lower thirds while the room gets full
  screen lyrics. Canvases spread one picture across several LED walls.
- **Stage displays:** current and next slide, notes, clock and timers for the band and the pastor.
- **Outputs:** displays, Blackmagic DeckLink and UltraStudio devices (fill and key included), and NDI.
- **Show, Edit, Stream and Setup modes:** a simple panel of macros for volunteers on Sunday, a full editor during the
  week, a stream encoder, and one patch bay for video, audio, MIDI and network.
- **Following the band:** slides can follow a playback app, MIDI section markers, the guide track or the lead vocal.
- **Claude:** a connector lets Claude build a Sunday (songs, sermon slides from the pastor's notes, the service order,
  themes and graphics) and run the screens when asked. Every change can be undone.

## Requirements

- macOS 14 or later.
- To build: Xcode 26 or the matching Command Line Tools (Swift 6.2, macOS 26 SDK).
- Optional: Blackmagic Desktop Video for DeckLink output, and the NDI runtime from [ndi.video](https://ndi.video) (it comes with the free NDI SDK for Apple) for NDI. NDI® is a registered trademark of Vizrt NDI AB.

## Building

```sh
swift build                      # debug build, self-tests included
Tools/make_app.sh release        # makes "Release/Churchfront Screens.app"
```

Blackmagic DeckLink output needs Blackmagic's Desktop Video SDK headers, which are not included. See
[`Vendor/DeckLinkSDK/README.md`](Vendor/DeckLinkSDK/README.md). Without them the app builds and runs, and DeckLink
screens report that output is not built in. NDI is loaded at run time from the shared NDI runtime when it is installed ([ndi.video](https://ndi.video)).

When developing, point the app at a throwaway library so it never touches a real one:

```sh
CUESCREENS_LIBRARY=/tmp/screens-test "$(swift build --show-bin-path)/CueScreens"
```

Run the regression self-tests with `Tools/dev/run_selftests.sh`. See [CONTRIBUTING.md](CONTRIBUTING.md) for more.

## Connecting Claude

The connector (`cuescreens-mcp`) is a small local server that forwards Claude's requests to the running app on the
same Mac. It never talks to other computers.

- **Claude desktop:** `Tools/make_mcpb.sh` builds `Connector/CueScreens.mcpb`. Open it to install the extension.
- **Claude Code or another MCP client:** build it with `swift build -c release --product cuescreens-mcp` and add the
  binary as a stdio server named `churchfront-screens`.

Deleting, starting a stream, and anything that would make a macro or slide send to a new device or web address ask
the operator in the app first.

## Working beside other apps

All of these are off until the operator turns them on in Setup.

- **Bringing songs over:** imports a church's own files: ProPresenter 7 and 6 presentations and libraries, Keynote,
  plain text, SongSelect lyrics, ChordPro and OpenLyrics. Planning Center Services plans can be imported too.
- **MIDI note map:** notes on one channel select playlists and items, fire slides, clear layers and run macros, with
  the velocity as the number. The default numbers follow the layout in ProPresenter's published MIDI settings.
- **Presentation API:** answers the documented requests of ProPresenter's published network API on a port of its own,
  so playback and show apps built for that API can drive Churchfront Screens. It has no password, as that API has
  none: other computers reach it only when Setup > Network allows them.
- **Follow ProPresenter:** reads ProPresenter's live slide through its published API (read only) and shows the same
  slide here, for a stream or stage output beside ProPresenter.
- **Network control:** RossTalk, TCP, UDP, OSC and HTTP commands, and a web remote for phones.

## Project layout

| Folder | What |
|---|---|
| `Sources/CueScreens` | The app (SwiftUI and AppKit): Model, Engine, Render, Output, Control, Sync, Import, Assistant, UI. |
| `Sources/CueScreens/SelfTests` | Development self-tests, compiled into debug builds only. |
| `Sources/CueScreensMCP` | The Claude connector, a stdio MCP server that forwards to the app. |
| `Sources/NDIBridge` | NDI in and out, loaded at run time. |
| `Sources/DeckLinkBridge` | Blackmagic output, built when the SDK headers are present. |
| `Tools` | Build and packaging scripts, with developer helpers in `Tools/dev`. See [Tools/README.md](Tools/README.md). |

The module and executable are still named `CueScreens`, the app's working name during development.

## Contributing and security

Contributions are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately, as
described in [SECURITY.md](SECURITY.md). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

Apache 2.0. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE). ProPresenter is a registered trademark of Renewed Vision,
LLC; Churchfront Screens is an independent project and is not affiliated with Renewed Vision. Other product names
are trademarks of their owners and are used only to describe compatibility.
