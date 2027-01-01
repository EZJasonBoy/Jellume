#!/bin/sh
# Read-only. Filter on the device so URLs, account data and other apps' logs
# never reach the host. Compare the timestamps with the current playback.
set -eu
if [ "$#" != 0 ] && { [ "$#" != 2 ] || [ "$1" != "-s" ]; }; then
    echo "Usage: sh $0 [-s DEVICE]" >&2
    exit 2
fi
adb "$@" shell sh -s <<'DEVICE'
date "+%m-%d %T"
found=0
for pkg in app.altriayu.jellume app.altriayu.jellume.play app.altriayu.jellume.performance; do
    pid=$(pidof -s "$pkg" 2>/dev/null) || continue
    [ -n "$pid" ] || continue
    found=1
    echo "$pkg"
    dumpsys package "$pkg" | grep -Eo 'versionName=[0-9.]+([+][0-9]+)?' | head -1
    # Android TV 9 exposes the current OMX component under the owning PID.
    dumpsys media.resource_manager 2>/dev/null |
        sed -nE "/^ *Pid: $pid *$/,/^ *Pid: /s/^ *Name: ((OMX|c2)[.][a-zA-Z0-9_.-]+) *$/active=\\1/p" |
        grep -Ei '[.](video|dv|dolby|dovi|dvhe|hevc|avc|h265|h264|vp9|av1)[.]'
    echo "Recent decoder events (check playback time)"
    logcat -d --pid="$pid" -v time -s JellumeVideo flutter 2>/dev/null |
        sed -nE 's/^([0-9:-]+ [0-9:.]+).*JellumeVideo.*(backend=media3 mime=video\/dolby-vision decoder=[a-zA-Z0-9_.-]+ profile=(5|7|8) surface=SurfaceView firstFrame=true rpu=(true|false) bt2020Pq=(true|false)|backend=mpv fallback=[a-z]+|tvProfile=7 retry=8[.]1|audio=(rendered|advancing) mime=audio\/[a-zA-Z0-9._-]+ decoder=(ffmpeg|platform|unknown)|audio=retained reason=unsupported)$/\1 \2/p' |
        tail -10
    logcat -d --pid="$pid" -v time -s MediaCodec CCodec ACodec 2>/dev/null |
        sed -nE 's/^([0-9:-]+ [0-9:.]+).*string mime = "(video\/[a-zA-Z0-9._-]+)".*$/\1 mime=\2/p
                 s/^([0-9:-]+ [0-9:.]+).*(Created component \[|ComponentName: |,Component:|\[)((c2|omx|OMX)[.][A-Za-z0-9_.-]+).*/\1 codec=\3/p' |
        grep -Ei 'mime=video/|[.](dv|dolby|dovi|dvhe|hevc|avc|h265|h264|vp9|av1)[.]' |
        tail -6
done
if [ "$found" = 0 ]; then echo "Jellume is not running"; exit 1; fi
# Vendor builds vary. A missing layer or HDR flag is inconclusive.
layers=$(dumpsys SurfaceFlinger | grep "^layer:" |
    sed -nE 's/.*(app[.]altriayu[.]jellume([.](play|performance))?)\/.*format: *([A-Za-z0-9_]+) +dataspace: *(0x[0-9a-fA-F]+).*/\1  \4  \5/p' |
    sed -E 's/0x0?8810000$/&  sRGB (SDR)/;s/0x11[cC]60000$/&  BT.2020 PQ (HDR)/' | sort -u)
if [ -z "$layers" ]; then
    layers=$(dumpsys SurfaceFlinger |
        sed -nE '/^[[:space:]]*[+][[:space:]].*SurfaceView.*app[.]altriayu[.]jellume([.](play|performance))?\//,/dataspace=/s/.*size=\(([0-9 ,]+)\).*dataspace=([[:alnum:] .()_-]+),.*/SurfaceView  \1  \2/p' |
        sort -u)
fi
if [ -n "$layers" ]; then echo "Current Jellume layers"; echo "$layers"; else echo "Layer data unavailable"; fi
dumpsys display | grep -oE "mIsHdrLayerPresent=(true|false)" | sort -u
if getprop ro.build.characteristics | grep -qw tv; then
    # These timestamps are global. Match them to Jellume's own decoder.
    echo "Recent TV display events (all inputs)"
    logcat -d -v time -s DolbyVisionService 2>/dev/null |
        sed -nE 's/^([0-9:-]+ [0-9:.]+).*: (notifyConfigMessage 10, [0-9]+|showDoViToast|already hide!) *$/\1 \2/p' |
        tail -8
fi
echo "The display HDR flag is screen-wide. It cannot identify Dolby Vision."
DEVICE
