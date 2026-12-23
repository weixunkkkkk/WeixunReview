#!/bin/bash
# Smoke test for the signed QA bundle only. Use a temporary directory for fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
source_clip=${1:-}
[[ "$source_clip" = /* && -f "$source_clip" ]] || { echo "请指定原生播放测试片的绝对路径" >&2; exit 64; }
app="$(cat build/last-1.txt)"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = studio.weixun.review.testing ]] || exit 65
root="$(mktemp -d /private/tmp/weixun-format-test.XXXXXXXX)"
printf '测试目录 %s\n' "$root"
sample() {
    local name=$1
    shift
    ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=320x180:rate=30:duration=1 \
        -f lavfi -i sine=frequency=440:sample_rate=48000:duration=1 -c:a aac -threads:v 1 "$@" "$root/$name"
}
sample source.mp4 -c:v libx264 -preset veryfast
ffmpeg -nostdin -loglevel error -i "$root/source.mp4" -c copy "$root/h264-mkv.mkv"
ffmpeg -nostdin -loglevel error -i "$root/source.mp4" -c copy "$root/h264-avi.avi"
sample vp9.webm -c:v libvpx-vp9 -speed 8 -deadline realtime -c:a libopus
sample mjpeg.avi -c:v mjpeg -pix_fmt yuvj422p -c:a pcm_s16le
ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=1280x720:rate=25:duration=1 \
    -f lavfi -i sine=frequency=440:sample_rate=48000:duration=1 -threads:v 1 -c:v mpeg2video \
    -pix_fmt yuv422p -b:v 5M -c:a pcm_s16le "$root/mpeg2.mxf"
ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=1920x1080:rate=30:duration=14 \
    -f lavfi -i sine=frequency=443:sample_rate=48000:duration=14 \
    -c:v libx264 -preset ultrafast -pix_fmt yuv420p -threads:v 2 -b:v 8M -g 60 -bf 2 -c:a aac -b:a 128k "$root/long.mkv"
if [[ $# = 2 ]]; then export REVIEW_FOUR="$2"; fi
REVIEW_SOURCE="$source_clip" REVIEW_FORMATS="$root" "$app/Contents/MacOS/WeixunReview"
