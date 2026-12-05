#!/usr/bin/env bash
# 第二期实机演示（带剧情）：一个江左流民帅的崛起。需要 Godot 4.7、Python 3 + Pillow、ffmpeg；配乐另需 numpy + scipy。
#   client/tools/promo/make_story.sh [输出.mp4=~/Videos/liuminshuai_story.mp4]
#   同时输出竖版 <输出>_vertical.mp4
# 流程：prep_story.py 摆好各章的战局（存档 + 剿匪的战斗设置）→ 起离线服务器，逐段读档录制
#   （promo_story.tscn 用画出来的鼠标点真实的按钮；promo_battle.tscn 录 3D 战斗）→ compose.py 按 cut_story.json
#   剪辑、加字幕和章节卡 → music.py 配乐。录制时会开一个 1920×1080 的窗口：录制期间不要动它（点击和按键会被录进去）。
set -euo pipefail
here="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
client="$here/../.."
server="$client/../server"
out="${1:-$HOME/Videos/liuminshuai_story.mp4}"
work="${WORK:-$(mktemp -d)}"
port=8799
py=python3; [ -x "$server/.venv/bin/python" ] && py="$server/.venv/bin/python"
# 有 NVIDIA 驱动就用独显录（核显录 1080p 慢得多）
if [ -e /proc/driver/nvidia/version ]; then
  export __NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __VK_LAYER_NV_optimus=NVIDIA_only
fi
export WARLORDS_SAVE_DIR="$work/saves"
mkdir -p "$WARLORDS_SAVE_DIR"

printf '[display]\nwindow/size/viewport_width=1920\nwindow/size/viewport_height=1080\n' > "$client/override.cfg"
srv=""
cleanup() { rm -f "$client/override.cfg"; [ -n "$srv" ] && kill "$srv" 2>/dev/null || true; }
trap cleanup EXIT

rec() {   # rec 名字 场景 参数…
  rm -rf "$work/$1"; mkdir -p "$work/$1"
  godot --path "$client" --write-movie "$work/$1/f.png" --fixed-fps 30 "$2" -- "${@:3}" > "$work/$1.log" 2>&1
  echo "录好 $1：$(ls "$work/$1" | wc -l) 帧"
}
post() { curl -s --noproxy '*' -X POST -H 'Content-Type: application/json' -d "$2" "http://127.0.0.1:$port$1" > /dev/null; }

echo "准备各章战局…"
"$py" "$here/prep_story.py" "$server" "$work"

(cd "$server" && exec "$py" -m warlords.server --port $port --seed 3 --tier 0) > "$work/srv.log" 2>&1 &
srv=$!
until curl -s --noproxy '*' -o /dev/null "http://127.0.0.1:$port/state"; do sleep 0.2; done
S="--server=http://127.0.0.1:$port"
post /load '{"slot":"2"}';                rec realm  res://tools/promo/promo_story.tscn $S --story=realm
post /reset '{"seed":3,"tier":0}';         rec start  res://tools/promo/promo_story.tscn $S --story=start
post /load '{"slot":"1"}';                rec town   res://tools/promo/promo_story.tscn $S --story=town
post /load '{"slot":"2"}';                rec ferry  res://tools/promo/promo_story.tscn $S --story=ferry
post /load '{"slot":"3"}';                rec fealty res://tools/promo/promo_story.tscn $S --story=fealty
kill "$srv"; srv=""
rec hideout res://tools/promo/promo_battle.tscn --setup="$work/hideout.json" --auto --promo=hideout
rec field   res://tools/promo/promo_battle.tscn --setup=res://tools/promo/field.json --auto --promo=field
rec siege   res://tools/promo/promo_battle.tscn --setup=res://tools/promo/siege.json --auto --promo=siege

cut="$here/cut_story.json"
python3 "$here/compose.py" "$cut" "$work" "$work/silent.mp4"
python3 "$here/compose.py" "$cut" "$work" "$work/silent_v.mp4" --vertical
out_v="${out%.mp4}_vertical.mp4"
mkdir -p "$(dirname "$out")"
mpy="${MUSIC_PY:-python3}"
if "$mpy" -c "import numpy, scipy" 2>/dev/null; then
  len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$work/silent.mp4")
  "$mpy" "$here/music.py" "$work/bgm_raw.wav" "$len" "$cut"
  ffmpeg -y -loglevel error -i "$work/bgm_raw.wav" -af "highpass=f=32,loudnorm=I=-16:TP=-1.5:LRA=11" -ar 44100 "$work/bgm.wav"
  for pair in "silent.mp4:$out" "silent_v.mp4:$out_v"; do
    ffmpeg -y -loglevel error -i "$work/${pair%%:*}" -i "$work/bgm.wav" -map 0:v -map 1:a -c:v copy -c:a aac -b:a 192k \
      -shortest -movflags +faststart "${pair#*:}"
  done
else
  echo "没有 numpy/scipy，输出无配乐版本"
  mv "$work/silent.mp4" "$out"; mv "$work/silent_v.mp4" "$out_v"
fi
echo "横版：$out"
echo "竖版：$out_v"
[ -z "${WORK:-}" ] && rm -rf "$work"
