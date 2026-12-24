#!/usr/bin/env bash
# Check the resolved dependency graph without starting containers.
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose --env-file .env.example --profile testing config --format json | python3 -c '
import json
import sys

services = json.load(sys.stdin)["services"]
for name, dependency in {
    "vcsi": None,
    "vcsi-trigger": "vcsi",
    "streamlink-twitch": "vcsi-trigger",
    "streamlink-kick": "vcsi-trigger",
    "contact-sheets": None,
    "streamlink-test": None,
}.items():
    actual = services[name].get("depends_on", {})
    expected = {dependency: {"condition": "service_started", "required": True}} if dependency else {}
    if actual != expected:
        sys.exit(f"{name}: expected {expected}, got {actual}")

if services["streamlink-test"].get("profiles") != ["testing"]:
    sys.exit("streamlink-test must stay in the testing profile")
'
