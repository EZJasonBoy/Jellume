#pragma once
#include <stdint.h>

// Each instance belongs to one original stream. Only cancellation may run
// concurrently with open or read. The other calls share a serial queue.
typedef struct JDVMux JDVMux;

typedef struct {
  int stream, ordinal, preferred;
  const char *codec, *language, *title;
} JDVSubtitle;

typedef struct {
  int stream, startMs, durationMs, size;
  uint8_t *bytes;
} JDVCue;

typedef struct {
  int width, height, profile, level, segments, audioChannels, audioRate;
  int audioConverted, audioFrame;
  int inputStage, inputError;
  double fps;
  const char *codec, *sourceAudio;
  int subtitleCount;
  const JDVSubtitle *subtitles;
  const int64_t *boundaries; // microseconds, including the end of the last segment
} JDVInfo;

typedef struct {
  uint8_t *video, *audio;
  int videoInit, videoSize, audioInit, audioSize, rpus;
  int readStage, readStatus, sought, queuedVideo, queuedAudio;
  int64_t firstDelta, lastDelta;
  int cueCount, cueBytes;
  JDVCue *cues;
} JDVSegment;

JDVMux *jdv_create(void);
int jdv_open(JDVMux *mux, const char *url, int audioIndex, int fallbackAAC, JDVInfo *info);
int jdv_read(JDVMux *mux, int index, JDVSegment *segment);
void jdv_release_segment(JDVSegment *segment);
void jdv_cancel(JDVMux *mux);
void jdv_destroy(JDVMux *mux);
