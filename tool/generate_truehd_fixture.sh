#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=.tmp/fixture/truehd
mkdir -p "$dir"
ffmpeg -loglevel error -y -f lavfi -i 'color=size=160x90:rate=24' \
  -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 20 \
  -map 0:v -map 1:a -map 1:a -c:v libx264 -g 24 \
  -c:a:0 truehd -strict experimental -ac:a:0 6 -c:a:1 ac3 \
  -metadata:s:a:0 language=jpn -metadata:s:a:1 language=jpn "$dir/sample.mkv"
ffmpeg -loglevel error -y -i "$dir/sample.mkv" -map 0:v -map 0:a:0 \
  -c:v copy -c:a aac -ac 2 -hls_time 2 -hls_list_size 0 \
  -hls_segment_type mpegts -hls_segment_filename "$dir/seg%d.ts" "$dir/master.m3u8"

# Exercise original track order across the FFmpeg and platform renderers.
python3 - "$dir" <<'PY'
import base64, pathlib, re, sys, zlib
src = pathlib.Path('integration_test/support/dolby_vision_mkv.dart').read_text()
payload = ''.join(re.findall(r"'([A-Za-z0-9+/=]+)'", src))
(pathlib.Path(sys.argv[1]) / 'dv-source.mkv').write_bytes(zlib.decompress(base64.b64decode(payload)))
PY
ffmpeg -loglevel error -y -i "$dir/dv-source.mkv" \
  -f lavfi -i 'anullsrc=r=48000:cl=5.1' -t 8 \
  -map 0:v -map 1:a -map 0:a -map 0:s -c:v copy -c:s copy \
  -c:a:0 truehd -strict experimental -ac:a:0 6 -c:a:1 flac \
  -metadata:s:a:0 language=jpn -metadata:s:a:0 title='TrueHD 5.1' \
  -metadata:s:a:1 language=eng -metadata:s:a:1 title='FLAC 2.0' \
  -disposition:a:0 0 -disposition:a:1 default "$dir/dolby.mkv"

# A short edit moves the next 24 fps keyframe off the original frame grid.
# Both audio and video must retain the 35 ms gap, including after a seek.
python3 -B - "$dir" <<'PY'
from pathlib import Path
import sys
from tool.generate_pgs_fixture import _build_pgs_sup
_build_pgs_sup(Path(sys.argv[1]) / 'bitmap.sup', duration_sec=8)
PY
ffmpeg -loglevel error -y -i "$dir/dolby.mkv" -itsoffset 0.2 -i "$dir/bitmap.sup" \
  -map 0 -map 1:s -map 0:s:0 -c copy -c:s:2 ass \
  -metadata:s:s:1 language=chi -metadata:s:s:1 title='PGS' \
  -metadata:s:s:2 language=eng -metadata:s:s:2 title='ASS' \
  -bsf:v 'setts=ts=TS+35*gte(TS\,2000)' \
  -bsf:a 'setts=ts=TS+35*gte(TS\,2000)' "$dir/dolby-edit.mkv"
