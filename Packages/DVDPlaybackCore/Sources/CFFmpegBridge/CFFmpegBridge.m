#include "include/CFFmpegBridge.h"
#include <stdlib.h>

// Stub implementation — FFmpeg libraries are not yet built.

CFFDecoder *cffdecoder_create(void) {
    // TODO: allocate and initialize FFmpeg contexts
    return NULL;
}

void cffdecoder_destroy(CFFDecoder *dec) {
    // TODO: free FFmpeg contexts
    (void)dec;
}

int cffdecoder_send_video_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts) {
    // TODO: send packet to FFmpeg video decoder
    (void)dec; (void)data; (void)size; (void)pts;
    return -1;
}

int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame) {
    // TODO: receive decoded video frame from FFmpeg
    (void)dec; (void)outFrame;
    return -1;
}

int cffdecoder_send_audio_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts) {
    // TODO: send packet to FFmpeg audio decoder
    (void)dec; (void)data; (void)size; (void)pts;
    return -1;
}

int cffdecoder_recv_audio_frame(CFFDecoder *dec, CFFAudioFrame *outFrame) {
    // TODO: receive decoded audio frame from FFmpeg
    (void)dec; (void)outFrame;
    return -1;
}

void cffdecoder_flush(CFFDecoder *dec) {
    // TODO: flush FFmpeg decoder buffers
    (void)dec;
}

void cffdecoder_free_video_frame(CFFVideoFrame *frame) {
    // TODO: free video frame data allocated by FFmpeg
    (void)frame;
}

void cffdecoder_free_audio_frame(CFFAudioFrame *frame) {
    // TODO: free audio frame data allocated by FFmpeg
    (void)frame;
}
