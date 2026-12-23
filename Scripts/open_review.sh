#!/bin/bash
# Usage: open_review.sh "/absolute/path/cut.mp4" ["/absolute/path/cut.srt"]
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || ! -f "$1" || ! -r "$1" || ! -s "$1" ]]; then
    printf '请传入可读的审片视频，可另附同版 SRT 或 VTT。\n' >&2
    exit 64
fi
movie=$1
case "$movie" in /*) ;; *) movie="$PWD/$movie";; esac
case "$movie" in
    *.[mM][pP]4|*.[mM][oO][vV]|*.[mM]4[vV]|*.[mM][kK][vV]|*.[wW][eE][bB][mM]|*.[aA][vV][iI]|*.[mM][xX][fF]) ;;
    *) printf '请选择 MP4、MOV、M4V、MKV、WebM、AVI 或 MXF 视频。\n' >&2; exit 64;;
esac
subtitles=${2:-}
if [[ -n "$subtitles" ]]; then
    case "$subtitles" in /*) ;; *) subtitles="$PWD/$subtitles";; esac
    if [[ ! -s "$subtitles" || ! -f "$subtitles" || ! -r "$subtitles" ]]; then
        printf '传入的字幕不可用，请核对同版文件。\n' >&2
        exit 66
    fi
    case "$subtitles" in *.[sS][rR][tT]|*.[vV][tT][tT]) ;; *) printf '字幕需要 SRT 或 VTT 格式。\n' >&2; exit 64;; esac
fi
app="${WEIXUN_REVIEW_APP:-$HOME/Applications/微醺审片台.app}"
page="${WEIXUN_REVIEW_HTML:-}"
args=("$movie")
if [[ -n "$subtitles" ]]; then args+=("$subtitles"); fi
if [[ -x "$app/Contents/MacOS/WeixunReview" ]] && /usr/bin/open -a "$app" "${args[@]}"; then
    printf '已向微醺审片台发送打开请求，需核对片名和字幕。\n'
    exit 0
fi
if [[ -f "$page" && -r "$page" ]]; then
    for browser in "Google Chrome" "Microsoft Edge"; do
        if /usr/bin/open -a "$browser" "$page"; then
            printf '已打开备用网页版，请载入同版视频和字幕并保留原草稿。\n'
            exit 0
        fi
    done
fi
printf '无法打开应用。请检查 WEIXUN_REVIEW_APP 或安装位置。视频仍在 %s\n' "$movie" >&2
exit 69
