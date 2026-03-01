#include "include/CFFmpegBridge.h"
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
#include <stdlib.h>
#include <string.h>

struct CFFDecoder {
    // Video
    const AVCodec *videoCodec;
    AVCodecContext *videoCtx;
    struct SwsContext *swsCtx;
    AVFrame *videoFrame;
    AVPacket *videoPacket;

    // Audio
    const AVCodec *audioCodec;
    AVCodecContext *audioCtx;
    SwrContext *swrCtx;
    AVFrame *audioFrame;
    AVPacket *audioPacket;
};

CFFDecoder *cffdecoder_create(void) {
    CFFDecoder *dec = (CFFDecoder *)calloc(1, sizeof(CFFDecoder));
    if (!dec) return NULL;

    // Video decoder: MPEG-2
    dec->videoCodec = avcodec_find_decoder(AV_CODEC_ID_MPEG2VIDEO);
    if (dec->videoCodec) {
        dec->videoCtx = avcodec_alloc_context3(dec->videoCodec);
        if (dec->videoCtx) {
            avcodec_open2(dec->videoCtx, dec->videoCodec, NULL);
        }
    }
    dec->videoFrame = av_frame_alloc();
    dec->videoPacket = av_packet_alloc();

    // Audio decoder: AC3
    dec->audioCodec = avcodec_find_decoder(AV_CODEC_ID_AC3);
    if (dec->audioCodec) {
        dec->audioCtx = avcodec_alloc_context3(dec->audioCodec);
        if (dec->audioCtx) {
            avcodec_open2(dec->audioCtx, dec->audioCodec, NULL);
        }
    }
    dec->audioFrame = av_frame_alloc();
    dec->audioPacket = av_packet_alloc();

    return dec;
}

void cffdecoder_destroy(CFFDecoder *dec) {
    if (!dec) return;

    if (dec->videoCtx) avcodec_free_context(&dec->videoCtx);
    if (dec->audioCtx) avcodec_free_context(&dec->audioCtx);
    if (dec->swsCtx) sws_freeContext(dec->swsCtx);
    if (dec->swrCtx) swr_free(&dec->swrCtx);
    if (dec->videoFrame) av_frame_free(&dec->videoFrame);
    if (dec->audioFrame) av_frame_free(&dec->audioFrame);
    if (dec->videoPacket) av_packet_free(&dec->videoPacket);
    if (dec->audioPacket) av_packet_free(&dec->audioPacket);

    free(dec);
}

int cffdecoder_send_video_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts) {
    if (!dec || !dec->videoCtx) return -1;

    dec->videoPacket->data = (uint8_t *)data;
    dec->videoPacket->size = size;
    dec->videoPacket->pts = pts;

    int ret = avcodec_send_packet(dec->videoCtx, dec->videoPacket);
    dec->videoPacket->data = NULL;
    dec->videoPacket->size = 0;
    return ret;
}

int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame) {
    if (!dec || !dec->videoCtx || !outFrame) return -1;

    int ret = avcodec_receive_frame(dec->videoCtx, dec->videoFrame);
    if (ret < 0) return ret;

    int width = dec->videoFrame->width;
    int height = dec->videoFrame->height;

    // Convert to NV12 using swscale
    if (!dec->swsCtx || dec->videoFrame->format != AV_PIX_FMT_YUV420P) {
        if (dec->swsCtx) sws_freeContext(dec->swsCtx);
        dec->swsCtx = sws_getContext(
            width, height, dec->videoFrame->format,
            width, height, AV_PIX_FMT_NV12,
            SWS_BILINEAR, NULL, NULL, NULL);
    }

    // NV12: Y plane (width*height) + interleaved UV plane (width*height/2)
    int nv12Size = width * height + width * (height / 2);
    uint8_t *nv12Data = (uint8_t *)malloc(nv12Size);
    if (!nv12Data) return -1;

    uint8_t *dstSlice[2] = { nv12Data, nv12Data + width * height };
    int dstStride[2] = { width, width };

    sws_scale(dec->swsCtx,
              (const uint8_t *const *)dec->videoFrame->data,
              dec->videoFrame->linesize,
              0, height,
              dstSlice, dstStride);

    outFrame->width = width;
    outFrame->height = height;
    outFrame->nv12Data = nv12Data;
    outFrame->nv12DataSize = nv12Size;
    outFrame->pts = dec->videoFrame->pts;

    return 0;
}

int cffdecoder_send_audio_packet(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts) {
    if (!dec || !dec->audioCtx) return -1;

    dec->audioPacket->data = (uint8_t *)data;
    dec->audioPacket->size = size;
    dec->audioPacket->pts = pts;

    int ret = avcodec_send_packet(dec->audioCtx, dec->audioPacket);
    dec->audioPacket->data = NULL;
    dec->audioPacket->size = 0;
    return ret;
}

int cffdecoder_recv_audio_frame(CFFDecoder *dec, CFFAudioFrame *outFrame) {
    if (!dec || !dec->audioCtx || !outFrame) return -1;

    int ret = avcodec_receive_frame(dec->audioCtx, dec->audioFrame);
    if (ret < 0) return ret;

    int sampleCount = dec->audioFrame->nb_samples;
    int channels = dec->audioFrame->ch_layout.nb_channels;
    int sampleRate = dec->audioFrame->sample_rate;

    // Resample to float32 interleaved stereo
    int outChannels = 2;

    if (!dec->swrCtx) {
        AVChannelLayout outLayout = AV_CHANNEL_LAYOUT_STEREO;
        swr_alloc_set_opts2(&dec->swrCtx,
                            &outLayout, AV_SAMPLE_FMT_FLT, sampleRate,
                            &dec->audioFrame->ch_layout, dec->audioFrame->format, sampleRate,
                            0, NULL);
        swr_init(dec->swrCtx);
    }

    int outSamples = swr_get_out_samples(dec->swrCtx, sampleCount);
    float *outBuf = (float *)malloc(outSamples * outChannels * sizeof(float));
    if (!outBuf) return -1;

    uint8_t *outPtr = (uint8_t *)outBuf;
    int converted = swr_convert(dec->swrCtx,
                                &outPtr, outSamples,
                                (const uint8_t **)dec->audioFrame->extended_data,
                                sampleCount);

    if (converted < 0) {
        free(outBuf);
        return -1;
    }

    outFrame->samples = outBuf;
    outFrame->sampleCount = converted;
    outFrame->sampleRate = sampleRate;
    outFrame->channels = outChannels;
    outFrame->pts = dec->audioFrame->pts;

    return 0;
}

void cffdecoder_flush(CFFDecoder *dec) {
    if (!dec) return;
    if (dec->videoCtx) avcodec_flush_buffers(dec->videoCtx);
    if (dec->audioCtx) avcodec_flush_buffers(dec->audioCtx);
}

void cffdecoder_free_video_frame(CFFVideoFrame *frame) {
    if (frame && frame->nv12Data) {
        free(frame->nv12Data);
        frame->nv12Data = NULL;
    }
}

void cffdecoder_free_audio_frame(CFFAudioFrame *frame) {
    if (frame && frame->samples) {
        free(frame->samples);
        frame->samples = NULL;
    }
}
