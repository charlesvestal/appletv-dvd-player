#pragma once
#include <stdint.h>

typedef struct CFFDecoder CFFDecoder;

typedef struct CFFVideoFrame {
    int width, height;
    uint8_t *nv12Data;
    int nv12DataSize;
    int64_t pts;
    int64_t duration;               // 90 kHz units
    int aspectWidth, aspectHeight;  // Shape of one pixel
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

// Send functions process part of the data and set *consumed. They return 1 if a
// frame went to the codec (receive all frames before sending more), 0 if not, or
// a negative error. Call again with the rest. Size 0 flushes the parser.
// Pass INT64_MIN as pts when the data has no timestamp.
int cffdecoder_send_video(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts, int *consumed);
int cffdecoder_end_video(CFFDecoder *dec);
int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame);
int cffdecoder_send_audio(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts, int *consumed);
int cffdecoder_end_audio(CFFDecoder *dec);
int cffdecoder_recv_audio_frame(CFFDecoder *dec, CFFAudioFrame *outFrame);
void cffdecoder_flush_audio(CFFDecoder *dec);
void cffdecoder_flush(CFFDecoder *dec);
void cffdecoder_free_video_frame(CFFVideoFrame *frame);
void cffdecoder_free_audio_frame(CFFAudioFrame *frame);
