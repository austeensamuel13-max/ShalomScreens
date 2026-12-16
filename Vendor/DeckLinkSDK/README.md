# Blackmagic DeckLink SDK

CueScreens sends screens to Blackmagic DeckLink and UltraStudio devices
through the Desktop Video SDK. The SDK is not included here, because
Blackmagic asks each developer to download it after filling in a short form.
Without it the app still builds and runs; DeckLink screens simply report that
DeckLink output is not built in.

## Adding the SDK

1. Go to Blackmagic Design's developer page
   (https://www.blackmagicdesign.com/developer/) and download the
   **Desktop Video SDK** (the "Blackmagic Desktop Video SDK" for macOS).
2. Unzip it. Copy everything in its `Mac/include/` folder into this
   folder's `include/` folder, so that this file exists:
   `Vendor/DeckLinkSDK/include/DeckLinkAPI.h`
   (`DeckLinkAPIDispatch.cpp` must be copied too; the bridge compiles it.)
3. Install the **Desktop Video** drivers from Blackmagic's support page
   (https://www.blackmagicdesign.com/support/), then restart the Mac if the
   installer asks. Approve the system extension in System Settings, Privacy
   and Security, if macOS asks.
4. Rebuild:

   ```
   swift build
   ```

   The bridge in `Sources/DeckLinkBridge` checks for `DeckLinkAPI.h` and
   compiles the real driver when it is there.

## Checking it worked

In the app's screen settings, the DeckLink section lists each device by name
and says whether it can do fill and key. If it says DeckLink output is not
built in, the headers were not found: check the path in step 2. If it says
the driver is not installed, repeat step 3.
