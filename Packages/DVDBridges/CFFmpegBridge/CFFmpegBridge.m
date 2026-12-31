#include "include/CFFmpegBridge.h"
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/avutil.h>
#include <libavutil/downmix_info.h>
#include <libavutil/opt.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
#include <stdlib.h>
#include <string.h>
#include <os/log.h>

struct CFFDecoder {
    // Video
    AVCodecContext *videoCtx;
    AVCodecParserContext *videoParser;
    struct SwsContext *swsCtx;
    AVFrame *videoFrame;
    AVPacket *videoPacket;

    // Deinterlacer
    AVFilterGraph *graph;
    AVFilterContext *graphIn, *graphOut;
    int graphWidth, graphHeight, graphFormat;
    AVFrame *outputFrame;
    int frameWaits;       // videoFrame holds a picture for the next graph
    int64_t nextPTS;      // Expected time of the next decoded picture
    int64_t lastOutputPTS, lastOutputDuration;

    // Audio
    AVCodecContext *audioCtx;
    AVCodecParserContext *audioParser;  // NULL for LPCM, which needs none
    int maxAudioChannels;
    SwrContext *swrCtx;
    AVChannelLayout swrLayout;  // Input that swrCtx was made for
    int swrRate, swrFormat;
    AVFrame *audioFrame;
    AVPacket *audioPacket;
};

static AVCodecContext *open_codec(const AVCodec *codec) {
    AVCodecContext *ctx = codec ? avcodec_alloc_context3(codec) : NULL;
    if (ctx && avcodec_open2(ctx, codec, NULL) < 0) avcodec_free_context(&ctx);
    return ctx;
}

CFFDecoder *cffdecoder_create(int maxAudioChannels) {
    CFFDecoder *dec = (CFFDecoder *)calloc(1, sizeof(CFFDecoder));
    if (!dec) return NULL;
    dec->maxAudioChannels = maxAudioChannels;
    dec->nextPTS = dec->lastOutputPTS = AV_NOPTS_VALUE;

    dec->videoCtx = open_codec(avcodec_find_decoder(AV_CODEC_ID_MPEG2VIDEO));
    dec->videoParser = av_parser_init(AV_CODEC_ID_MPEG2VIDEO);
    dec->videoFrame = av_frame_alloc();
    dec->outputFrame = av_frame_alloc();
    dec->videoPacket = av_packet_alloc();
    dec->audioFrame = av_frame_alloc();
    dec->audioPacket = av_packet_alloc();

    // Without a parser the codec gets partial frames, so fail here instead.
    if (!dec->videoCtx || !dec->videoParser || cffdecoder_start_audio(dec, CFFAudioCodecAC3) < 0) {
        os_log_error(OS_LOG_DEFAULT, "CFFmpegBridge: FFmpeg was built without a required decoder or parser");
        cffdecoder_destroy(dec);
        return NULL;
    }
    return dec;
}

int cffdecoder_start_audio(CFFDecoder *dec, CFFAudioCodec codec) {
    if (!dec) return -1;
    if (dec->audioParser) av_parser_close(dec->audioParser);
    dec->audioParser = NULL;
    avcodec_free_context(&dec->audioCtx);

    enum AVCodecID ids[] = {AV_CODEC_ID_AC3, AV_CODEC_ID_DTS, AV_CODEC_ID_MP2, AV_CODEC_ID_PCM_DVD};
    if ((unsigned)codec > CFFAudioCodecLPCM) return -1;
    dec->audioCtx = open_codec(avcodec_find_decoder(ids[codec]));
    if (codec != CFFAudioCodecLPCM) dec->audioParser = av_parser_init(ids[codec]);
    return dec->audioCtx && (dec->audioParser || codec == CFFAudioCodecLPCM) ? 0 : -1;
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
    avfilter_graph_free(&dec->graph);
    if (dec->videoFrame) av_frame_free(&dec->videoFrame);
    if (dec->outputFrame) av_frame_free(&dec->outputFrame);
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

// Make a deinterlacer for pictures like videoFrame. It leaves progressive pictures alone.
static int make_graph(CFFDecoder *dec) {
    const AVFrame *frame = dec->videoFrame;
    char args[160];
    snprintf(args, sizeof(args), "video_size=%dx%d:pix_fmt=%d:time_base=1/90000",
             frame->width, frame->height, frame->format);
    AVFilterContext *deinterlacer = NULL;
    dec->graph = avfilter_graph_alloc();
    int ret = dec->graph ? 0 : AVERROR(ENOMEM);
    if (ret >= 0) ret = avfilter_graph_create_filter(&dec->graphIn, avfilter_get_by_name("buffer"), "in", args, NULL, dec->graph);
    if (ret >= 0) ret = avfilter_graph_create_filter(&deinterlacer, avfilter_get_by_name("bwdif"), "deinterlacer",
                                                     "mode=send_field:deint=interlaced", NULL, dec->graph);
    if (ret >= 0) ret = avfilter_graph_create_filter(&dec->graphOut, avfilter_get_by_name("buffersink"), "out", NULL, NULL, dec->graph);
    if (ret >= 0) ret = avfilter_link(dec->graphIn, 0, deinterlacer, 0);
    if (ret >= 0) ret = avfilter_link(deinterlacer, 0, dec->graphOut, 0);
    if (ret >= 0) ret = avfilter_graph_config(dec->graph, NULL);
    if (ret < 0) avfilter_graph_free(&dec->graph);
    dec->graphWidth = frame->width;
    dec->graphHeight = frame->height;
    dec->graphFormat = frame->format;
    return ret;
}

// Give a decoded picture its time. The deinterlacer needs one to place the second field.
static void set_time(CFFDecoder *dec, AVFrame *frame) {
    // Film on NTSC discs shows some frames for three fields instead of two.
    AVRational rate = dec->videoCtx->framerate;
    if (rate.num <= 0 || rate.den <= 0) rate = frame->height % 288 == 0 ? (AVRational){25, 1} : (AVRational){30000, 1001};
    frame->duration = av_rescale(90000LL * rate.den, 2 + frame->repeat_pict, 2LL * rate.num);
    if (frame->pts == AV_NOPTS_VALUE) frame->pts = dec->nextPTS;
    if (frame->pts != AV_NOPTS_VALUE) dec->nextPTS = frame->pts + frame->duration;
    // The filter complains when these change, and nothing here uses them.
    frame->colorspace = AVCOL_SPC_UNSPECIFIED;
    frame->color_range = AVCOL_RANGE_UNSPECIFIED;
    // The filter replaces the pixel shape with one fixed value, but a 4:3 menu and a 16:9 film
    // can have the same size. It leaves this field alone.
    AVRational aspect = frame->sample_aspect_ratio;
    frame->opaque = aspect.num > 0 && aspect.den > 0
        ? (void *)(((uintptr_t)aspect.num << 32) | (uint32_t)aspect.den) : NULL;
}

// Get the next picture from the deinterlacer into outputFrame.
static int next_picture(CFFDecoder *dec) {
    while (1) {
        if (dec->graph) {
            int ret = av_buffersink_get_frame(dec->graphOut, dec->outputFrame);
            if (ret >= 0) return 0;
            if (ret == AVERROR_EOF) avfilter_graph_free(&dec->graph);
            else if (ret != AVERROR(EAGAIN)) return ret;
        }
        if (!dec->frameWaits) {
            int ret = avcodec_receive_frame(dec->videoCtx, dec->videoFrame);
            if (ret == AVERROR_EOF && dec->graph) {
                ret = av_buffersrc_add_frame(dec->graphIn, NULL);
                if (ret < 0) return ret;
                continue;
            }
            if (ret < 0) return ret;
            set_time(dec, dec->videoFrame);
        }
        const AVFrame *frame = dec->videoFrame;
        if (dec->graph && (frame->width != dec->graphWidth || frame->height != dec->graphHeight
                           || frame->format != dec->graphFormat)) {
            // Another picture size. Get the last pictures of the old size first.
            dec->frameWaits = 1;
            int ret = av_buffersrc_add_frame(dec->graphIn, NULL);
            if (ret < 0) return ret;
            continue;
        }
        dec->frameWaits = 0;
        int ret = dec->graph ? 0 : make_graph(dec);
        if (ret >= 0) ret = av_buffersrc_add_frame(dec->graphIn, dec->videoFrame);
        if (ret < 0) return ret;
    }
}

int cffdecoder_recv_video_frame(CFFDecoder *dec, CFFVideoFrame *outFrame) {
    if (!dec || !dec->videoCtx || !outFrame) return -1;

    int ret = next_picture(dec);
    if (ret < 0) return ret;

    AVFrame *frame = dec->outputFrame;
    int width = frame->width;
    int height = frame->height;

    // Convert to NV12 using swscale
    dec->swsCtx = sws_getCachedContext(
        dec->swsCtx,
        width, height, frame->format,
        width, height, AV_PIX_FMT_NV12,
        SWS_BILINEAR, NULL, NULL, NULL);
    // NV12: Y plane (width*height) + interleaved UV plane (width*height/2)
    int nv12Size = width * height + width * (height / 2);
    uint8_t *nv12Data = dec->swsCtx ? (uint8_t *)malloc(nv12Size) : NULL;
    if (!nv12Data) {
        av_frame_unref(frame);
        return -1;
    }
    uint8_t *dstSlice[2] = { nv12Data, nv12Data + width * height };
    int dstStride[2] = { width, width };
    sws_scale(dec->swsCtx, (const uint8_t *const *)frame->data, frame->linesize, 0, height, dstSlice, dstStride);

    // The deinterlacer counts in half units, to place the second field exactly.
    AVRational base = av_buffersink_get_time_base(dec->graphOut);
    AVRational target = {1, 90000};
    int64_t pts = frame->pts == AV_NOPTS_VALUE ? frame->pts : av_rescale_q(frame->pts, base, target);
    int64_t duration = av_rescale_q(frame->duration, base, target);
    // Without a following picture, both fields get the same time.
    if (pts != AV_NOPTS_VALUE && pts == dec->lastOutputPTS) pts += dec->lastOutputDuration;
    dec->lastOutputPTS = pts;
    dec->lastOutputDuration = duration;

    outFrame->width = width;
    outFrame->height = height;
    outFrame->nv12Data = nv12Data;
    outFrame->nv12DataSize = nv12Size;
    outFrame->pts = pts;
    outFrame->duration = duration;
    uintptr_t aspect = (uintptr_t)frame->opaque;
    outFrame->aspectWidth = aspect ? (int)(aspect >> 32) : 1;
    outFrame->aspectHeight = aspect ? (int)(aspect & 0xFFFFFFFF) : 1;

    av_frame_unref(frame);
    return 0;
}

int cffdecoder_send_audio(CFFDecoder *dec, const uint8_t *data, int size, int64_t pts, int *consumed) {
    if (!dec || !consumed) return -1;
    if (dec->audioCtx && !dec->audioParser) {
        // LPCM: every sector has its own header and holds whole samples.
        *consumed = size;
        if (size <= 0) return 0;
        if (av_new_packet(dec->audioPacket, size) < 0) return -1;
        memcpy(dec->audioPacket->data, data, size);
        dec->audioPacket->pts = pts;
        int ret = avcodec_send_packet(dec->audioCtx, dec->audioPacket);
        av_packet_unref(dec->audioPacket);
        return ret < 0 ? ret : 1;
    }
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

    // Convert to interleaved float32
    int outChannels = channels > 2 && dec->maxAudioChannels >= 6 ? 6 : 2;

    // Tracks and menus on one disc can have different channel counts.
    if (dec->swrCtx && (dec->swrRate != sampleRate || dec->swrFormat != dec->audioFrame->format
                        || av_channel_layout_compare(&dec->swrLayout, &dec->audioFrame->ch_layout) != 0)) {
        swr_free(&dec->swrCtx);
    }
    if (!dec->swrCtx) {
        AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO, surround = AV_CHANNEL_LAYOUT_5POINT1;
        AVChannelLayout outLayout = outChannels == 6 ? surround : stereo;
        swr_alloc_set_opts2(&dec->swrCtx,
                            &outLayout, AV_SAMPLE_FMT_FLT, sampleRate,
                            &dec->audioFrame->ch_layout, dec->audioFrame->format, sampleRate,
                            0, NULL);
        // AC3 tracks say how loud the centre and surround speakers are in the stereo mix.
        AVFrameSideData *side = av_frame_get_side_data(dec->audioFrame, AV_FRAME_DATA_DOWNMIX_INFO);
        if (dec->swrCtx && side && outChannels == 2) {
            const AVDownmixInfo *info = (const AVDownmixInfo *)side->data;
            av_opt_set_double(dec->swrCtx, "center_mix_level", info->center_mix_level, 0);
            av_opt_set_double(dec->swrCtx, "surround_mix_level", info->surround_mix_level, 0);
        }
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

void cffdecoder_flush(CFFDecoder *dec) {
    if (!dec) return;
    // Reset the parsers so they don't carry stale state across jumps
    if (dec->audioCtx) avcodec_flush_buffers(dec->audioCtx);
    if (dec->audioParser) {
        av_parser_close(dec->audioParser);
        dec->audioParser = av_parser_init(dec->audioCtx->codec_id);
    }
    cffdecoder_flush_video(dec);
}

void cffdecoder_flush_video(CFFDecoder *dec) {
    if (!dec) return;
    if (dec->videoCtx) avcodec_flush_buffers(dec->videoCtx);
    if (dec->videoParser) {
        av_parser_close(dec->videoParser);
        dec->videoParser = av_parser_init(AV_CODEC_ID_MPEG2VIDEO);
    }
    avfilter_graph_free(&dec->graph);
    av_frame_unref(dec->videoFrame);
    dec->frameWaits = 0;
    dec->nextPTS = dec->lastOutputPTS = AV_NOPTS_VALUE;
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
