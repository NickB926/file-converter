#!/bin/bash
# Converts sample files to every format, checks the results, then photographs the window in use.
# Usage: mac/test.sh [format for the files in samples/]      Results land in mac/results.
set -uo pipefail
cd "$(dirname "$0")"
app="$PWD/build/File Converter.app/Contents/MacOS/FileConverter"
out="$PWD/results"; in="$out/test-input"; bad=0
rm -rf results; mkdir -p "$in"
fail() { echo "FAIL: $*"; bad=1; }
ff() { ffmpeg -hide_banner -loglevel error -nostdin -y "$@"; }

# Left half red, right half see-through; photo.jpg is stored sideways (EXIF orientation 6).
ff -f lavfi -i "color=red:s=301x201,format=rgba,geq=r=255:g=0:b=0:a='if(lt(X,150),255,0)'" -frames:v 1 "$in/see through é 100%.png"
ff -f lavfi -i testsrc=s=640x480 -frames:v 1 "$in/plain.jpg"
python3 - "$in" <<'P'
import sys
d = sys.argv[1]; j = open(d + "/plain.jpg", "rb").read()
t = bytes.fromhex("4578696600004d4d002a0000000800010112000300000001000600000000000000")
open(d + "/photo.jpg", "wb").write(j[:2] + b"\xff\xe1" + (len(t) + 2).to_bytes(2, "big") + t + j[2:])
P
sips -s format heic "$in/plain.jpg" --out "$in/iphone.heic" >/dev/null
ff -f lavfi -i testsrc=s=321x241:d=2 -f lavfi -i sine=d=2 -c:v libx264 "$in/clip.mp4"
ff -f lavfi -i testsrc=s=200x150:d=1 "$in/anim.gif"
ff -f lavfi -i sine=d=2 "$in/tone.wav"
echo junk > "$in/broken.png"
before=$(cat "$in"/* | md5)

run() { # format files...
  local f=$1; shift
  "$app" --to "$f" --out "$out/converted/$f" "$@" >"$out/$f.log" 2>&1
  local code=$?
  [ $code = 0 ] && rm "$out/$f.log" || { echo "$f: $code failed: $(cat "$out/$f.log")"; touch "$out/failed"; }
}
images=("$in/see through é 100%.png" "$in/photo.jpg" "$in/iphone.heic")
pids=()
for f in png jpg webp avif bmp gif tiff ico; do run $f "${images[@]}" & pids+=($!); done; wait "${pids[@]}"
for f in mp3 wav flac m4a ogg opus; do run $f "$in/clip.mp4" "$in/tone.wav" & done; wait
for f in mp4 mkv webm mov avi; do run $f "$in/clip.mp4" "$in/anim.gif" & done; wait
run gif "$in/clip.mp4"; run webp "$in/anim.gif"
[ -e "$out/failed" ] && { bad=1; rm "$out/failed"; }

pixel() { ffmpeg -loglevel error -nostdin -i "$1" -vf "format=rgba,crop=1:1:iw*$2:ih/2" -frames:v 1 -f rawvideo - | od -An -tu1 | xargs; }
near() { python3 -c 'import sys;a,b=(list(map(int,x.split())) for x in sys.argv[1:]);sys.exit(len(a)!=4 or any(abs(x-y)>6 for x,y in zip(a,b)))' "$1" "$2"; }
# Read formats back through the app itself, so transparency is checked both ways.
for f in png webp avif gif tiff ico; do
  "$app" --to png --out "$out/back/$f" "$out/converted/$f/see through é 100%.$f" >/dev/null || fail "$f can't be read back"
  p="$out/back/$f/see through é 100%.png"
  near "$(pixel "$p" 0.2)" "255 0 0 255" || fail "$f colour is $(pixel "$p" 0.2)"
  [ "$(pixel "$p" 0.8 | cut -d' ' -f4)" = 0 ] || fail "$f lost transparency: $(pixel "$p" 0.8)"
done
for f in jpg bmp; do near "$(pixel "$out/converted/$f/see through é 100%.$f" 0.8)" "255 255 255 255" || fail "$f background isn't white"; done
for f in png webp avif bmp; do
  size=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 "$out/converted/$f/photo.$f" | head -1)
  [ "$size" = 480,640 ] || fail "$f photo isn't upright: $size"
done
"$app" --to png --out "$out/back" "$in/broken.png" >/dev/null 2>&1 && fail "broken image was accepted"
FILECONVERTER_NO_FFMPEG=1 "$app" --to png --out "$out/back/plain" "$in/iphone.heic" >/dev/null || fail "images need ffmpeg"
[ "$before" = "$(cat "$in"/* | md5)" ] || fail "an original file changed"
[ -z "$(find "$out" -name '~*')" ] || fail "temporary files left behind"

# The user's own files, if any were put in samples/.
find ../samples -type f ! -name README.md ! -name '.*' -print0 | while IFS= read -r -d '' f; do
  "$app" --to "${1:-png}" --out "$out/your-files" "$f" || echo "your file could not be converted: $f"
done

mkdir -p "$out/screenshots"
"$app" --tour "$out/screenshots" "$in"/* & tour=$!
( sleep 60; kill $tour 2>/dev/null ) & guard=$!
wait $tour || fail "the window test crashed or hung"
kill $guard 2>/dev/null
for s in 1-empty 2-formats 3-search 4-converted; do [ -s "$out/screenshots/$s.png" ] || fail "no screenshot $s"; done

rm -rf "$out/back" "$out/screenshots/converted"
[ $bad = 0 ] && echo "All Mac checks passed" || { echo "Some Mac checks failed"; exit 1; }
