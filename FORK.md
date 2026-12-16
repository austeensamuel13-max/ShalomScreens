# Shalom Screens — fork notes

Shalom Screens is IPC Shalom Dallas's fork of
[Churchfront Screens](https://github.com/Churchfront/churchfront-screens)
(Apache License 2.0; see LICENSE and NOTICE, kept in every copy), based on
upstream commit `6d243c2` (v0.2.0). It is not affiliated with or endorsed by
Churchfront, and the Churchfront name and logo are not used as its brand.

## What changed

- **Merlin alongside Claude.** Claude keeps working exactly as upstream
  (the local `cuescreens-mcp` connector). Added: a Merlin bridge
  (`Sources/CueScreens/Assistant/MerlinBridge.swift`) so Merlin (Muse),
  running on another computer over Tailscale, can use the same assistant
  tools. Off by default; Setup > Network > Merlin (port 57135). Remote
  peers need "Accept control from other computers" on, their address
  listed in Allowed addresses (a blank list refuses Merlin, unlike the
  other services), and a pairing token generated on the Mac and kept in
  the Keychain. Confirmation alerts name the asker ("Claude is asking" /
  "Merlin is asking").
- **Display name.** The app shows as "Shalom Screens" (Info.plist display
  name, window titles, `Tools/make_app.sh` output) with the IPC Shalom
  dove icon.
- **Setup UI** for Merlin pairing, in the upstream style. v2 adds
  **Add to Merlin**, one-click pairing like Add to Claude: the button
  turns on remote control and the bridge and opens a five-minute window;
  a pair request from a Tailscale-range or loopback peer alerts the
  operator to Accept or Decline, naming the peer address. Accept rotates
  the token, appends the peer to Allowed addresses (existing entries
  kept), and returns the token on that connection. Outside the window,
  pair requests are refused. Manual token copy/regenerate and allowlist
  editing remain as the fallback.

## What deliberately did not change

- **Colors and theme.** Upstream's look is kept exactly, including the
  `#CAE7F9` accent in `Sources/CueScreens/UI/Style.swift`.
- **Claude.** The connector, its instructions, and the in-app Claude key
  flow are upstream's; the only touch is `Connector.confirm` gaining an
  asker name that defaults to "Claude".
- **DeckLink.** No Blackmagic SDK headers are added; displays and NDI are
  the outputs this fork uses. DeckLink output still needs the SDK added
  by hand (see Vendor/DeckLinkSDK/README.md).
- **Identity plumbing (compatibility first).** The bundle ID
  (`com.churchfront.cuescreens`), the CueScreens module/executable name,
  the library and Application Support paths, and the `cuescreens-mcp`
  connector name are unchanged, so the existing library and the Claude
  connector keep working without migration. Tradeoff: macOS and Claude
  still see the old identifiers underneath the new display name.
- **Malayalam Bible** is not in v1; the built-in KJV is upstream's.

## Keeping up with upstream

Changes are kept small and separable on the `shalom-screens` branch so
upstream updates can be merged. A self-built fork does not get
Churchfront's signed auto-updates; merging and rebuilding is on us.
