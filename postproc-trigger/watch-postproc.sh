#!/bin/bash
set -u

log() {
  echo "[watch-postproc] $(date '+%F %T') $*"
}

# Each pass scans the entire inbox. Clear the flag BEFORE starting so events
# during a pass schedule another one. Startup always requeues lost work.
pending=$(mktemp -d)/pending || exit 1
request_pass() {
  touch "$pending" || exit 1
}

process_pending() {
  local delay=5 attempt=0
  while true; do
    if [[ ! -e "$pending" ]]; then
      sleep 1
      continue
    fi
    rm -f "$pending"
    ((attempt++))
    if [[ $(docker inspect --format '{{.State.Running}}' vcsi) != true ]]; then
      log "vcsi unavailable (attempt $attempt)"
    elif docker exec vcsi /usr/local/bin/vcsi-run.sh; then
      log "vcsi finished successfully on attempt $attempt"
      attempt=0
      delay=5
      continue
    else
      log "vcsi exec failed (exit $?, attempt $attempt)"
    fi
    request_pass
    log "Retrying in ${delay}s"
    sleep "$delay"
    ((delay *= 2))
    ((delay > 60)) && delay=60
  done
}

declare -A followers=()
stop_logs() {
  local pid=${followers[$1]:-}
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    unset 'followers[$1]'
  fi
}

follow_logs() {
  local name=$1
  stop_logs "$name"
  log "Monitoring logs for $name"
  docker logs --follow --timestamps --since "$since" "$name" > >(
    while IFS= read -r line; do
      [[ "$line" == *"Opening stream"* ]] && echo "[watch-postproc] [$name] $line"
    done
  ) 2>&1 &
  followers[$name]=$!
}

process_pending &
worker=$!
cleanup() {
  kill "$worker" 2>/dev/null || true
  for name in "${!followers[@]}"; do stop_logs "$name"; done
  rm -f "$pending"
  rmdir "${pending%/*}"
}
trap cleanup EXIT
trap 'exit 0' TERM INT

while true; do
  # Replay events from before discovery to close the subscription gap.
  since=$(date +%s)
  log "Requesting catch-up pass and checking running recorders"
  request_pass
  if running=$(docker ps --format '{{.Names}}'); then
    while read -r name; do
      case "$name" in
        streamlink-twitch*|streamlink-kick*) follow_logs "$name" ;;
      esac
    done <<< "$running"
    log "Watching for recorder events"
    while read -r action name; do
      case "$name" in
        streamlink-twitch*|streamlink-kick*)
          case "$action" in
            start) follow_logs "$name" ;;
            die)
              log "$name ended - requesting vcsi pass"
              request_pass
              stop_logs "$name"
              ;;
          esac
          ;;
      esac
    done < <(docker events --since "$since" --filter type=container \
      --filter event=start --filter event=die \
      --format '{{.Action}} {{.Actor.Attributes.name}}')
    log "Docker event stream disconnected"
    for name in "${!followers[@]}"; do stop_logs "$name"; done
  else
    log "Docker recorder discovery failed"
  fi
  log "Reconnecting in 5s"
  sleep 5
done
