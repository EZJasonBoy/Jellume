// Demux one guarded source for AVPlayer. Build only the requested fMP4
// fragments. The compressed HEVC base layer never enters a software decoder.
#include "include/DolbyMux.h"
#include <TargetConditionals.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#if TARGET_OS_TV || TARGET_OS_IOS
@import Libavformat;
@import Libavcodec;
@import Libavutil;
@import Libswresample;
@import Libdovi;
#else
// The host regression test links the same parser against local FFmpeg.
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <Libdovi/rpu_parser.h>
#endif

#define JDV_MAX_SEGMENTS 32768
#define JDV_MAX_BYTES (96 * 1024 * 1024)
#define JDV_MAX_SAMPLES 4096
#define JDV_TIMESCALE 90000
#define JDV_CUE_TOLERANCE_US 2000
#define JDV_MAX_CUES 512
#define JDV_US (AVRational){1, 1000000}

typedef struct {
  AVPacket *packets[JDV_MAX_SAMPLES];
  int count, bytes;
} Packets;

typedef struct {
  AVCodecContext *decoder, *encoder;
  SwrContext *resampler;
  AVAudioFifo *fifo;
  int64_t cursor, inputCursor;
  bool preroll;
  int skip, inputRate, inputFormat, inputChannels;
} Audio;

struct JDVMux {
  atomic_bool cancelled;
  AVFormatContext *input;
  AVStream *video, *audio;
  AVCodecParameters *videoOut, *audioOut;
  Audio audioCodec;
  bool fallbackAAC;
  Packets pictures, sound;
  JDVSubtitle subtitles[256];
  bool captureSubtitle[256];
  int subtitleCount;
  AVRational fps;
  int64_t origin, boundaries[JDV_MAX_SEGMENTS + 1];
  int segments, profile, nalWidth, next, reorder;
  char codec[64];
  bool eof;
};

static int interrupted(void *opaque) {
  return atomic_load(&((JDVMux *)opaque)->cancelled);
}

JDVMux *jdv_create(void) {
  JDVMux *mux = av_mallocz(sizeof(*mux));
  if (mux) atomic_init(&mux->cancelled, false);
  return mux;
}

static void consume(Packets *q, int n) {
  for (int i = 0; i < n; ++i) {
    av_packet_free(&q->packets[i]);
  }
  q->count -= n;
  memmove(q->packets, q->packets + n, q->count * sizeof(*q->packets));
  // rewritePicture shrinks the consumed packets when it removes the P7
  // enhancement layer. Count only the packets still owned by this queue.
  q->bytes = 0;
  for (int i = 0; i < q->count; ++i) q->bytes += q->packets[i]->size;
}

static int append(Packets *q, AVPacket *pkt, int64_t us) {
  if (q->count == JDV_MAX_SAMPLES || pkt->size <= 0 ||
      pkt->size > JDV_MAX_BYTES - q->bytes) return -1;
  AVPacket *copy = av_packet_clone(pkt);
  if (!copy) return -1;
  copy->pts = us;
  q->packets[q->count++] = copy;
  q->bytes += copy->size;
  return 0;
}

static void closeAudio(Audio *a) {
  avcodec_free_context(&a->decoder);
  avcodec_free_context(&a->encoder);
  swr_free(&a->resampler);
  av_audio_fifo_free(a->fifo);
  a->fifo = NULL;
}

static void releaseCues(JDVSegment *s) {
  for (int i = 0; i < s->cueCount; i++) av_freep(&s->cues[i].bytes);
  av_freep(&s->cues);
  s->cueCount = s->cueBytes = 0;
}

void jdv_release_segment(JDVSegment *s) {
  releaseCues(s);
  av_freep(&s->video);
  av_freep(&s->audio);
  memset(s, 0, sizeof(*s));
}

void jdv_cancel(JDVMux *m) {
  if (m) atomic_store(&m->cancelled, true);
}

void jdv_destroy(JDVMux *m) {
  if (!m) return;
  jdv_cancel(m);
  consume(&m->pictures, m->pictures.count);
  consume(&m->sound, m->sound.count);
  closeAudio(&m->audioCodec);
  avcodec_parameters_free(&m->videoOut);
  avcodec_parameters_free(&m->audioOut);
  avformat_close_input(&m->input);
  av_free(m);
}

static AVDOVIDecoderConfigurationRecord *config(AVCodecParameters *par) {
  const AVPacketSideData *data = av_packet_side_data_get(
      par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
  return data && data->size >= sizeof(AVDOVIDecoderConfigurationRecord)
    ? (AVDOVIDecoderConfigurationRecord *)data->data : NULL;
}

// Build RFC 6381's hvc1 codec string from the actual configuration record.
// HEVC compatibility flags use reversed bit order in this notation.
static int configureVideo(JDVMux *m) {
  AVCodecParameters *in = m->video->codecpar;
  AVDOVIDecoderConfigurationRecord *dv = config(in);
  const uint8_t *hvcc = in->extradata;
  if (in->codec_id != AV_CODEC_ID_HEVC || in->width < 1 || in->width > 4096 ||
      in->height < 1 || in->height > 2160 || !hvcc || in->extradata_size < 23 ||
      hvcc[0] != 1 || (hvcc[1] & 31) != 2 || (hvcc[1] >> 6) != 0 ||
      !dv || dv->dv_version_major != 1 || !dv->bl_present_flag || !dv->rpu_present_flag ||
      !dv->dv_level || dv->dv_level > 9) return -1;
  m->profile = dv->dv_profile;
  if (m->profile == 7) {
    if (!dv->el_present_flag || dv->dv_bl_signal_compatibility_id != 6) return -1;
  } else if (m->profile != 8 || dv->el_present_flag || dv->dv_bl_signal_compatibility_id != 1) {
    return -1;
  }
  m->nalWidth = (hvcc[21] & 3) + 1;
  if (m->nalWidth == 3) return -1;
  m->fps = av_guess_frame_rate(m->input, m->video, NULL);
  if (m->fps.num <= 0 || m->fps.den <= 0 || av_q2d(m->fps) < 1 || av_q2d(m->fps) > 60.1) return -1;
  m->reorder = in->video_delay;
  if (m->reorder < 0 || m->reorder > 16) return -1;
  unsigned flags = 0;
  for (int i = 0; i < 32; ++i) {
    flags |= (unsigned)((hvcc[2 + i / 8] >> (7 - i % 8)) & 1) << i;
  }
  int len = snprintf(m->codec, sizeof(m->codec), "hvc1.2.%X.%c%d", flags,
                     (hvcc[1] & 32) ? 'H' : 'L', hvcc[12]);
  int last = 11;
  while (last >= 6 && !hvcc[last]) --last;
  for (int i = 6; i <= last; ++i) {
    len += snprintf(m->codec + len, sizeof(m->codec) - len, ".%02X", hvcc[i]);
  }
  AVCodecParameters *out = m->videoOut = avcodec_parameters_alloc();
  if (!out || avcodec_parameters_copy(out, in) < 0) return -1;
  dv = config(out);
  if (!dv) return -1;
  dv->dv_profile = 8;
  dv->el_present_flag = 0;
  dv->dv_bl_signal_compatibility_id = 1;
  out->codec_tag = MKTAG('h', 'v', 'c', '1');
  out->color_primaries = AVCOL_PRI_BT2020;
  out->color_trc = AVCOL_TRC_SMPTE2084;
  out->color_space = AVCOL_SPC_BT2020_NCL;
  out->color_range = AVCOL_RANGE_MPEG;
  return 0;
}

// Cues give the entire VOD timeline without scanning or downloading a movie.
// Sparse or missing cues cannot safely support random-access fragments.
static int buildIndex(JDVMux *m) {
  AVStream *v = m->video;
  if (m->input->duration <= 0 || m->input->duration > 86400LL * 1000000) return -1;
  int64_t first = v->start_time == AV_NOPTS_VALUE ? 0 : v->start_time;
  if (av_seek_frame(m->input, v->index, first, AVSEEK_FLAG_BACKWARD) < 0) return -1;
  int count = avformat_index_get_entries_count(v);
  if (count <= 0 || count > 2000000) return -1;
  int n = 0;
  for (int i = 0; i < count; ++i) {
    const AVIndexEntry *e = avformat_index_get_entry(v, i);
    if (!e || !(e->flags & AVINDEX_KEYFRAME) || (e->flags & AVINDEX_DISCARD_FRAME)) continue;
    int64_t t = av_rescale_q(e->timestamp, v->time_base, JDV_US);
    if (!n) {
      if (llabs(t - av_rescale_q(first, v->time_base, JDV_US)) > 500000) return -1;
      m->origin = t;
    }
    t -= m->origin;
    if (n && t - m->boundaries[n - 1] < 1900000) continue;
    if (t >= m->input->duration - 100000 && n) break;
    if (n >= JDV_MAX_SEGMENTS || (n && t - m->boundaries[n - 1] > 12000000)) return -1;
    m->boundaries[n++] = t;
  }
  if (!n || m->input->duration <= m->boundaries[n - 1] ||
      m->input->duration - m->boundaries[n - 1] > 12000000) return -1;
  m->boundaries[n] = m->input->duration;
  m->segments = n;
  return 0;
}


// Keep AAC-LC packets intact. For TrueHD and other incompatible audio,
// retain the original sample rate and channel layout in a lossless FLAC
// rendition. Use AAC only when this player explicitly retries that way.
static int configureAudio(JDVMux *m) {
  if (!m->audio) return 0;
  AVCodecParameters *in = m->audio->codecpar;
  int channels = in->ch_layout.nb_channels;
  if (channels < 1 || channels > 16 || in->sample_rate <= 0) return -1;
  if (!m->audioOut) m->audioOut = avcodec_parameters_alloc();
  if (!m->audioOut) return -1;
  if (in->codec_id == AV_CODEC_ID_AAC && in->extradata_size > 0 &&
      in->profile == AV_PROFILE_AAC_LOW && channels <= 6 &&
      (in->sample_rate == 44100 || in->sample_rate == 48000)) {
    if (avcodec_parameters_copy(m->audioOut, in) < 0) return -1;
    m->audioOut->codec_tag = 0;
    return 0;
  }
  Audio *a = &m->audioCodec;
  const AVCodec *decode = avcodec_find_decoder(in->codec_id);
  const AVCodec *encode = avcodec_find_encoder_by_name(m->fallbackAAC ? "aac" : "flac");
  if (!decode || !encode) return -1;
  AVCodecContext *dec = a->decoder = avcodec_alloc_context3(decode);
  AVCodecContext *enc = a->encoder = avcodec_alloc_context3(encode);
  if (!dec || !enc || avcodec_parameters_to_context(dec, in) < 0 ||
      avcodec_open2(dec, decode, NULL) < 0) return -1;
  dec->pkt_timebase = m->audio->time_base;
  if (!m->fallbackAAC && (channels > 8 || in->sample_rate > 192000)) return -1;
  enc->sample_rate = m->fallbackAAC ? 48000 : in->sample_rate;
  enc->time_base = (AVRational){1, enc->sample_rate};
  enc->sample_fmt = m->fallbackAAC ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_S32;
  enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
  if (m->fallbackAAC) {
    av_channel_layout_default(&enc->ch_layout, channels >= 6 ? 6 : channels == 1 ? 1 : 2);
    enc->bit_rate = enc->ch_layout.nb_channels * 96000;
  } else {
    if (av_channel_layout_copy(&enc->ch_layout, &in->ch_layout) < 0) return -1;
    enc->bits_per_raw_sample = 24;
    enc->compression_level = 1;
  }
  if (avcodec_open2(enc, encode, NULL) < 0 || enc->frame_size < 1 || enc->frame_size > 32768 ||
      avcodec_parameters_from_context(m->audioOut, enc) < 0) return -1;
  a->fifo = av_audio_fifo_alloc(enc->sample_fmt, enc->ch_layout.nb_channels, 4096);
  a->cursor = AV_NOPTS_VALUE;
  return a->fifo ? 0 : -1;
}

static int encodeAudio(JDVMux *m, AVFrame *frame) {
  AVCodecContext *enc = m->audioCodec.encoder;
  int result = avcodec_send_frame(enc, frame);
  if (result < 0) return -1;
  AVPacket *pkt = av_packet_alloc();
  if (!pkt) return -1;
  while ((result = avcodec_receive_packet(enc, pkt)) == 0) {
    int64_t us = av_rescale_q(pkt->pts, enc->time_base, JDV_US);
    if (pkt->size > 0 && append(&m->sound, pkt, us) < 0) { result = -1; break; }
    av_packet_unref(pkt);
  }
  av_packet_free(&pkt);
  return result == AVERROR(EAGAIN) || result == AVERROR_EOF ? 0 : -1;
}

static int pushAudio(JDVMux *m, const AVFrame *decoded) {
  Audio *a = &m->audioCodec;
  AVCodecContext *enc = a->encoder;
  const bool timestamped = decoded && decoded->pts != AV_NOPTS_VALUE;
  const int64_t pts = timestamped
      ? av_rescale_q(decoded->pts, m->audio->time_base, JDV_US) - m->origin : 0;
  if (pts < -60000000 || pts > m->input->duration + 60000000) return -1;
  if (!a->resampler) {
    if (!decoded || decoded->sample_rate <= 0 || decoded->sample_rate > 384000 ||
        swr_alloc_set_opts2(&a->resampler, &enc->ch_layout, enc->sample_fmt, enc->sample_rate,
                            &decoded->ch_layout, decoded->format, decoded->sample_rate, 0, NULL) < 0 ||
        swr_init(a->resampler) < 0) return -1;
    a->cursor = av_rescale_q(pts, JDV_US, enc->time_base);
    a->inputRate = decoded->sample_rate;
    a->inputCursor = av_rescale_q(pts, JDV_US, (AVRational){1, a->inputRate});
    a->inputChannels = decoded->ch_layout.nb_channels;
    a->inputFormat = decoded->format;
    // A fresh seek includes preroll. Start encoding on the same packet
    // grid used by the original continuous read.
    a->skip = a->cursor > 0 && a->preroll
        ? (int)((enc->frame_size - a->cursor % enc->frame_size) % enc->frame_size) : 0;
  } else if (decoded && (a->inputRate != decoded->sample_rate ||
             a->inputChannels != decoded->ch_layout.nb_channels || a->inputFormat != decoded->format)) {
    return -1;
  }
  int n = decoded ? decoded->nb_samples : 0;
  // Matroska timestamps are often rounded to milliseconds. Leave that
  // jitter alone, but keep short gaps at edits from accumulating over a film.
  if (timestamped) {
    int64_t expected = av_rescale_q(pts, JDV_US, (AVRational){1, a->inputRate});
    int64_t delta = expected - a->inputCursor;
    if (llabs(delta) > a->inputRate / 2) return -1;
    if (llabs(delta) > a->inputRate / 500) {
      int rc = delta > 0 ? swr_inject_silence(a->resampler, (int)delta)
          : swr_drop_output(a->resampler, (int)av_rescale(-delta, enc->sample_rate, a->inputRate));
      if (rc < 0) return -1;
      a->inputCursor = expected;
    }
  }
  a->inputCursor += n;
  int capacity = swr_get_out_samples(a->resampler, n);
  if (capacity < 0 || capacity > 262144) return -1;
  if (capacity > 0) {
    uint8_t **out = NULL;
    if (av_samples_alloc_array_and_samples(&out, NULL, enc->ch_layout.nb_channels,
                                           capacity, enc->sample_fmt, 0) < 0) return -1;
    int got = swr_convert(a->resampler, out, capacity,
                          decoded ? (const uint8_t **)decoded->extended_data : NULL, n);
    bool ok = got >= 0 && (!got || av_audio_fifo_write(a->fifo, (void **)out, got) == got);
    av_freep(&out[0]);
    av_freep(&out);
    if (!ok) return -1;
    if (a->skip > 0) {
      int trim = FFMIN(a->skip, av_audio_fifo_size(a->fifo));
      if (av_audio_fifo_drain(a->fifo, trim) < 0) return -1;
      a->cursor += trim;
      a->skip -= trim;
    }
  }
  while (av_audio_fifo_size(a->fifo) >= enc->frame_size || (!decoded && av_audio_fifo_size(a->fifo))) {
    int count = FFMIN(enc->frame_size, av_audio_fifo_size(a->fifo));
    AVFrame *frame = av_frame_alloc();
    if (!frame) return -1;
    frame->sample_rate = enc->sample_rate;
    frame->format = enc->sample_fmt;
    frame->nb_samples = m->fallbackAAC ? enc->frame_size : count;
    frame->pts = a->cursor;
    bool ok = av_channel_layout_copy(&frame->ch_layout, &enc->ch_layout) >= 0 &&
              av_frame_get_buffer(frame, 0) >= 0 &&
              av_audio_fifo_read(a->fifo, (void **)frame->extended_data, count) == count;
    if (ok && count < frame->nb_samples)
      av_samples_set_silence(frame->extended_data, count, enc->frame_size - count,
                             enc->ch_layout.nb_channels, enc->sample_fmt);
    if (ok) ok = encodeAudio(m, frame) >= 0;
    av_frame_free(&frame);
    if (!ok) return -1;
    a->cursor += enc->frame_size;
  }
  return decoded ? 0 : encodeAudio(m, NULL);
}

static int decodeAudio(JDVMux *m, const AVPacket *pkt) {
  AVCodecContext *dec = m->audioCodec.decoder;
  if (avcodec_send_packet(dec, pkt) < 0) return -1;
  AVFrame *frame = av_frame_alloc();
  if (!frame) return -1;
  int result;
  while ((result = avcodec_receive_frame(dec, frame)) == 0) {
    if (pushAudio(m, frame) < 0) { result = -1; break; }
    av_frame_unref(frame);
  }
  av_frame_free(&frame);
  if (result != AVERROR(EAGAIN) && result != AVERROR_EOF) return -1;
  return pkt ? 0 : pushAudio(m, NULL);
}

static const char *subtitleFormat(enum AVCodecID codec) {
  switch (codec) {
    case AV_CODEC_ID_HDMV_PGS_SUBTITLE: return "pgs";
    case AV_CODEC_ID_ASS:
    case AV_CODEC_ID_SSA: return "ass";
    case AV_CODEC_ID_WEBVTT: return "vtt";
    case AV_CODEC_ID_SUBRIP:
    case AV_CODEC_ID_TEXT: return "srt";
    default: return NULL;
  }
}

static const char *streamTag(const AVStream *stream, const char *key) {
  const AVDictionaryEntry *entry = av_dict_get(stream->metadata, key, NULL, 0);
  return entry && strnlen(entry->value, 1025) <= 1024 ? entry->value : "";
}

int jdv_open(JDVMux *m, const char *url, int audioIndex, int fallbackAAC, JDVInfo *info) {
  if (!info) return -1;
  *info = (JDVInfo){0};
  if (!m || !url || m->input || interrupted(m)) return -1;
  m->fallbackAAC = fallbackAAC != 0;
  AVFormatContext *input = m->input = avformat_alloc_context();
  if (!input) return -1;
  input->interrupt_callback = (AVIOInterruptCB){interrupted, m};
  input->max_analyze_duration = 1500000;
  input->probesize = 6 * 1024 * 1024;
  AVDictionary *opts = NULL;
  // Only the caller's one loopback MKV is admissible. Disable protocol
  // autodetection, environment proxies and external playlist formats.
  av_dict_set(&opts, "protocol_whitelist", "http,tcp", 0);
  av_dict_set(&opts, "http_proxy", "", 0);
  av_dict_set(&opts, "rw_timeout", "16000000", 0);
  const AVInputFormat *matroska = av_find_input_format("matroska");
  int rc = matroska ? avformat_open_input(&m->input, url, matroska, &opts) : -1;
  av_dict_free(&opts);
  // Preserve only the stage and numeric FFmpeg status. An interrupted
  // request is normal on Back and must not look like a source failure.
  if (rc < 0) {
    info->inputStage = 1;
    info->inputError = rc;
    return interrupted(m) ? -1 : -2;
  }
  if (input->nb_streams > 256) return -3;
  rc = avformat_find_stream_info(input, NULL);
  if (rc < 0) {
    info->inputStage = 2;
    info->inputError = rc;
    return interrupted(m) ? -1 : -2;
  }
  if (input->nb_streams > 256) return -3;
  int ordinal = 0;
  for (unsigned i = 0; i < input->nb_streams; ++i) {
    AVStream *s = input->streams[i];
    if (s->codecpar->codec_type == AVMEDIA_TYPE_VIDEO && !(s->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
      if (m->video) return -3;
      m->video = s;
    } else if (s->codecpar->codec_type == AVMEDIA_TYPE_AUDIO &&
               (s->index == audioIndex || (audioIndex < 0 && !m->audio))) {
      m->audio = s;
    } else if (s->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
      // Keep mpv's one-based ordinal, even across unsupported tracks. The
      // FFmpeg stream index is also needed for Jellyfin progress reports.
      ++ordinal;
      const char *format = subtitleFormat(s->codecpar->codec_id);
      if (!format) continue;
      m->captureSubtitle[i] = true;
      m->subtitles[m->subtitleCount++] = (JDVSubtitle){
        .stream = (int)i, .ordinal = ordinal, .codec = format,
        .preferred = !!(s->disposition & AV_DISPOSITION_DEFAULT),
        .language = streamTag(s, "language"), .title = streamTag(s, "title")
      };
    }
  }
  if (!m->video || configureVideo(m) < 0) return -4;
  if ((audioIndex >= 0 && !m->audio) || configureAudio(m) < 0) return -5;
  if (buildIndex(m) < 0) return -6;
  *info = (JDVInfo){
    .width = m->videoOut->width, .height = m->videoOut->height,
    .profile = m->profile, .level = config(m->videoOut)->dv_level,
    .fps = av_q2d(m->fps), .segments = m->segments, .boundaries = m->boundaries,
    .codec = m->codec,
    .sourceAudio = m->audio ? avcodec_get_name(m->audio->codecpar->codec_id) : "none",
    .subtitleCount = m->subtitleCount, .subtitles = m->subtitles,
    .audioConverted = m->audioCodec.encoder ? (m->fallbackAAC ? 2 : 1) : 0,
    .audioChannels = m->audioOut ? m->audioOut->ch_layout.nb_channels : 0,
    .audioRate = m->audioOut ? m->audioOut->sample_rate : 0,
    .audioFrame = m->audioCodec.encoder ? m->audioCodec.encoder->frame_size : 1024
  };
  return 0;
}


// The MKV video samples are length-prefixed. Never scan arbitrary bytes
// for start codes or edit an unrecognized interleaved stream.
static int rewritePicture(JDVMux *m, AVPacket *pkt) {
  if (av_packet_make_writable(pkt) < 0) return -1;
  int width = m->nalWidth, read = 0, write = 0, rpus = 0;
  while (read < pkt->size) {
    if (pkt->size - read < width + 2) return -1;
    unsigned len = 0;
    for (int i = 0; i < width; ++i) len = (len << 8) | pkt->data[read++];
    if (len < 2 || len > (unsigned)(pkt->size - read)) return -1;
    uint8_t *nal = pkt->data + read;
    read += len;
    if ((nal[0] & 128) || !(nal[1] & 7)) return -1;
    int type = nal[0] >> 1;
    if (type == 63) {
      if (m->profile != 7) return -1;
      continue;
    }
    if ((nal[0] & 1) || (nal[1] & 0xf8)) return -1;
    if (type == 62) {
      if (len < 25 || len > 8192 || nal[1] != 1 || nal[2] != 0x19) return -1;
      DoviRpuOpaque *rpu = dovi_parse_unspec62_nalu(nal, len);
      if (!rpu) return -1;
      const DoviRpuDataHeader *header = dovi_rpu_get_header(rpu);
      bool ok = header && header->guessed_profile == m->profile;
      if (header) dovi_rpu_free_header(header);
      if (ok && m->profile == 7) {
        const DoviData *out = dovi_convert_rpu_with_mode(rpu, 2) == 0
            ? dovi_write_unspec62_nalu(rpu) : NULL;
        ok = out && out->len >= 3 && out->len <= len && out->data[0] == 0x7c;
        if (ok) {
          len = (unsigned)out->len;
          memcpy(nal, out->data, len);
        }
        if (out) dovi_data_free(out);
      }
      dovi_rpu_free(rpu);
      if (!ok) return -1;
      ++rpus;
    }
    for (int j = width - 1; j >= 0; --j) pkt->data[write++] = len >> (8 * j);
    memmove(pkt->data + write, nal, len);
    write += len;
  }
  if (!write) return -1;
  av_shrink_packet(pkt, write);
  return rpus;
}

static int seekSegment(JDVMux *m, int index) {
  consume(&m->pictures, m->pictures.count);
  consume(&m->sound, m->sound.count);
  if (m->audioCodec.encoder) {
    closeAudio(&m->audioCodec);
    if (configureAudio(m) < 0) return -1;
    m->audioCodec.preroll = index > 0;
  }
  m->eof = false;
  // Give lossless audio decoders a random-access sync frame before the cut.
  int64_t us = m->boundaries[index];
  if (index && m->audioCodec.decoder) us -= 120000;
  int64_t ts = av_rescale_q(us + m->origin, JDV_US, m->video->time_base);
  return av_seek_frame(m->input, m->video->index, ts, AVSEEK_FLAG_BACKWARD);
}

// Some muxers round a cue and its SimpleBlock independently. Use the same
// tolerance when finding the cut and when checking the first access unit.
// A Matroska key flag may also be absent on a real HEVC random access point.
static bool isAccessPoint(const JDVMux *m, const AVPacket *pkt) {
  if (pkt->flags & AV_PKT_FLAG_KEY) return true;
  int pos = 0;
  while (pos <= pkt->size - m->nalWidth - 2) {
    unsigned len = 0;
    for (int i = 0; i < m->nalWidth; i++) len = (len << 8) | pkt->data[pos++];
    if (len < 2 || len > (unsigned)(pkt->size - pos)) return false;
    const uint8_t *nal = pkt->data + pos;
    int type = (nal[0] >> 1) & 63;
    if (type < 32) {
      return type >= 16 && type <= 21 && !(nal[0] & 0x81) && !(nal[1] & 0xf8) &&
             (nal[1] & 7) && len > 2 && (nal[2] & 0x80);
    }
    pos += len;
  }
  return false;
}

// Collect subtitle packets from the existing demux pass. This keeps bitmap
// tracks available without requesting a server-side extraction or burning
// captions into the video. Malformed captions cannot exhaust the video queue.
static void collectCue(JDVMux *m, const AVPacket *pkt, JDVSegment *s) {
  if (pkt->pts == AV_NOPTS_VALUE || pkt->size <= 0 || pkt->size > 2 * 1024 * 1024 ||
      s->cueBytes > 8 * 1024 * 1024 - pkt->size || s->cueCount >= JDV_MAX_CUES) return;
  AVStream *track = m->input->streams[pkt->stream_index];
  int64_t us = av_rescale_q(pkt->pts, track->time_base, JDV_US) - m->origin;
  if (us < -60000000 || us > m->input->duration + 1000000) return;
  int64_t length = av_rescale_q(pkt->duration, track->time_base, (AVRational){1, 1000});
  if (!s->cues) s->cues = av_calloc(JDV_MAX_CUES, sizeof(JDVCue));
  if (!s->cues) return;
  uint8_t *data = av_memdup(pkt->data, pkt->size);
  if (!data) return;
  s->cues[s->cueCount++] = (JDVCue){
    .stream = pkt->stream_index, .startMs = (int)(us / 1000),
    .durationMs = length > 0 && length <= 86400000 ? (int)length : 0,
    .bytes = data, .size = pkt->size
  };
  s->cueBytes += pkt->size;
}

static int readToBoundary(JDVMux *m, int index, int *pictures, int *audio, JDVSegment *s) {
  int64_t start = m->boundaries[index], end = m->boundaries[index + 1];
  bool last = index == m->segments - 1;
  Packets *v = &m->pictures, *a = &m->sound;
  AVPacket *pkt = av_packet_alloc();
  if (!pkt) return -1;
  int rc = -1, n = 0;
  for (int i = 0; i < 100000 && !interrupted(m); ++i) {
    for (; n < v->count; ++n) {
      if (!last && v->packets[n]->pts >= end - JDV_CUE_TOLERANCE_US &&
          (v->packets[n]->flags & AV_PKT_FLAG_KEY)) break;
    }
    bool videoReady = n < v->count || (last && m->eof);
    bool audioReady = !m->audio || m->eof || (a->count && a->packets[a->count - 1]->pts >= end);
    if (videoReady && audioReady) {
      if (n == 0 || !(v->packets[0]->flags & AV_PKT_FLAG_KEY)) { s->readStage = 1; break; }
      if (llabs(v->packets[0]->pts - start) > JDV_CUE_TOLERANCE_US) { s->readStage = 2; break; }
      int discard = 0;
      while (discard < a->count && a->packets[discard]->pts < start) ++discard;
      consume(a, discard);
      int k = 0;
      while (k < a->count && a->packets[k]->pts < end) ++k;
      if (m->audio && !k) { s->readStage = 3; break; }
      *pictures = n;
      *audio = k;
      rc = 0;
      break;
    }
    if (m->eof) { s->readStage = 4; break; }
    int result = av_read_frame(m->input, pkt);
    if (result == AVERROR_EOF) {
      m->eof = true;
      if (m->audioCodec.decoder && decodeAudio(m, NULL) < 0) { rc = -10; break; }
      continue;
    }
    if (result < 0) { s->readStage = 5; s->readStatus = result; break; }
    if (pkt->stream_index == m->video->index) {
      if (pkt->pts == AV_NOPTS_VALUE) { s->readStage = 6; break; }
      int64_t t = av_rescale_q(pkt->pts, m->video->time_base, JDV_US) - m->origin;
      if (t > end + 3000000) { s->readStage = 7; break; }
      if (isAccessPoint(m, pkt)) pkt->flags |= AV_PKT_FLAG_KEY;
      if (v->count || (t >= start - JDV_CUE_TOLERANCE_US && (pkt->flags & AV_PKT_FLAG_KEY))) {
        if (append(v, pkt, t) < 0) { s->readStage = 8; break; }
      }
    } else if (m->audio && pkt->stream_index == m->audio->index) {
      if (m->audioCodec.decoder) {
        if (decodeAudio(m, pkt) < 0) { rc = -10; break; }
      } else if (pkt->pts != AV_NOPTS_VALUE) {
        int64_t t = av_rescale_q(pkt->pts, m->audio->time_base, JDV_US) - m->origin;
        if (t >= start && append(a, pkt, t) < 0) { s->readStage = 9; break; }
      }
    } else if ((unsigned)pkt->stream_index < 256 && m->captureSubtitle[pkt->stream_index]) {
      collectCue(m, pkt, s);
    }
    av_packet_unref(pkt);
  }
  if (rc != 0) {
    s->queuedVideo = v->count;
    s->queuedAudio = a->count;
    if (v->count) {
      s->firstDelta = v->packets[0]->pts - start;
      s->lastDelta = v->packets[v->count - 1]->pts - end;
    }
    if (!s->readStatus && m->input->pb) s->readStatus = m->input->pb->error;
  }
  av_packet_free(&pkt);
  return rc;
}


// Each fragment is independently seekable. libavformat starts a fresh
// fragmented MP4 at zero, so place its decode time back on the VOD timeline.
static int locateFragment(uint8_t *data, int size, uint64_t time, int index) {
  int init = 0;
  bool timeSet = false, numberSet = false;
  for (int pos = 0; pos <= size - 8;) {
    uint32_t len = AV_RB32(data + pos);
    if (len < 8 || len > (uint32_t)(size - pos)) return -1;
    const uint8_t *type = data + pos + 4;
    if (!memcmp(type, "moof", 4)) {
      if (init || !pos) return -1;
      init = pos;
      pos += 8;
    } else if (!memcmp(type, "traf", 4)) {
      pos += 8;
    } else {
      if (!memcmp(type, "tfdt", 4)) {
        if (len != 20 || data[pos + 8] != 1 || timeSet) return -1;
        AV_WB64(data + pos + 12, time);
        timeSet = true;
      } else if (!memcmp(type, "mfhd", 4)) {
        if (len != 16 || numberSet) return -1;
        AV_WB32(data + pos + 12, index + 1);
        numberSet = true;
      } else if (!memcmp(type, "mdat", 4)) {
        return timeSet && numberSet && init ? init : -1;
      }
      pos += len;
    }
  }
  return -1;
}

static int compareTime(const void *a, const void *b) {
  int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
  return (x > y) - (x < y);
}

// Keep each edit's actual time. Rounding an absolute cue to a frame number
// can put the first DTS after the first PTS, even for simple IP-only video.
// With B pictures the ordered presentation times give us the decode slots.
// The packets themselves stay in their original decode order.
static int pictureTimeline(JDVMux *m, int count, AVRational tb, int64_t *slots) {
  Packets *q = &m->pictures;
  for (int i = 0; i < count; ++i) {
    int64_t pts = q->packets[i]->pts;
    if (pts < 0 || pts > m->input->duration + 3000000) return -1;
    slots[i] = av_rescale_q(pts, JDV_US, tb);
  }
  if (m->reorder) qsort(slots, count, sizeof(*slots), compareTime);
  if (!m->reorder && count < q->count) {
    slots[count] = av_rescale_q(q->packets[count]->pts, JDV_US, tb);
  } else {
    // A CRA may have leading pictures in the following fragment. Using its
    // own PTS for the previous frame's end would stretch that frame.
    slots[count] = slots[count - 1] + av_rescale_q(1, av_inv_q(m->fps), tb);
  }
  return 0;
}

static int fragment(JDVMux *m, int index, JDVSegment *s, bool video, int count) {
  AVFormatContext *f = NULL;
  int result = -1;
  uint8_t **data = video ? &s->video : &s->audio;
  int *size = video ? &s->videoSize : &s->audioSize;
  int *init = video ? &s->videoInit : &s->audioInit;
  Packets *q = video ? &m->pictures : &m->sound;
  AVCodecParameters *par = video ? m->videoOut : m->audioOut;
  if (!count || avformat_alloc_output_context2(&f, NULL, "mp4", NULL) < 0) return -1;
  AVStream *st = avformat_new_stream(f, NULL);
  if (!st || avcodec_parameters_copy(st->codecpar, par) < 0) goto done;
  st->time_base = (AVRational){1, video ? JDV_TIMESCALE : par->sample_rate};
  if (video) st->avg_frame_rate = m->fps;
  if (avio_open_dyn_buf(&f->pb) < 0) goto done;
  f->flags |= AVFMT_FLAG_CUSTOM_IO;
  // FFmpeg writes the Dolby configuration atom only at unofficial or lower.
  f->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
  av_opt_set(f->priv_data, "movflags",
             "frag_custom+empty_moov+default_base_moof+skip_trailer+write_colr", 0);
  av_opt_set(f->priv_data, "use_editlist", "0", 0);
  if (avformat_write_header(f, NULL) < 0) goto done;
  AVRational tb = st->time_base;
  int64_t slots[JDV_MAX_SAMPLES + 1];
  if (video && pictureTimeline(m, count, tb, slots) < 0) goto done;
  int64_t base = video ? slots[0] : av_rescale_q(q->packets[0]->pts, JDV_US, tb);
  int64_t delay = av_rescale_q(m->reorder, av_inv_q(m->fps), tb);
  int64_t samples = m->audioCodec.encoder ? m->audioCodec.encoder->frame_size : 1024;
  if (!video) {
    // Round the millisecond Matroska timestamps to the AAC/FLAC sample grid.
    base = ((base + samples / 2) / samples) * samples;
  }
  for (int i = 0; i < count; ++i) {
    AVPacket *pkt = q->packets[i];
    if (interrupted(m)) goto done;
    int64_t pts = av_rescale_q(pkt->pts, JDV_US, tb) - base;
    if (video) {
      int rpus = rewritePicture(m, pkt);
      if (rpus < 0) goto done;
      s->rpus += rpus;
      int64_t dts = slots[i] - base;
      int64_t next = slots[i + 1] - base;
      if (next <= dts || next - dts > JDV_TIMESCALE || pts + delay < dts - 100) goto done;
      pkt->dts = dts;
      pkt->pts = FFMAX(dts, pts + delay);
      pkt->duration = next - dts;
    } else {
      if (llabs(pts - i * samples) > samples) goto done;
      pkt->dts = pkt->pts = i * samples;
      pkt->duration = samples;
    }
    pkt->stream_index = 0;
    pkt->pos = -1;
    if (av_write_frame(f, pkt) < 0) goto done;
  }
  if (video && !s->rpus) goto done;
  if (av_write_frame(f, NULL) < 0 || av_write_trailer(f) < 0) goto done;
  *size = avio_close_dyn_buf(f->pb, data);
  f->pb = NULL;
  if (*size <= 0 || !*data) goto done;
  *init = locateFragment(*data, *size, base + (video ? 0 : delay), index);
  if (*init <= 0) goto done;
  if (video) {
    // Fail closed if the linked MOV muxer omitted the single-layer dvvC.
    bool valid = false;
    for (int pos = 4; pos <= *init - 9; ++pos) {
      const uint8_t *box = *data + pos;
      if (memcmp(box, "dvvC", 4)) continue;
      uint32_t length = AV_RB32(box - 4);
      if (length >= 13 && length <= (uint32_t)(*init - pos + 4) &&
          box[4] == 1 && (box[6] >> 1) == 8 && (box[7] & 7) == 5 &&
          (box[8] >> 4) == 1) { valid = true; break; }
    }
    if (!valid) goto done;
  }
  result = 0;
done:
  if (f->pb) {
    uint8_t *partial = NULL;
    avio_close_dyn_buf(f->pb, &partial);
    av_free(partial);
  }
  avformat_free_context(f);
  return result;
}

int jdv_read(JDVMux *m, int index, JDVSegment *s) {
  if (!m || !s || index < 0 || index >= m->segments || interrupted(m)) return -1;
  memset(s, 0, sizeof(*s));
  bool seek = index != m->next;
  s->sought = seek;
  m->next = -1;
  if (seek && seekSegment(m, index) < 0) return -7;
  int pictures, audio;
  int read = readToBoundary(m, index, &pictures, &audio, s);
  if (read < 0) {
    releaseCues(s);
    return interrupted(m) ? -1 : read == -10 ? -10 : -8;
  }
  int rc = -9;
  if (fragment(m, index, s, true, pictures) == 0) {
    rc = m->audio && fragment(m, index, s, false, audio) < 0 ? -10 : 0;
  }
  consume(&m->pictures, pictures);
  consume(&m->sound, audio);
  if (rc < 0) jdv_release_segment(s);
  else m->next = index + 1;
  return rc;
}
