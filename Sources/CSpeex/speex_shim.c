#include "CSpeex.h"
#include <stdlib.h>
#include <speex/speex.h>

struct CSpeexDecoder { void *state; SpeexBits bits; int frame_size; };

CSpeexDecoder *cspeex_wb_create(void) {
    CSpeexDecoder *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->state = speex_decoder_init(speex_lib_get_mode(SPEEX_MODEID_WB));
    if (!d->state) { free(d); return NULL; }
    int enh = 1;
    speex_decoder_ctl(d->state, SPEEX_SET_ENH, &enh);
    speex_decoder_ctl(d->state, SPEEX_GET_FRAME_SIZE, &d->frame_size);
    speex_bits_init(&d->bits);
    return d;
}

int cspeex_frame_size(const CSpeexDecoder *d) { return d->frame_size; }

int cspeex_decode(CSpeexDecoder *d, const uint8_t *data, int length, int16_t *out) {
    if (data == NULL) return speex_decode_int(d->state, NULL, out);
    speex_bits_read_from(&d->bits, (const char *)data, length);
    return speex_decode_int(d->state, &d->bits, out);
}

void cspeex_destroy(CSpeexDecoder *d) {
    if (!d) return;
    speex_bits_destroy(&d->bits);
    speex_decoder_destroy(d->state);
    free(d);
}
