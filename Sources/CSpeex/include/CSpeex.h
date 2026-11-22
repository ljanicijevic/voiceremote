#ifndef CSPEEX_H
#define CSPEEX_H
#include <stdint.h>

typedef struct CSpeexDecoder CSpeexDecoder;

/// Wideband (16 kHz) Speex decoder. Returns NULL on failure.
CSpeexDecoder *cspeex_wb_create(void);
/// Samples per decoded frame (320 for wideband).
int cspeex_frame_size(const CSpeexDecoder *d);
/// Decode one encoded frame into `out` (frame_size samples). Pass data=NULL to conceal a lost frame.
/// Returns 0 on success, negative on error.
int cspeex_decode(CSpeexDecoder *d, const uint8_t *data, int length, int16_t *out);
void cspeex_destroy(CSpeexDecoder *d);

#endif
