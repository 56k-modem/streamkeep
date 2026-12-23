"""Prune published stack releases and their associated GHCR versions."""

import json
import os
import re
import subprocess
import time
from datetime import date, datetime, timezone

IMAGES = ("streamkeep", "contact-sheets", "vcsi", "postproc-trigger")


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", path]))


def inventory(path):
    pages = json.loads(subprocess.check_output([
        "gh", "api", "--paginate", "--slurp", path + "?per_page=100"
    ]))
    return [item for page in pages for item in page]


def expired(releases, today, protected):
    versions = []
    for release in releases:
        tag = release["tag_name"]
        if release["draft"] or release["prerelease"] or release.get("immutable"):
            continue
        if not re.fullmatch(r"[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[1-9][0-9]*", tag):
            continue
        day, sequence = tag.rsplit(".", 1)
        try:
            day = date.fromisoformat(day.replace(".", "-"))
        except ValueError:
            continue
        versions.append((day, int(sequence), tag, release["id"]))

    keep = set(protected)
    buckets = set()
    for day, _, tag, _ in sorted(versions, reverse=True):
        age = (today - day).days
        if age < 30:
            keep.add(tag)
            continue
        if age < 90:
            bucket = day.isocalendar()[:2]
        elif age < 365:
            bucket = (day.year, day.month, "month")
        else:
            bucket = (day.year,)
        if bucket not in buckets:
            keep.add(tag)
            buckets.add(bucket)
    return {tag: rid for _, _, tag, rid in versions if tag not in keep}


def image_plan(packages, remove):
    for path, versions in packages.items():
        for version in versions:
            tags = set(version["metadata"]["container"]["tags"])
            if tags and tags.issubset(remove):
                yield f'{path}/{version["id"]}', tags


def report(message):
    print(message, flush=True)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(message, file=summary)


def main():
    apply = os.getenv("APPLY") == "true"
    repo = "repos/" + os.environ["GITHUB_REPOSITORY"]
    releases = inventory(repo + "/releases")
    protected = set(re.split(r"[,\s]+", os.getenv("PROTECTED_RELEASES", "")))
    protected.add(api(repo + "/releases/latest")["tag_name"])
    remove = expired(releases, datetime.now(timezone.utc).date(), protected)
    report("## Planned deletions" if apply else "## Dry run")
    report(f"{len(remove)} expired releases")
    if not remove:
        return

    owner = api(repo)["owner"]
    scope = "orgs" if owner["type"] == "Organization" else "users"
    packages = {}
    for image in IMAGES:
        path = f'{scope}/{owner["login"]}/packages/container/{image}'
        if (api(path).get("repository") or {}).get("id") != int(os.environ["GITHUB_REPOSITORY_ID"]):
            raise RuntimeError(f"Package is not linked to this repository: {image}")
        packages[path + "/versions"] = inventory(path + "/versions")

    tags = {item["name"] for item in inventory(repo + "/tags")}
    plan = list(image_plan(packages, remove))
    for tag, rid in remove.items():
        if tag in tags:
            plan.append((repo + "/git/refs/tags/" + tag, {tag}))
        plan.append((f"{repo}/releases/{rid}", {tag}))

    for path, names in plan:
        report(f'- `{path}` ({", ".join(sorted(names))})')
    if apply:
        # Keep release records until image and tag cleanup succeeds for retries.
        for path, names in plan:
            if "/versions/" in path:
                current = set(api(path)["metadata"]["container"]["tags"])
                if current != names:
                    raise RuntimeError(f"Image tags changed during cleanup: {path}")
            subprocess.run(["gh", "api", "--method", "DELETE", path], check=True)
            time.sleep(2)  # Pace writes during the initial backlog.
        report(f"\nCompleted {len(plan)} deletions.")


if __name__ == "__main__":
    main()
