import unittest
from datetime import date
from unittest.mock import patch

import cleanup


def release(tag, **extra):
    return dict(tag_name=tag, id=1, draft=False, prerelease=False) | extra


class Retention(unittest.TestCase):
    def test_calendar_buckets(self):
        tags = [
            "2026.12.02.1", "2026.12.02.2",  # 29 days
            "2026.12.01.1", "2026.12.01.10", "2026.12.01.2",
            "2026.11.30.1", "2026.11.29.1",
            "2026.10.03.1", "2026.10.02.1", "2026.10.01.1",
            "2026.01.01.1", "2026.02.01.1", "2025.12.31.1", "2025.01.01.1",
        ]
        result = cleanup.expired(map(release, tags), date(2026, 12, 31), set())
        self.assertEqual(set(result), {
            "2026.12.01.1", "2026.12.01.2", "2026.11.30.1",
            "2026.10.01.1", "2025.01.01.1",
        })

    def test_exclusions(self):
        releases = [
            release("2020.12.01.1"), release("2020.01.01.1"),
            release("2020.02.30.1"), release("2020.02.01.0"), release("v1"),
            release("2020.03.01.1", draft=True),
            release("2020.04.01.1", prerelease=True),
            release("2020.05.01.1", immutable=True),
        ]
        self.assertFalse(cleanup.expired(releases, date(2026, 1, 1), {"2020.01.01.1"}))

    def test_shared_images(self):
        versions = [
            {"id": i, "metadata": {"container": {"tags": tags}}}
            for i, tags in enumerate([[], ["a", "latest"], ["b", "keep"], ["a", "b"]])
        ]
        self.assertEqual(list(cleanup.image_plan({"images": versions}, {"a", "b"})),
                         [("images/3", {"a", "b"})])

    @patch.dict("os.environ", GITHUB_REPOSITORY="owner/repo", GITHUB_REPOSITORY_ID="1",
                PROTECTED_RELEASES="", APPLY="false")
    @patch("cleanup.report")
    @patch("cleanup.time.sleep")
    @patch("cleanup.subprocess.run")
    def test_preview_and_apply(self, run, sleep, report):
        old = "2020.01.02.1"
        latest = "2020.01.01.1"
        image = {"id": 5, "metadata": {"container": {"tags": [old]}}}

        def inventory(path):
            if path.endswith("/releases"):
                return list(map(release, [old, latest, "2020.12.01.1"]))
            if path.endswith("/tags"):
                return [{"name": old}]
            return [image]

        def api(path):
            if path.endswith("/latest"):
                return release(latest)
            if path.endswith("/5"):
                return image
            return {"owner": {"type": "User", "login": "owner"}, "repository": {"id": 1}}

        with patch("cleanup.inventory", inventory), patch("cleanup.api", api):
            cleanup.main()
            run.assert_not_called()
            with patch.dict("os.environ", APPLY="true"):
                cleanup.main()
        paths = [call.args[0][-1] for call in run.call_args_list]
        self.assertEqual(paths, [
            f"users/owner/packages/container/{name}/versions/5" for name in cleanup.IMAGES
        ] + ["repos/owner/repo/git/refs/tags/" + old, "repos/owner/repo/releases/1"])
