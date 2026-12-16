#pragma once
// A small C interface to Blackmagic DeckLink output, usable from Swift.
//
// When the Desktop Video SDK headers are present in Vendor/DeckLinkSDK/include
// the bridge drives real hardware. Without them it compiles a stub where
// dlb_available() returns 0 and every open fails with an explanation.
//
// Threading: every function may be called from any thread. Calls on one
// handle should come from one thread at a time (the Swift side uses one
// serial queue per output); the bridge also locks internally.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dlb_output *dlb_handle;

/// 1 when the bridge was built against the SDK and the Desktop Video
/// driver is installed (the DeckLink iterator can be created), otherwise 0.
int dlb_available(void);

/// 1 when the bridge was compiled against the SDK headers, 0 for the stub.
int dlb_built_with_sdk(void);

/// Number of DeckLink devices that can output video.
int dlb_device_count(void);

/// Writes the device's display name, NUL terminated, into `buf`.
/// Returns 1 on success, 0 when the index is out of range.
int dlb_device_name(int index, char *buf, int bufLen);

/// 1 when the device can do external keying (fill on one connector,
/// key on the other), otherwise 0.
int dlb_supports_keying(int index);

/// Resolution and frame rate of a mode string, without opening anything.
/// Mode strings: "1080p2398", "1080p24", "1080p25", "1080p2997", "1080p30",
/// "1080p50", "1080p5994", "1080p60", "1080i50", "1080i5994", "1080i60",
/// "720p50", "720p5994", "720p60", "2160p2398", "2160p24", "2160p25",
/// "2160p2997", "2160p30", "2160p50", "2160p5994", "2160p60".
/// Returns 1 when the mode is known. `outFrameRate` is frames per second
/// (29.97 for 1080i5994: one frame is two fields).
int dlb_mode_info(const char *mode, int *outWidth, int *outHeight, double *outFrameRate);

/// Opens output on a device in a mode. `keyer` 1 turns on external keying.
/// On success returns a handle and sets the frame size; on failure returns
/// NULL and dlb_last_error explains.
dlb_handle dlb_open(int device, const char *mode, int keyer, int *outWidth, int *outHeight);

/// Displays one frame now. `bytes` is BGRA, 8 bits a channel, at the size
/// dlb_open returned, `rowBytes` apart. When keying, alpha is the key and
/// the color should be premultiplied. Returns 1 on success.
int dlb_display_bgra(dlb_handle handle, const void *bytes, int rowBytes);

/// Fill and key on two outputs (two sub-devices of a Duo 2 or Quad 2, or two
/// cards on one reference), for a device whose profile has no hardware
/// keyer. `bytes` is premultiplied BGRA: `fill` gets the color, `key` gets
/// the alpha as greyscale. Both frames are written before either is shown,
/// so they leave together. Both handles must be open in the same mode.
/// Returns 1 when both were shown.
int dlb_display_fill_key(dlb_handle fill, dlb_handle key, const void *bytes, int rowBytes);

/// 1 when the device's active profile can't key but another of its profiles
/// can (a Duo 2 or Quad 2 in its default profile). Writes that profile's
/// name ("two sub-devices, full duplex") into `buf`.
int dlb_keying_profile(int index, char *buf, int bufLen);

/// Makes that keying profile active, for this device and its peers. The
/// device list changes (sub-devices merge), so re-read it afterwards.
/// Returns 1 when the driver accepted the change.
int dlb_activate_keying_profile(int index);

/// Stops output and releases the device. NULL is ignored.
void dlb_close(dlb_handle handle);

/// The most recent error, NUL terminated, into `buf`. Empty when none.
void dlb_last_error(char *buf, int bufLen);

#ifdef __cplusplus
}
#endif
