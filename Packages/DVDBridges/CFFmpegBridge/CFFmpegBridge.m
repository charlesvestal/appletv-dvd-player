#include "include/CFFmpegBridge.h"
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
#include <stdlib.h>
#include <string.h>
#include <os/log.h>

struct CFFDecoder {
    // Video
    const AVCodec *videoCodec;
    AVCodecContext *videoCtx;
    AVCodecParserContext *videoParser;
    struct SwsContext *swsCtx;
    AVFrame *videoFrame;
    AVPacket *videoPacket;

    // Audio
    const AVCodec *audioCodec;
    AVCodecContext *audioCtx;
    AVCodecParserContext *audioParser;
    SwrContext *swrCtx;
    AVChannelLayout swrLayout;  // Input that swrCtx was made for
    int swrRate, swrFormat;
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
    dec->videoParser = av_parser_init(AV_CODEC_ID_MPEG2VIDEO);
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
    dec->audioParser = av_parser_init(AV_CODEC_ID_AC3);
    dec->audioFrame = av_frame_alloc();
    dec->audioPacket = av_packet_alloc();

    // Without a parser the codec gets partial frames, so fail here instead.
    if (!dec->videoCtx || !dec->videoParser || !dec->audioCtx || !dec->audioParser) {
        os_log_error(OS_LOG_DEFAULT, "CFFmpegBridge: FFmpeg was built without a required decoder or parser");
        cffdecoder_destroy(dec);
        return NULL;
    }
    return dec;
}

void cffdecoder_destroy(CFFDecoder *dec) {
    if (!dec) return;

    if (dec->videoParser) av_parser_close(dec->videoParser);
    if (dec->audioParser) av_parser_close(dec->audioParser);
    if (dec->videoCtx) avcodec_free_context(&dec->videoCtx);
    if (dec->audioCtx) avcodec_free_context(&dec->audioCtx);
    if (dec->swsCtx) sws_freeContext(dec->swsCtx);
    if (dec->swrCtx) swr_free(&dec->swrCtx);
    av_channel_layout_uninit(&dec->swrLayout);
    if (dec->videoFrame) av_frame_free(&dec->videoFrame);
    if (dec->audioFrame) av_frame_free(&dec->audioFrame);
    if (dec->videoPacket) av_packet_free(&dec->videoPacket);
    if (dec->audioPacket) av_packet_free(&dec->audioPacket);

    free(dec);
}

// Parse one step of elementary stream data and send at most one complete access
// unit to the codec. Passing size 0 flushes the parser and then ends the stream.
static int send_step(AVCodecParserContext *parser, AVCodecContext *ctx, AVPacket *packet,
                     const uint8_t *data, int size, int64_t pts, int *consumed) {
    *consumed = 0;
    if (!parser || !ctx || !packet) return -1;

    uint8_t *outBuf = NULL;
    int outSize = 0;
    // The parser can return a finished frame while consuming 0 bytes.
    int used = av_parser_parse2(parser, ctx, &outBuf, &outSize,
                                data, size, pts, AV_NOPTS_VALUE, 0);
    if (used < 0) return used;
    *consumed = used;

    int sent = 0;
    if (outSize > 0) {
        packet->data = outBuf;
        packet->size = outSize;
        packet->pts = parser->pts;
        int ret = avcodec_send_packet(ctx, packet);
        packet->data = NULL;
        packet->size = 0;
        if (ret < 0) return ret;
        sent = 1;
    }
    return sent;
}

int cffdecoder_send_video(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts, int *consumed) {
    if (!dec || !consumed) return -1;
    return send_step(dec->videoParser, dec->videoCtx, dec->videoPacket, data, size, pts, consumed);
}

int cffdecoder_end_video(CFFDecoder *dec) {
    return dec && dec->videoCtx ? avcodec_send_packet(dec->videoCtx, NULL) : -1;
}

int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame) {
    if (!dec || !dec->videoCtx || !outFrame) return -1;

    int ret = avcodec_receive_frame(dec->videoCtx, dec->videoFrame);
    if (ret < 0) return ret;

    int width = dec->videoFrame->width;
    int height = dec->videoFrame->height;

    // Convert to NV12 using swscale
    dec->swsCtx = sws_getCachedContext(
        dec->swsCtx,
        width, height, dec->videoFrame->format,
        width, height, AV_PIX_FMT_NV12,
        SWS_BILINEAR, NULL, NULL, NULL);
    if (!dec->swsCtx) return -1;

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

    // Film on NTSC discs shows some frames for three fields instead of two.
    AVRational rate = dec->videoCtx->framerate;
    if (rate.num <= 0 || rate.den <= 0) rate = height % 288 == 0 ? (AVRational){25, 1} : (AVRational){30000, 1001};
    outFrame->duration = av_rescale(90000LL * rate.den, 2 + dec->videoFrame->repeat_pict, 2LL * rate.num);

    AVRational aspect = dec->videoFrame->sample_aspect_ratio;
    int known = aspect.num > 0 && aspect.den > 0;
    outFrame->aspectWidth = known ? aspect.num : 1;
    outFrame->aspectHeight = known ? aspect.den : 1;

    return 0;
}

int cffdecoder_send_audio(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts, int *consumed) {
    if (!dec || !consumed) return -1;
    return send_step(dec->audioParser, dec->audioCtx, dec->audioPacket, data, size, pts, consumed);
}

int cffdecoder_end_audio(CFFDecoder *dec) {
    return dec && dec->audioCtx ? avcodec_send_packet(dec->audioCtx, NULL) : -1;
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

    // Tracks and menus on one disc can have different channel counts.
    if (dec->swrCtx && (dec->swrRate != sampleRate || dec->swrFormat != dec->audioFrame->format
                        || av_channel_layout_compare(&dec->swrLayout, &dec->audioFrame->ch_layout) != 0)) {
        swr_free(&dec->swrCtx);
    }
    if (!dec->swrCtx) {
        AVChannelLayout outLayout = AV_CHANNEL_LAYOUT_STEREO;
        swr_alloc_set_opts2(&dec->swrCtx,
                            &outLayout, AV_SAMPLE_FMT_FLT, sampleRate,
                            &dec->audioFrame->ch_layout, dec->audioFrame->format, sampleRate,
                            0, NULL);
        if (!dec->swrCtx || swr_init(dec->swrCtx) < 0) {
            swr_free(&dec->swrCtx);
            return -1;
        }
        av_channel_layout_copy(&dec->swrLayout, &dec->audioFrame->ch_layout);
        dec->swrRate = sampleRate;
        dec->swrFormat = dec->audioFrame->format;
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

void cffdecoder_flush_audio(CFFDecoder *dec) {
    if (!dec) return;
    if (dec->audioCtx) avcodec_flush_buffers(dec->audioCtx);
    if (dec->audioParser) {
        av_parser_close(dec->audioParser);
        dec->audioParser = av_parser_init(AV_CODEC_ID_AC3);
    }
}

void cffdecoder_flush(CFFDecoder *dec) {
    if (!dec) return;
    cffdecoder_flush_audio(dec);
    if (dec->videoCtx) avcodec_flush_buffers(dec->videoCtx);

    // Reset the parser so it doesn't carry stale state across jumps
    if (dec->videoParser) {
        av_parser_close(dec->videoParser);
        dec->videoParser = av_parser_init(AV_CODEC_ID_MPEG2VIDEO);
    }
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
