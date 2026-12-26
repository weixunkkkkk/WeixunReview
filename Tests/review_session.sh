#!/bin/bash
# Run the UI checks with synthetic video and subtitles in a temporary folder.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$(cat build/last-1.txt)"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = studio.weixun.review.testing ]] || exit 65
root="$(mktemp -d "${TMPDIR:-/tmp}/weixun-qa.XXXXXXXX")"
movie="$root/Demo.mp4"
printf '测试样片 %s\n' "$movie"
ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=1920x1080:rate=30:duration=18 \
    -f lavfi -i sine=frequency=440:sample_rate=48000:duration=18 \
    -c:v libx264 -pix_fmt yuv420p -threads:v 2 -preset ultrafast -crf 28 -g 60 -bf 2 -c:a aac "$movie"
cat > "$root/Demo.srt" <<'SRT'
1
00:00:00,000 --> 00:00:07,999
字幕匹配测试

2
00:00:08,000 --> 00:00:17,999
逐帧标注测试
SRT
unset REVIEW_ARCHIVE REVIEW_FORMATS REVIEW_FOUR REVIEW_DISPLAY
REVIEW_SOURCE="$movie" REVIEW_INTERACTIONS=1 "$app/Contents/MacOS/WeixunReview"
Tests/dual_playback.sh "$movie"
REVIEW_SOURCE="$movie" REVIEW_DISPLAY=check "$app/Contents/MacOS/WeixunReview"
REVIEW_SOURCE="$movie" REVIEW_DISPLAY=restore "$app/Contents/MacOS/WeixunReview"
