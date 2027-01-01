#!/usr/bin/env bash
# Host regression for DolbyMux's bounded packet queue. No media download.
set -euo pipefail
cd "$(dirname "$0")/.."

framework="${LIBDOVI_FRAMEWORK_DIR:-}"
if [[ -z "$framework" ]]; then
  for sdk in "$HOME"/Library/Developer/Xcode/DerivedData/Runner-*/SourcePackages/artifacts/mpvkit/Libdovi/Libdovi.xcframework/macos-arm64_x86_64; do
    if [[ -f "$sdk/Libdovi.framework/Headers/rpu_parser.h" ]]; then
      framework="$sdk"
      break
    fi
  done
fi
if [[ ! -f "$framework/Libdovi.framework/Headers/rpu_parser.h" ]]; then
  echo 'Set LIBDOVI_FRAMEWORK_DIR to the directory containing the macOS Libdovi.framework.' >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
flags=$(pkg-config --cflags --libs libavformat libavcodec libavutil libswresample)
clang -O1 -fsanitize=address,undefined -fno-sanitize-recover=all \
  -Iapple/DolbyMux -F "$framework" -framework Libdovi $flags -x objective-c - -o "$work/test" <<'OBJC'
#include <assert.h>
#include "DolbyMux.m"

int main(void) {
  JDVMux *mux = jdv_create();
  assert(mux);
  mux->profile = 7;
  mux->nalWidth = 4;
  Packets *queue = &mux->pictures;
  // One retained filler NAL and one discarded enhancement NAL per picture.
  const uint8_t base[] = {0, 0, 0, 3, 0x4c, 1, 0x80};
  const int enhancement = 256 * 1024;
  AVPacket *source = av_packet_alloc();
  assert(source && av_new_packet(source, sizeof(base) + 4 + enhancement) == 0);
  memcpy(source->data, base, sizeof(base));
  uint8_t *el = source->data + sizeof(base);
  AV_WB32(el, enhancement);
  el[4] = 0x7e;
  el[5] = 1;
  memset(el + 6, 0xff, enhancement - 2);

  // Leave the first picture of the next fragment in the queue. Across 12
  // fragments we remove 144 MiB, more than the 96 MiB live packet budget.
  assert(append(queue, source, 0) == 0);
  for (int part = 0; part < 12; ++part) {
    for (int i = 1; i <= 48; ++i) assert(append(queue, source, part * 48 + i) == 0);
    for (int i = 0; i < 48; ++i) {
      AVPacket *picture = queue->packets[i];
      assert(rewritePicture(mux, picture) == 0);
      assert(picture->size == sizeof(base) && !memcmp(picture->data, base, sizeof(base)));
    }
    consume(queue, 48);
    assert(queue->count == 1 && queue->bytes == source->size);
    assert(queue->packets[0]->pts == (part + 1) * 48);
  }
  // An unconsumed queue must still reject a genuinely over-budget write.
  while (queue->bytes <= JDV_MAX_BYTES - source->size) assert(append(queue, source, 0) == 0);
  assert(append(queue, source, 0) < 0);
  consume(queue, queue->count);
  assert(!queue->bytes && !queue->count);
  av_packet_free(&source);
  jdv_destroy(mux);
  puts("Profile 7 queue OK: 576 rewrites, 144 MiB discarded, live limit enforced");
  return 0;
}
OBJC
"$work/test"
