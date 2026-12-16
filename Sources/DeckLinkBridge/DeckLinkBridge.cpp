// Blackmagic DeckLink output behind a plain C interface (see DeckLinkBridge.h).
//
// Built against the Desktop Video SDK when its headers are in
// Vendor/DeckLinkSDK/include (the package adds that search path). Without
// them this file compiles a stub: dlb_available() returns 0 and every open
// fails with a message saying how to add the SDK.

#include "DeckLinkBridge.h"

#include <cstdint>
#include <cstring>
#include <cstdio>
#include <mutex>
#include <string>

// MARK: - Shared: errors and the mode table

namespace {

std::mutex gErrorLock;
std::string gError;

void setError(const std::string &s) {
    std::lock_guard<std::mutex> g(gErrorLock);
    gError = s;
}

void copyOut(const std::string &s, char *buf, int bufLen) {
    if (!buf || bufLen <= 0) return;
    size_t n = s.size() < (size_t)(bufLen - 1) ? s.size() : (size_t)(bufLen - 1);
    std::memcpy(buf, s.data(), n);
    buf[n] = 0;
}

struct ModeInfo {
    const char *name;
    int width, height;
    double fps;         // frames per second; an interlaced frame is two fields
};

const ModeInfo kModes[] = {
    {"1080p2398", 1920, 1080, 24000.0 / 1001.0},
    {"1080p24", 1920, 1080, 24.0},
    {"1080p25", 1920, 1080, 25.0},
    {"1080p2997", 1920, 1080, 30000.0 / 1001.0},
    {"1080p30", 1920, 1080, 30.0},
    {"1080p50", 1920, 1080, 50.0},
    {"1080p5994", 1920, 1080, 60000.0 / 1001.0},
    {"1080p60", 1920, 1080, 60.0},
    {"1080i50", 1920, 1080, 25.0},
    {"1080i5994", 1920, 1080, 30000.0 / 1001.0},
    {"1080i60", 1920, 1080, 30.0},
    {"720p50", 1280, 720, 50.0},
    {"720p5994", 1280, 720, 60000.0 / 1001.0},
    {"720p60", 1280, 720, 60.0},
    {"2160p2398", 3840, 2160, 24000.0 / 1001.0},
    {"2160p24", 3840, 2160, 24.0},
    {"2160p25", 3840, 2160, 25.0},
    {"2160p2997", 3840, 2160, 30000.0 / 1001.0},
    {"2160p30", 3840, 2160, 30.0},
    {"2160p50", 3840, 2160, 50.0},
    {"2160p5994", 3840, 2160, 60000.0 / 1001.0},
    {"2160p60", 3840, 2160, 60.0},
};

const ModeInfo *findMode(const char *mode) {
    if (!mode) return nullptr;
    for (const ModeInfo &m : kModes)
        if (std::strcmp(m.name, mode) == 0) return &m;
    return nullptr;
}

} // namespace

extern "C" int dlb_mode_info(const char *mode, int *outWidth, int *outHeight, double *outFrameRate) {
    const ModeInfo *m = findMode(mode);
    if (!m) return 0;
    if (outWidth) *outWidth = m->width;
    if (outHeight) *outHeight = m->height;
    if (outFrameRate) *outFrameRate = m->fps;
    return 1;
}

extern "C" void dlb_last_error(char *buf, int bufLen) {
    std::lock_guard<std::mutex> g(gErrorLock);
    copyOut(gError, buf, bufLen);
}

#if __has_include("DeckLinkAPI.h")

// MARK: - Real implementation against the Desktop Video SDK

#include "DeckLinkAPI.h"
#include "DeckLinkAPIVersion.h"
#include "DeckLinkAPIDispatch.cpp"
#include <CoreFoundation/CoreFoundation.h>

#if defined(BLACKMAGIC_DECKLINK_API_VERSION) && BLACKMAGIC_DECKLINK_API_VERSION >= 0x0e030000
#define DLB_VIDEO_BUFFER 1      // SDK 14.3 and later: bytes through IDeckLinkVideoBuffer
#else
#define DLB_VIDEO_BUFFER 0
#endif

#if defined(BLACKMAGIC_DECKLINK_API_VERSION) && BLACKMAGIC_DECKLINK_API_VERSION < 0x0b000000
#define DLB_ATTRIBUTES_IID IID_IDeckLinkAttributes
typedef IDeckLinkAttributes DLBAttributes;
#else
#define DLB_ATTRIBUTES_IID IID_IDeckLinkProfileAttributes
typedef IDeckLinkProfileAttributes DLBAttributes;
#endif

namespace {

/// Releases a COM pointer and clears it.
template <typename T> void release(T *&p) {
    if (p) { p->Release(); p = nullptr; }
}

bool displayMode(const char *mode, BMDDisplayMode *out) {
    struct Pair { const char *name; BMDDisplayMode mode; };
    static const Pair pairs[] = {
        {"1080p2398", bmdModeHD1080p2398}, {"1080p24", bmdModeHD1080p24},
        {"1080p25", bmdModeHD1080p25}, {"1080p2997", bmdModeHD1080p2997},
        {"1080p30", bmdModeHD1080p30}, {"1080p50", bmdModeHD1080p50},
        {"1080p5994", bmdModeHD1080p5994}, {"1080p60", bmdModeHD1080p6000},
        {"1080i50", bmdModeHD1080i50}, {"1080i5994", bmdModeHD1080i5994},
        {"1080i60", bmdModeHD1080i6000},
        {"720p50", bmdModeHD720p50}, {"720p5994", bmdModeHD720p5994}, {"720p60", bmdModeHD720p60},
        {"2160p2398", bmdMode4K2160p2398}, {"2160p24", bmdMode4K2160p24},
        {"2160p25", bmdMode4K2160p25}, {"2160p2997", bmdMode4K2160p2997},
        {"2160p30", bmdMode4K2160p30}, {"2160p50", bmdMode4K2160p50},
        {"2160p5994", bmdMode4K2160p5994}, {"2160p60", bmdMode4K2160p60},
    };
    for (const Pair &p : pairs)
        if (std::strcmp(p.name, mode) == 0) { *out = p.mode; return true; }
    return false;
}

std::string hex(HRESULT r) {
    char b[16];
    std::snprintf(b, sizeof b, "0x%08x", (unsigned)r);
    return b;
}

/// The output-capable device at `index` (counting only devices with an
/// IDeckLinkOutput). The caller owns one reference to each returned pointer.
bool deviceAt(int index, IDeckLink **outDevice, IDeckLinkOutput **outOutput) {
    *outDevice = nullptr;
    if (outOutput) *outOutput = nullptr;
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) { setError("The Blackmagic Desktop Video driver is not installed."); return false; }
    IDeckLink *dl = nullptr;
    int n = 0;
    bool found = false;
    while (it->Next(&dl) == S_OK) {
        IDeckLinkOutput *out = nullptr;
        if (dl->QueryInterface(IID_IDeckLinkOutput, (void **)&out) == S_OK && out) {
            if (n == index) {
                *outDevice = dl;                    // keep the reference Next gave us
                if (outOutput) *outOutput = out; else out->Release();
                found = true;
                break;
            }
            n++;
            out->Release();
        }
        dl->Release();
        dl = nullptr;
    }
    it->Release();
    if (!found) setError("DeckLink device " + std::to_string(index + 1) + " was not found.");
    return found;
}

/// Writes `bytes` into `frame`, row by row (row strides may differ).
bool fillFrame(IDeckLinkMutableVideoFrame *frame, const void *bytes, int srcRowBytes, int height) {
    void *dst = nullptr;
    int dstRowBytes = (int)frame->GetRowBytes();
#if DLB_VIDEO_BUFFER
    IDeckLinkVideoBuffer *buf = nullptr;
    if (frame->QueryInterface(IID_IDeckLinkVideoBuffer, (void **)&buf) != S_OK || !buf) {
        setError("The frame has no IDeckLinkVideoBuffer.");
        return false;
    }
    if (buf->StartAccess(bmdBufferAccessWrite) != S_OK) {
        buf->Release();
        setError("StartAccess on the frame buffer failed.");
        return false;
    }
    if (buf->GetBytes(&dst) != S_OK || !dst) {
        buf->EndAccess(bmdBufferAccessWrite);
        buf->Release();
        setError("GetBytes on the frame buffer failed.");
        return false;
    }
#else
    if (frame->GetBytes(&dst) != S_OK || !dst) {
        setError("GetBytes on the frame failed.");
        return false;
    }
#endif
    int copy = srcRowBytes < dstRowBytes ? srcRowBytes : dstRowBytes;
    for (int y = 0; y < height; y++) {
        uint8_t *d = (uint8_t *)dst + (size_t)y * dstRowBytes;
        if (bytes) std::memcpy(d, (const uint8_t *)bytes + (size_t)y * srcRowBytes, copy);
        else std::memset(d, 0, dstRowBytes);
    }
#if DLB_VIDEO_BUFFER
    buf->EndAccess(bmdBufferAccessWrite);
    buf->Release();
#endif
    return true;
}

} // namespace

struct dlb_output {
    std::mutex lock;
    IDeckLink *device = nullptr;
    IDeckLinkOutput *output = nullptr;
    IDeckLinkKeyer *keyer = nullptr;
    IDeckLinkMutableVideoFrame *frames[2] = {nullptr, nullptr};
    int next = 0;
    int width = 0, height = 0;
    bool enabled = false;

    ~dlb_output() {
        if (output && enabled) output->DisableVideoOutput();
        if (keyer) keyer->Disable();
        release(frames[0]);
        release(frames[1]);
        release(keyer);
        release(output);
        release(device);
    }
};

extern "C" int dlb_built_with_sdk(void) { return 1; }

extern "C" int dlb_available(void) {
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) return 0;
    it->Release();
    return 1;
}

extern "C" int dlb_device_count(void) {
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) return 0;
    int n = 0;
    IDeckLink *dl = nullptr;
    while (it->Next(&dl) == S_OK) {
        IDeckLinkOutput *out = nullptr;
        if (dl->QueryInterface(IID_IDeckLinkOutput, (void **)&out) == S_OK && out) {
            n++;
            out->Release();
        }
        dl->Release();
        dl = nullptr;
    }
    it->Release();
    return n;
}

extern "C" int dlb_device_name(int index, char *buf, int bufLen) {
    IDeckLink *dl = nullptr;
    if (!deviceAt(index, &dl, nullptr)) return 0;
    CFStringRef name = nullptr;
    bool ok = dl->GetDisplayName(&name) == S_OK && name;
    if (!ok) { name = nullptr; ok = dl->GetModelName(&name) == S_OK && name; }
    if (ok) {
        if (!CFStringGetCString(name, buf, bufLen, kCFStringEncodingUTF8)) copyOut("DeckLink", buf, bufLen);
        CFRelease(name);
    } else {
        copyOut("DeckLink " + std::to_string(index + 1), buf, bufLen);
    }
    dl->Release();
    return 1;
}

extern "C" int dlb_supports_keying(int index) {
    IDeckLink *dl = nullptr;
    if (!deviceAt(index, &dl, nullptr)) return 0;
    DLBAttributes *attrs = nullptr;
    bool external = false;
    if (dl->QueryInterface(DLB_ATTRIBUTES_IID, (void **)&attrs) == S_OK && attrs) {
        if (attrs->GetFlag(BMDDeckLinkSupportsExternalKeying, &external) != S_OK) external = false;
        attrs->Release();
    }
    dl->Release();
    return external ? 1 : 0;
}

extern "C" dlb_handle dlb_open(int device, const char *mode, int keyer, int *outWidth, int *outHeight) {
    const ModeInfo *info = findMode(mode);
    BMDDisplayMode bmdMode;
    if (!info || !displayMode(mode, &bmdMode)) {
        setError(std::string("Unknown video mode ") + (mode ? mode : "(none)") + ".");
        return nullptr;
    }
    dlb_output *h = new dlb_output();
    if (!deviceAt(device, &h->device, &h->output)) {
        delete h;
        return nullptr;
    }
    h->width = info->width;
    h->height = info->height;

    if (keyer) {
        DLBAttributes *attrs = nullptr;
        bool external = false;
        if (h->device->QueryInterface(DLB_ATTRIBUTES_IID, (void **)&attrs) == S_OK && attrs) {
            attrs->GetFlag(BMDDeckLinkSupportsExternalKeying, &external);
            attrs->Release();
        }
        if (!external) {
            setError("This DeckLink cannot do external keying (fill and key).");
            delete h;
            return nullptr;
        }
        if (h->device->QueryInterface(IID_IDeckLinkKeyer, (void **)&h->keyer) != S_OK || !h->keyer) {
            h->keyer = nullptr;
            setError("This DeckLink has no keyer interface.");
            delete h;
            return nullptr;
        }
    }

    HRESULT r = h->output->EnableVideoOutput(bmdMode, bmdVideoOutputFlagDefault);
    if (r != S_OK) {
        setError(std::string("The DeckLink would not start ") + mode + " output (" + hex(r) +
                 "). The mode may not be supported, or another app is using the device.");
        delete h;
        return nullptr;
    }
    h->enabled = true;

    if (h->keyer) {
        if (h->keyer->Enable(true) != S_OK || h->keyer->SetLevel(255) != S_OK) {
            setError("The DeckLink would not turn on external keying. Check the device's profile in Desktop Video Setup.");
            delete h;
            return nullptr;
        }
    }

    for (int i = 0; i < 2; i++) {
        r = h->output->CreateVideoFrame(h->width, h->height, h->width * 4, bmdFormat8BitBGRA,
                                        bmdFrameFlagDefault, &h->frames[i]);
        if (r != S_OK || !h->frames[i]) {
            h->frames[i] = nullptr;
            setError("Could not create a DeckLink video frame (" + hex(r) + ").");
            delete h;
            return nullptr;
        }
    }

    // Start with black (and a clear key) so the output has a signal at once.
    if (fillFrame(h->frames[0], nullptr, h->width * 4, h->height))
        h->output->DisplayVideoFrameSync(h->frames[0]);

    if (outWidth) *outWidth = h->width;
    if (outHeight) *outHeight = h->height;
    return h;
}

extern "C" int dlb_display_bgra(dlb_handle h, const void *bytes, int rowBytes) {
    if (!h || !bytes) return 0;
    std::lock_guard<std::mutex> g(h->lock);
    // Two frames in turn, so the one being written is never the one on screen.
    IDeckLinkMutableVideoFrame *frame = h->frames[h->next];
    h->next ^= 1;
    if (!fillFrame(frame, bytes, rowBytes, h->height)) return 0;
    HRESULT r = h->output->DisplayVideoFrameSync(frame);
    if (r != S_OK) {
        setError("DisplayVideoFrameSync failed (" + hex(r) + ").");
        return 0;
    }
    return 1;
}

/// The key: alpha as grey, fully opaque, for the key output.
static void keyFromAlpha(const void *src, int srcRowBytes, uint8_t *dst, int dstRowBytes, int width, int height) {
    for (int y = 0; y < height; y++) {
        const uint8_t *s = (const uint8_t *)src + (size_t)y * srcRowBytes;
        uint32_t *d = (uint32_t *)(dst + (size_t)y * dstRowBytes);
        for (int x = 0; x < width; x++) {
            uint32_t a = s[x * 4 + 3];
            d[x] = 0xFF000000u | (a << 16) | (a << 8) | a;      // BGRA in memory: B, G, R = alpha; A = 255
        }
    }
}

extern "C" int dlb_display_fill_key(dlb_handle fill, dlb_handle key, const void *bytes, int rowBytes) {
    if (!fill || !key || !bytes || fill == key) return 0;
    if (fill->width != key->width || fill->height != key->height) {
        setError("The fill and key outputs must be in the same video mode.");
        return 0;
    }
    std::lock(fill->lock, key->lock);
    std::lock_guard<std::mutex> g1(fill->lock, std::adopt_lock), g2(key->lock, std::adopt_lock);
    IDeckLinkMutableVideoFrame *f = fill->frames[fill->next];
    IDeckLinkMutableVideoFrame *k = key->frames[key->next];
    fill->next ^= 1;
    key->next ^= 1;
    if (!fillFrame(f, bytes, rowBytes, fill->height)) return 0;

    // Write the key straight into the key frame.
    void *dst = nullptr;
    int dstRowBytes = (int)k->GetRowBytes();
#if DLB_VIDEO_BUFFER
    IDeckLinkVideoBuffer *buf = nullptr;
    if (k->QueryInterface(IID_IDeckLinkVideoBuffer, (void **)&buf) != S_OK || !buf) { setError("The key frame has no buffer."); return 0; }
    if (buf->StartAccess(bmdBufferAccessWrite) != S_OK || buf->GetBytes(&dst) != S_OK || !dst) {
        buf->Release();
        setError("Could not write the key frame.");
        return 0;
    }
    keyFromAlpha(bytes, rowBytes, (uint8_t *)dst, dstRowBytes, key->width, key->height);
    buf->EndAccess(bmdBufferAccessWrite);
    buf->Release();
#else
    if (k->GetBytes(&dst) != S_OK || !dst) { setError("Could not write the key frame."); return 0; }
    keyFromAlpha(bytes, rowBytes, (uint8_t *)dst, dstRowBytes, key->width, key->height);
#endif

    // Back to back, so both land on the same frame of the shared reference.
    HRESULT a = fill->output->DisplayVideoFrameSync(f);
    HRESULT b = key->output->DisplayVideoFrameSync(k);
    if (a != S_OK || b != S_OK) {
        setError("DisplayVideoFrameSync failed (fill " + hex(a) + ", key " + hex(b) + ").");
        return 0;
    }
    return 1;
}

/// The first profile of the device that is not active and can key.
static IDeckLinkProfile *keyingProfile(IDeckLink *dl, std::string *name) {
    IDeckLinkProfileManager *pm = nullptr;
    if (dl->QueryInterface(IID_IDeckLinkProfileManager, (void **)&pm) != S_OK || !pm) return nullptr;
    IDeckLinkProfileIterator *it = nullptr;
    IDeckLinkProfile *found = nullptr;
    if (pm->GetProfiles(&it) == S_OK && it) {
        IDeckLinkProfile *p = nullptr;
        while (!found && it->Next(&p) == S_OK) {
            bool active = false, keying = false;
            int64_t pid = 0;
            p->IsActive(&active);
            IDeckLinkProfileAttributes *attrs = nullptr;
            if (p->QueryInterface(IID_IDeckLinkProfileAttributes, (void **)&attrs) == S_OK && attrs) {
                attrs->GetFlag(BMDDeckLinkSupportsExternalKeying, &keying);
                attrs->GetInt(BMDDeckLinkProfileID, &pid);
                attrs->Release();
            }
            if (!active && keying) {
                found = p;
                if (name) {
                    switch ((BMDProfileID)pid) {
                    case bmdProfileOneSubDeviceFullDuplex: *name = "one sub-device, full duplex"; break;
                    case bmdProfileOneSubDeviceHalfDuplex: *name = "one sub-device, half duplex"; break;
                    case bmdProfileTwoSubDevicesFullDuplex: *name = "two sub-devices, full duplex"; break;
                    case bmdProfileTwoSubDevicesHalfDuplex: *name = "two sub-devices, half duplex"; break;
                    case bmdProfileFourSubDevicesHalfDuplex: *name = "four sub-devices, half duplex"; break;
                    default: *name = "a keying profile"; break;
                    }
                }
            } else {
                p->Release();
            }
            p = nullptr;
        }
        it->Release();
    }
    pm->Release();
    return found;
}

extern "C" int dlb_keying_profile(int index, char *buf, int bufLen) {
    IDeckLink *dl = nullptr;
    if (!deviceAt(index, &dl, nullptr)) return 0;
    std::string name;
    IDeckLinkProfile *p = keyingProfile(dl, &name);
    dl->Release();
    copyOut(p ? name : "", buf, bufLen);
    if (!p) return 0;
    p->Release();
    return 1;
}

extern "C" int dlb_activate_keying_profile(int index) {
    IDeckLink *dl = nullptr;
    if (!deviceAt(index, &dl, nullptr)) return 0;
    IDeckLinkProfile *p = keyingProfile(dl, nullptr);
    dl->Release();
    if (!p) { setError("This DeckLink has no other profile that can key."); return 0; }
    HRESULT r = p->SetActive();
    p->Release();
    if (r != S_OK) {
        setError("The driver would not change the profile (" + hex(r) + "). Close other apps using the DeckLink and try again.");
        return 0;
    }
    return 1;
}

extern "C" void dlb_close(dlb_handle h) {
    if (!h) return;
    {
        std::lock_guard<std::mutex> g(h->lock);
    }
    delete h;
}

#else

// MARK: - Stub: the SDK is not in Vendor/DeckLinkSDK/include

struct dlb_output { int unused; };

static const char *kNoSDK =
    "DeckLink output is not built in. Add the Blackmagic Desktop Video SDK to "
    "Vendor/DeckLinkSDK/include (see Vendor/DeckLinkSDK/README.md) and rebuild.";

extern "C" int dlb_built_with_sdk(void) { return 0; }
extern "C" int dlb_available(void) { return 0; }
extern "C" int dlb_device_count(void) { return 0; }
extern "C" int dlb_device_name(int, char *buf, int bufLen) { copyOut("", buf, bufLen); return 0; }
extern "C" int dlb_supports_keying(int) { return 0; }

extern "C" dlb_handle dlb_open(int, const char *, int, int *, int *) {
    setError(kNoSDK);
    return nullptr;
}

extern "C" int dlb_display_bgra(dlb_handle, const void *, int) { return 0; }
extern "C" int dlb_display_fill_key(dlb_handle, dlb_handle, const void *, int) { return 0; }
extern "C" int dlb_keying_profile(int, char *buf, int bufLen) { copyOut("", buf, bufLen); return 0; }
extern "C" int dlb_activate_keying_profile(int) { setError(kNoSDK); return 0; }
extern "C" void dlb_close(dlb_handle) {}

#endif
