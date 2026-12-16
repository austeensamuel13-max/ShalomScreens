#ifndef NDI_BRIDGE_H
#define NDI_BRIDGE_H
#include <stdint.h>
#include <stdbool.h>

// NDI by dynamic loading: no SDK needed to build. The runtime comes from
// NDI Tools or the NDI SDK.
// NDI is a registered trademark of Vizrt NDI AB.

/// Loads and initializes the runtime. Returns the path loaded, or NULL.
const char *ndi_load(void);
/// Names of the NDI sources on the network now (waits up to timeout_ms for
/// changes). Writes up to max names of 256 bytes each; returns the count.
int ndi_sources(char *names, int max, int timeout_ms);

void *ndi_recv_open(const char *source_name);
/// Waits up to timeout_ms for a video frame. On success fills in BGRA data,
/// size and stride, and a handle to release with ndi_recv_release.
bool ndi_recv_frame(void *recv, int timeout_ms, const uint8_t **data, int *width, int *height, int *stride, void **frame);
void ndi_recv_release(void *recv, void *frame);
void ndi_recv_close(void *recv);

void *ndi_send_open(const char *name);
void ndi_send_frame(void *send, const uint8_t *bgra, int width, int height, int stride, int fps_n, int fps_d);
void ndi_send_close(void *send);
#endif
