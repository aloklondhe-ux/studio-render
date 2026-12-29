#!/usr/bin/env bash
# Steps of .circleci/config.yml. Same work as the three GitHub workflows.
#   studio.sh tools|engine|plan|runtime|work|join|slots
# This repo's build logs are public: the film/project name is replaced by *** in everything printed here.
set -euo pipefail

WORK=${STUDIO_WORK:-/tmp/studio}
CACHE=${STUDIO_CACHE:-/tmp/shortcache}
ENGINE=$WORK/engine
ENGINE_URL=${STUDIO_ENGINE_URL:-git@github.com:aloklondhe-ux/studio-engine.git}
KIND=${STUDIO_KIND:-}
NODES=${STUDIO_NODES:-1}
IDX=${CIRCLE_NODE_INDEX:-0}
TOTAL=${CIRCLE_NODE_TOTAL:-1}
SAFE='^(frame [0-9]+:|[0-9]+ of [0-9]+ frames|NOT COMPLETE|this Chrome)'
PASS=
J_film= J_project= J_ref= J_first= J_last= J_from= J_to= J_scale= J_workers= J_shorts= J_times= J_run=
mkdir -p "$WORK/out" "$WORK/ws"

die() { echo "ERROR: $*" >&2; exit 1; }
halt() { echo "$1"; circleci-agent step halt; exit 0; }

# Same passphrase as on GitHub, so the laptop's existing decrypt helpers still work.
load_key() {
  [ -n "${STUDIO_ENGINE_KEY_B64:-}" ] || die "STUDIO_ENGINE_KEY_B64 is not set in the project settings"
  PASS=$(printf '%s' "$STUDIO_ENGINE_KEY_B64" | base64 -d | tr -d '\r\n ' | sha256sum | cut -d' ' -f1)
}
enc() { PASS="$PASS" openssl enc -aes-256-cbc -pbkdf2 -salt -pass env:PASS -in "$1" -out "$2"; }
dec() { PASS="$PASS" openssl enc -d -aes-256-cbc -pbkdf2 -pass env:PASS -in "$1"; }

load_job() {
  local k v re
  [ -n "${STUDIO_JOB:-}" ] || die "the job parameter is empty"
  printf '%s' "$STUDIO_JOB" | PASS="$PASS" openssl enc -d -aes-256-cbc -pbkdf2 -a -A -pass env:PASS > "$WORK/job.txt" 2>/dev/null ||
    die "the job parameter does not decrypt with this key"
  while IFS='=' read -r k v || [ -n "$k" ]; do
    v=${v%$'\r'}
    if [ -z "$v" ]; then continue; fi
    case $k in
      film | project) re='^[A-Za-z0-9][A-Za-z0-9._-]*$' ;;
      ref) re='^[A-Za-z0-9][A-Za-z0-9._/-]*$' ;;
      first | last | workers | run) re='^[0-9]+$' ;;
      from | to | scale) re='^[0-9]+(\.[0-9]+)?$' ;;
      shorts) re='^[a-z0-9]{1,8}(,[a-z0-9]{1,8}){0,5}$' ;;
      times) re='^[a-z0-9]{1,8}=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z(,[a-z0-9]{1,8}=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)*$' ;;
      *) die "unknown key in the job parameter" ;;
    esac
    [[ $v =~ $re ]] || die "bad value for $k"
    printf -v "J_$k" '%s' "$v"
  done < "$WORK/job.txt"
  rm -f "$WORK/job.txt"
  case $J_ref in *..*) die "bad value for ref" ;; esac
}

need() { local k n; for k in "$@"; do n="J_$k"; [ -n "${!n}" ] || die "this kind of run needs '$k'"; done; }

require_inputs() {
  local k
  case $KIND in
    render) need project ;;
    stick) need film ref last ;; # the same inputs GitHub requires
    shorts-preview | shorts-render) need film ref shorts ;;
    shorts-check) need film ref shorts run ;; # film is what gets masked in the public log
    shorts-publish)
      need film ref shorts run times
      for k in ${J_shorts//,/ }; do
        [[ ,$J_times == *,$k=* ]] || die "publish needs a UTC time for every short: $k has none"
      done
      ;;
    *) die "unknown kind '$KIND'" ;;
  esac
}

# Everything printed goes through this.
scrub() {
  local name=${J_film:-$J_project}
  if [ -n "$name" ]; then sed -u -e "s/${name//./\\.}/***/g"; else cat; fi
}

apt_install() { sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" > /dev/null; }

cmd_tools() {
  sudo apt-get update -qq > /dev/null
  apt_install ffmpeg bc fontconfig fonts-liberation fonts-dejavu-core fonts-noto-color-emoji jq python3 python3-venv xz-utils \
    wget curl openssl openssh-client git
  echo "cpus: $(nproc)"
  ffmpeg -version | sed -n 1p
}

cmd_engine() {
  local filter=() dirs=()
  case $KIND in
    render) ;; # the whole engine
    stick | shorts-preview | shorts-render) dirs=("films/$J_film" tools/stick) ;;
    *) dirs=(tools/stick) ;;
  esac
  # GitHub's published ed25519 host key
  echo 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' > "$WORK/known_hosts"
  (umask 077; printf '%s' "$STUDIO_ENGINE_KEY_B64" | base64 -d | tr -d '\r' > "$WORK/key"
   if [ -n "$(tail -c1 "$WORK/key")" ]; then echo >> "$WORK/key"; fi)
  trap 'rm -f "$WORK/key"' EXIT
  export GIT_SSH_COMMAND="ssh -F /dev/null -i $WORK/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$WORK/known_hosts -o StrictHostKeyChecking=yes"
  rm -rf "$ENGINE"
  git init -q "$ENGINE"
  git -C "$ENGINE" remote add origin "$ENGINE_URL"
  if [ ${#dirs[@]} -gt 0 ]; then
    git -C "$ENGINE" sparse-checkout set --cone "${dirs[@]}"
    filter=(--filter=blob:none)
  fi
  git -C "$ENGINE" fetch -q --depth 1 "${filter[@]}" origin "${J_ref:-HEAD}"
  git -C "$ENGINE" checkout -q FETCH_HEAD
  if [ -n "$J_project" ] && [ ! -d "$ENGINE/projects/$J_project" ]; then die "no such project on that ref"; fi
  if [ -n "$J_film" ] && [ "$KIND" != shorts-check ] && [ "$KIND" != shorts-publish ] && [ ! -d "$ENGINE/films/$J_film" ]; then
    die "no such film on that ref"
  fi
  echo "engine at $(git -C "$ENGINE" rev-parse --short HEAD)"
}

# Same chunking as render.yml. Prints: chunks full frames fps total from to   ("-" for an open end)
render_plan() {
  P=projects/$J_project FROM=$J_from TO=$J_to N=$NODES I=$IDX python3 - << 'EOF'
import json, math, os
p = os.environ["P"]
cfg = json.load(open(f"{p}/config.json", encoding="utf-8"))
fps = cfg.get("fps", 24)
shots = json.load(open(f"{p}/story/shots.json", encoding="utf-8"))
end_s = max([s["end"] for s in shots.get("shots", [])] + [cfg.get("duration", 0)])
total = math.ceil(end_s * fps)
f0 = round(float(os.environ["FROM"]) * fps) if os.environ["FROM"] else 0
f1 = min(total, round(float(os.environ["TO"]) * fps)) if os.environ["TO"] else total
n = max(1, min(20, int(os.environ["N"]), math.ceil((f1 - f0) / (fps * 5))))
cuts = [f0 + round(i * (f1 - f0) / n) for i in range(n + 1)]
i = int(os.environ["I"])
a = f"{cuts[i] / fps:.6f}" if i < n else "-"
b = f"{cuts[i + 1] / fps:.6f}" if i < n and not (i == n - 1 and f1 == total) else "-"
full = "true" if (f0 == 0 and f1 == total) else "false"
print(n, full, f1 - f0, fps, total, a, b)
EOF
}

# Same chunking as stick.yml. Prints: chunks first last (of this container)
stick_plan() {
  A=${J_first:-0} B=$J_last N=$NODES I=$IDX python3 - << 'EOF'
import os
a, b, n, i = (int(os.environ[k]) for k in ("A", "B", "N", "I"))
n = max(1, min(20, n, b + 1 - a))
cuts = [a + round(j * (b + 1 - a) / n) for j in range(n + 1)]
print(n, cuts[i] if i < n else 0, cuts[i + 1] - 1 if i < n else 0)
EOF
}

# The Shorts this container handles.
my_shorts() {
  local i=0 k
  for k in ${J_shorts//,/ }; do
    if [ $((i % TOTAL)) -eq "$IDX" ]; then echo "$k"; fi
    i=$((i + 1))
  done
}

cmd_plan() {
  local n full frames fps total a b
  cd "$ENGINE"
  case $KIND in
    render)
      read -r n full frames fps total a b < <(render_plan)
      echo "$total frames at $fps fps; rendering $frames frames in $n chunks; full=$full"
      ;;
    stick)
      read -r n a b < <(stick_plan)
      echo "frames ${J_first:-0}-$J_last in $n chunks"
      ;;
    *)
      n=0
      for a in ${J_shorts//,/ }; do n=$((n + 1)); done
      echo "$n Shorts over $TOTAL containers"
      ;;
  esac
  if [ "$IDX" -ge "$n" ]; then halt "Container $IDX has nothing to do."; fi
}

node_install() {
  local d=$WORK/dl base=https://nodejs.org/dist/latest-v22.x f
  if command -v node > /dev/null && [[ $(node -v) == v22.* ]]; then return 0; fi
  mkdir -p "$d"
  curl -fsSL "$base/SHASUMS256.txt" -o "$d/SHASUMS256.txt"
  f=$(awk '/ node-v22\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$/ {print $2}' "$d/SHASUMS256.txt")
  [ -n "$f" ] || die "no Node 22 build listed"
  curl -fsSL "$base/$f" -o "$d/$f"
  (cd "$d" && grep " $f\$" SHASUMS256.txt | sha256sum -c - > /dev/null)
  sudo tar -xJf "$d/$f" -C /usr/local --strip-components=1
  hash -r
  echo "node $(node -v)"
}

chrome_install() {
  if ! command -v google-chrome > /dev/null; then
    mkdir -p "$WORK/dl"
    wget -q -O "$WORK/dl/chrome.deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
    apt_install "$WORK/dl/chrome.deb"
  fi
  google-chrome --version
}

cmd_runtime() {
  local f m
  cd "$ENGINE"
  node_install
  case $KIND in
    render)
      npm ci
      npx playwright install --with-deps chromium > /dev/null
      ;;
    stick)
      sudo mkdir -p /usr/local/share/fonts/film
      sudo cp tools/stick/fonts/*.ttf /usr/local/share/fonts/film/
      sudo cp tools/stick/fonts/99-film-fonts.conf /etc/fonts/conf.d/
      sudo fc-cache -f
      fc-match Georgia
      fc-match Arial
      chrome_install
      ;;
    *) # Shorts use the film's own Arial, Arial Black and Georgia
      echo ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true | sudo debconf-set-selections
      apt_install ttf-mscorefonts-installer
      sudo fc-cache -f > /dev/null
      for f in "Arial Black" Arial Georgia; do
        m=$(fc-match -f '%{family[0]}' "$f")
        echo "$f -> $m"
        [ "$m" = "$f" ] || die "font $f is missing"
      done
      chrome_install
      ;;
  esac
}

chrome_env() {
  CHROME=$(command -v google-chrome)
  export CHROME CHROME_FLAGS="--no-sandbox --disable-dev-shm-usage"
  LAB=/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf
}

work_render() {
  local n full frames fps total a b start args
  read -r n full frames fps total a b < <(render_plan)
  args=(--project "projects/$J_project" --from "$a" --out "$WORK/chunk.mp4" --workers "${J_workers:-3}")
  if [ "$b" != "-" ]; then args+=(--to "$b"); fi
  if [ "${J_scale:-1}" != "1" ]; then args+=(--scale "$J_scale"); fi
  start=$(date +%s)
  node render.mjs "${args[@]}" 2>&1 | grep -vE '^\s+[0-9]+/[0-9]+ frames' || true
  test -s "$WORK/chunk.mp4"
  echo "Chunk $IDX of $n: done in $(($(date +%s) - start))s"
  enc "$WORK/chunk.mp4" "$WORK/ws/chunk-$(printf %02d "$IDX").enc"
}

work_stick() {
  local n a b
  read -r n a b < <(stick_plan)
  chrome_env
  bash tools/stick/render-chunk.sh "$PWD/films/$J_film/film" "$a" "$b" "${J_workers:-4}" "$WORK/chunk.mp4" | tee "$WORK/out.txt"
  test -s "$WORK/chunk.mp4"
  echo "Chunk $IDX of $n: $(sed -n 's/^TIMING//p' "$WORK/out.txt")"
  enc "$WORK/chunk.mp4" "$WORK/out/stick-$(printf %05d "$a").enc"
}

short_log() { grep -vE '^[[{]| total [0-9]+$' "$1" | tail -15 | cut -c1-300; }

short_preview() { # uses K F R FROM THUMB
  local name f i=0 r n rows trow WIDE TALL
  mkdir -p "$R/w" "$R/t" "$R/lw" "$R/lt"
  run() { local size=$1; shift; FRAME_SIZE=$size node tools/stick/render-frames.mjs "$@" > "$R/log.txt" 2>&1 || { short_log "$R/log.txt"; exit 1; }; grep -E "$SAFE" "$R/log.txt" || true; }
  WIDE=$(awk '{print $2}' "$F/shorts/$K/wide.txt" | paste -sd,)
  TALL=$(awk -v a="$FROM" '{print $2-a}' "$F/shorts/$K/wide.txt" | paste -sd,),$THUMB
  run 1920x1080 "$PWD/$F/film" "$R/w" "$WIDE" 4 0.25
  run 1080x1920 "$PWD/$F/shorts/$K" "$R/t" "$TALL" 4 0.25
  while read -r name f; do
    i=$((i + 1)); r=$((f - FROM)); n=$(printf %03d $i)
    ffmpeg -nostdin -v error -y -i "$R/w/$(printf %05d "$f").png" -vf "drawgrid=w=60:h=ih:t=1:color=red@0.7,drawtext=fontfile=$LAB:text='$name  $f':x=66:y=4:fontsize=15:fontcolor=yellow:box=1:boxcolor=black@0.7" "$R/lw/$n.png"
    ffmpeg -nostdin -v error -y -i "$R/t/$(printf %05d $r).png" -vf "drawtext=fontfile=$LAB:text='$name  $r':x=4:y=4:fontsize=15:fontcolor=yellow:box=1:boxcolor=black@0.7" "$R/lt/$n.png"
  done < "$F/shorts/$K/wide.txt"
  rows=$(((i + 3) / 4)); trow=$(((i + 7) / 8))
  ffmpeg -v error -y -framerate 1 -i "$R/lw/%03d.png" -vf "tile=4x$rows:padding=4" -frames:v 1 "$R/look/wide.png"
  ffmpeg -v error -y -framerate 1 -i "$R/lt/%03d.png" -vf "tile=8x$trow:padding=4" -frames:v 1 "$R/look/tall.png"
  ffmpeg -v error -y -i "$R/t/$(printf %05d "$THUMB").png" "$R/look/thumb.png"
  echo "$i shot frames each way"
}

meas() {
  ffmpeg -nostats -hide_banner "$@" -f null - 2>&1 | python3 -c '
import re, sys
t = sys.stdin.read().split("Summary:")[-1]
i = float(re.search(r"I:\s+(-?[\d.]+) LUFS", t)[1]); p = float(re.search(r"Peak:\s+(-?[\d.inf]+) dBFS", t)[1])
print(i, p)'
}

short_render() { # uses K F R FROM TO N THUMB
  local B MP4 A0 A1 FO CUT I0 P0 G I1 P1 DUR VF got t0
  t0=$(date +%s)
  mkdir -p "$R/fr"
  FRAME_SIZE=1080x1920 node tools/stick/render-frames.mjs "$PWD/$F/shorts/$K" "$R/fr" all 4 1 > "$R/log.txt" 2>&1 || { short_log "$R/log.txt"; exit 1; }
  grep -E "$SAFE" "$R/log.txt" || true
  got=$(ls "$R/fr" | wc -l); echo "frames $got of $N in $(($(date +%s) - t0)) s"; [ "$got" -eq "$N" ]

  B=$R/bundle/$K; mkdir -p "$B/publish" "$B/output"
  cp "$F/shorts/$K/video.json" "$B/"; cp "$F/shorts/$K/publish/youtube-package.md" "$B/publish/"
  MP4=$B/output/$(jq -r .film "$F/shorts/$K/video.json")
  A0=$(echo "scale=6; $FROM/24" | bc); A1=$(echo "scale=6; $TO/24" | bc); FO=$(echo "scale=6; $N/24 - 0.4" | bc)
  CUT="atrim=start=$A0:end=$A1,asetpts=PTS-STARTPTS,afade=t=in:d=0.03,afade=t=out:st=$FO:d=0.4"
  read -r I0 P0 < <(meas -i "$F/audio.m4a" -af "$CUT,ebur128=peak=true")
  G=$(python3 -c "print(round(min(-14 - $I0, -1.5 - $P0), 2))")
  echo "cut: $I0 LUFS, true peak $P0 dBFS -> gain $G dB"
  ffmpeg -v error -y -framerate 24 -i "$R/fr/%05d.png" -i "$F/audio.m4a" \
    -filter_complex "[0:v]scale=out_color_matrix=bt709:out_range=tv[v];[1:a]$CUT,volume=${G}dB[a]" -map "[v]" -map "[a]" -frames:v "$N" \
    -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p \
    -c:a aac -b:a 256k -ar 48000 -movflags +faststart "$MP4"
  read -r I1 P1 < <(meas -i "$MP4" -af ebur128=peak=true)
  DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$MP4")
  VF=$(ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=nb_read_packets,width,height -of csv=p=0 "$MP4")
  echo "finished: $I1 LUFS, true peak $P1 dBFS, $DUR s, video $VF, $(stat -c %s "$MP4") bytes"
  python3 -c "import sys; i,p=$I1,$P1; sys.exit(0 if abs(i+14)<=1 and p<=-1 else 'loudness outside -14 +-1 LUFS / true peak -1')"
  ffmpeg -v error -y -i "$R/fr/$(printf %05d "$THUMB").png" -q:v 3 "$B/publish/thumbnail-upload.jpg"
  python3 tools/stick/clip-captions.py "$F/captions.srt" "$B/publish/captions-en.srt" "$A0" "$A1"
  ffmpeg -v error -y -i "$MP4" -vf "select='not(mod(n\,96))',scale=270:480,tile=8x2:padding=4" -frames:v 1 -fps_mode vfr "$R/look/sheet.png"
  ffmpeg -v error -y -i "$MP4" -filter_complex "showwavespic=s=1600x200:split_channels=1" -frames:v 1 "$R/look/wave.png"
  cp "$B/publish/thumbnail-upload.jpg" "$B/publish/captions-en.srt" "$R/look/"
  echo "thumbnail $(stat -c %s "$B/publish/thumbnail-upload.jpg") bytes"
  tar -C "$R/bundle" -cf "$R/short.tar" "$K"
}

work_shorts() {
  local K F=films/$J_film R FROM TO N THUMB
  chrome_env
  mkdir -p "$CACHE"
  # handoff to check/publish: they find this render by this job's number
  printf '%s' "${CIRCLE_BUILD_NUM:-0}-$IDX" > "$WORK/slot"
  for K in $(my_shorts); do
    R=$WORK/r/$K; rm -rf "$R"; mkdir -p "$R/look"
    echo "== $K"
    read -r FROM TO N THUMB < <(node -e '
      const fs = require("fs"), vm = require("vm"), c = { window: {} };
      vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), c);
      const s = c.window.SHORT, n = s.to - s.from, th = s.thumb ?? (s.from + (n >> 1));
      if (!(n > 0 && th >= s.from && th < s.to)) { console.error("bad from/to/thumb"); process.exit(1); }
      console.log(s.from, s.to, n, th - s.from);
    ' "$F/shorts/$K/config.js")
    echo "$N frames, $(python3 -c "print(f'{$N / 24:.2f}')") s"
    if [ "$KIND" = shorts-preview ]; then short_preview; else short_render; fi
    tar -C "$R" -cf "$R/look.tar" look
    enc "$R/look.tar" "$WORK/out/look-$K.enc"
    if [ -f "$R/short.tar" ]; then
      enc "$R/short.tar" "$WORK/out/short-$K.enc"
      cp "$WORK/out/short-$K.enc" "$CACHE/"
    fi
  done
  if [ "$KIND" = shorts-render ]; then echo "run = ${CIRCLE_BUILD_NUM:-0}   (give this to shorts-check and shorts-publish)"; fi
}

cmd_slots() {
  local i
  mkdir -p "$WORK/slots"
  for i in 0 1 2 3 4 5; do printf '%s' "$J_run-$i" > "$WORK/slots/$i"; done
}

post_one() { # K, mode
  local K=$1 at
  [ -f "$CACHE/short-$K.enc" ] || { echo "no render of $K found for run $J_run (the cache lasts 15 days)"; return 1; }
  rm -rf "$WORK/s"; mkdir -p "$WORK/s"
  dec "$CACHE/short-$K.enc" | tar -C "$WORK/s" -xf - && test -f "$WORK/s/$K/video.json" || return 1
  if [ "$2" = publish ]; then
    at=$(printf '%s\n' "${J_times//,/$'\n'}" | sed -n "s/^$K=//p" | sed -n 1p)
    python3 tools/stick/yt-short.py "$WORK/s/$K" post "$at" "$WORK/result.json"
  else
    python3 tools/stick/yt-short.py "$WORK/s/$K" check "$WORK/result.json"
  fi
}

work_post() {
  local K mode=${KIND#shorts-} fail=0 v
  for v in YT_CLIENT_ID YT_CLIENT_SECRET YT_REFRESH_TOKEN; do
    [ -n "${!v:-}" ] || die "$v is not set (context 'youtube')"
  done
  for K in ${J_shorts//,/ }; do # one at a time
    echo "== $K ($mode)"
    rm -f "$WORK/result.json"
    if ! post_one "$K" "$mode"; then fail=1; fi
    [ -f "$WORK/result.json" ] || echo '{"ok":false,"error":"no result"}' > "$WORK/result.json"
    enc "$WORK/result.json" "$WORK/out/result-$K.enc"
  done
  rm -rf "$WORK/s" "$WORK/result.json"
  [ "$fail" = 0 ] || die "at least one Short failed; see the result files"
}

cmd_work() {
  cd "$ENGINE"
  case $KIND in
    render) work_render ;;
    stick) work_stick ;;
    shorts-preview | shorts-render) work_shorts ;;
    *) work_post ;;
  esac
}

cmd_join() {
  local n full frames fps total a b P=projects/$J_project f d i files=()
  cd "$ENGINE"
  read -r n full frames fps total a b < <(render_plan)
  for ((i = 0; i < n; i++)); do
    f=$WORK/ws/chunk-$(printf %02d $i).enc
    [ -f "$f" ] || die "chunk $i of $n is missing"
    files+=("$f")
  done
  mkdir -p "$P/build" "$P/out" "$WORK/chunks"
  : > "$WORK/list.txt"
  for f in "${files[@]}"; do
    d=$WORK/chunks/$(basename "${f%.enc}").mp4
    dec "$f" > "$d"
    echo "file '$d'" >> "$WORK/list.txt"
  done
  ffmpeg -y -v error -f concat -safe 0 -i "$WORK/list.txt" -c copy -movflags +faststart "$P/build/video_silent.mp4"
  d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$P/build/video_silent.mp4")
  echo "Joined $n chunks: ${d}s of video"
  if [ "$full" = true ]; then
    python3 -m venv "$WORK/venv"
    "$WORK/venv/bin/pip" install -q numpy scipy
    PATH="$WORK/venv/bin:$PATH" python3 audio/mix.py --project "$P" --video "$P/build/video_silent.mp4"
    f=$(ls "$P"/out/*.mp4 | sed -n 1p)
    ffmpeg -hide_banner -i "$f" -vn -af ebur128=framelog=quiet -f null - 2>&1 | grep -E "I:|LRA:|Peak:" | tail -3 | sed 's/^/    /'
  fi
  f=$(ls "$P"/out/*.mp4 2> /dev/null | sed -n 1p || true); f=${f:-$P/build/video_silent.mp4}
  enc "$f" "$WORK/out/final.enc"
}

main() {
  local cmd=${1:-}
  case $cmd in
    tools) cmd_tools; return ;;
    engine | plan | runtime | work | join | slots) ;;
    *) die "unknown command '$cmd'" ;;
  esac
  load_key
  load_job
  require_inputs
  # the engine's own code (npm scripts, film pages, mixers) must not see the key or the job
  if [ "$cmd" != engine ]; then unset STUDIO_ENGINE_KEY_B64; fi
  unset STUDIO_JOB
  "cmd_$cmd" 2>&1 | scrub
}

main "$@"
