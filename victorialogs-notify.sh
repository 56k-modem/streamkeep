#!/bin/bash

victorialogs_notify() {
    if [[ -z "${VICTORIALOGS_URL:-}" ]]; then
        return 0
    fi

    if ! (
        set -o pipefail
        python3 -c '
import json
import sys

platform, event, recording_id, message = sys.argv[1:]
print(json.dumps({
    "application": "streamkeep",
    "platform": platform,
    "event": event,
    "streamer": "paymoneywubby",
    "recording_id": recording_id,
    "_msg": message,
}))
' "$1" "$2" "$3" "$4" | curl --silent --fail --max-time 5 \
            --header 'Content-Type: application/stream+json' \
            --data-binary @- --output /dev/null --url "$VICTORIALOGS_URL"
    ) 2>/dev/null; then
        printf 'Warning: VictoriaLogs delivery failed for %s %s\n' "$1" "$2" >&2
    fi
    return 0
}
