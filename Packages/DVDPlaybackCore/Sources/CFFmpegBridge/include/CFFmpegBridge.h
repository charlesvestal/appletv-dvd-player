#pragma once
#include <stdint.h>

typedef struct CFFDecoder CFFDecoder;

typedef struct CFFVideoFrame {
    int width, height;
    uint8_t *nv12Data;
    int nv12DataSize;
    int64_t pts;
} CFFVideoFrame;

typedef struct CFFAudioFrame {
    float *samples;
    int sampleCount;
    int sampleRate;
    int channels;
    int64_t pts;
} CFFAudioFrame;

CFFDecoder *cffdecoder_create(void);
void cffdecoder_destroy(CFFDecoder *dec);
int cffdecoder_send_video_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts);
int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame);
int cffdecoder_send_audio_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts);
int cffdecoder_recv_audio_frame(CFFDecoder *dec, CFFAudioFrame *outFrame);
void cffdecoder_flush(CFFDecoder *dec);
void cffdecoder_free_video_frame(CFFVideoFrame *frame);
void cffdecoder_free_audio_frame(CFFAudioFrame *frame);
