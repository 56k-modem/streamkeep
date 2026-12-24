#!/usr/bin/env bash
# Offline regression tests. No Docker daemon or media files required.
set -euo pipefail
cd "$(dirname "$0")/.."
TMPDIR=$(mktemp -d)
export TMPDIR
export TS_FOLDER="$TMPDIR/input" JPG_FOLDER="$TMPDIR/output" PATH="$TMPDIR:$PATH"
mkdir "$TS_FOLDER" "$JPG_FOLDER"
cleanup() {
  if [[ -n ${watcher:-} ]]; then
    kill "$watcher" || true
    wait "$watcher" || true
  fi
  rm -rf "$TMPDIR"
}
trap cleanup EXIT

cat > "$TMPDIR/vcsi" <<'EOF'
#!/bin/bash
echo "$1" >> "$TMPDIR/videos"
touch "${!#}/${1##*/}.jpg"
# Simulate a recording finishing mid-pass.
rm -f "$TS_FOLDER/live.recording"
EOF
cat > "$TMPDIR/ffmpeg" <<'EOF'
#!/bin/bash
touch "${!#}"
EOF
cat > "$TMPDIR/sleep" <<'EOF'
#!/bin/bash
/bin/sleep 0.05
EOF
chmod +x "$TMPDIR"/{vcsi,ffmpeg,sleep}
touch "$TS_FOLDER"/{live.mp4,live.recording,twitch-12345678-1234-1234-1234-123456789abc.mp4}
touch -t 202501021200 "$TS_FOLDER/done clip.mp4"
exec 8<"$JPG_FOLDER"
flock 8
bash vcsi/vcsi-run.sh > "$TMPDIR/pass" &
pass=$!
wait_for() {
  for ((i=0; i<200; i++)); do
    if grep -q "$1" "$2"; then return; fi
    /bin/sleep 0.025
  done
  cat "$2"
  exit 1
}
wait_for 'waiting for processing lock' "$TMPDIR/pass"
[[ ! -e "$TMPDIR/videos" ]]
flock -u 8
wait "$pass"
name='Wubby - S25E010201 - done clip'
season="$TS_FOLDER/TV Shows/Wubby/Season 25"
[[ -f "$season/$name.mp4" && -f "$season/$name.jpg" && -f "$TS_FOLDER/live.mp4" ]]
[[ $(grep -vc 'done clip.mp4$' "$TMPDIR/videos") == 0 ]]
touch "$TS_FOLDER/live.recording"
bash vcsi/vcsi-run.sh --rescan >> "$TMPDIR/pass"
[[ $(wc -l < "$TMPDIR/videos") == 3 && -f "$season/$name.jpg" ]]
for variant in mobile desktop; do
  [[ -f "$JPG_FOLDER/$variant/$name.mp4.jpg" ]]
done

cat > "$TMPDIR/docker" <<'EOF'
#!/bin/bash
cd "$TMPDIR"
case "$1" in
  ps) echo streamlink-twitch ;;
  logs) echo 'Opening stream (test)' ;;
  inspect)
    if [[ ! -e offline ]]; then touch offline; echo false; else echo true; fi ;;
  exec)
    if [[ ! -e failed ]]; then touch failed; exit 42; fi
    if [[ ! -e scanning ]]; then
      touch scanning
      while [[ ! -e sent ]]; do /bin/sleep 0.01; done
    fi
    echo processed >> passes ;;
  events)
    if [[ ! -e disconnected ]]; then touch disconnected; exit 1; fi
    while [[ ! -e scanning ]]; do /bin/sleep 0.01; done
    echo 'die streamlink-kick'
    echo 'die streamlink-twitch'
    while ! grep -q 'streamlink-twitch ended' watcher; do /bin/sleep 0.01; done
    touch sent
    /bin/sleep 1 ;;
esac
EOF
chmod +x "$TMPDIR/docker"
bash postproc-trigger/watch-postproc.sh > "$TMPDIR/watcher" 2>&1 &
watcher=$!
wait_for 'successfully on attempt 1' "$TMPDIR/watcher"
for message in 'Opening stream' 'disconnected' 'unavailable' 'exit 42' 'attempt 3' 'streamlink-kick ended'; do
  grep -q "$message" "$TMPDIR/watcher"
done
[[ $(wc -l < "$TMPDIR/passes") == 2 ]]
echo 'Post-processing regression tests passed'
