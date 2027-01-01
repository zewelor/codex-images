import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from select_images import ALL, affected, main, plan


class Selection(unittest.TestCase):
    dockerfile = Path("Dockerfile").read_text()

    def test_stages(self):
        for marker, expected in [
            ("FROM download AS ghidra", {"rea"}),
            ("FROM download AS jadx", {"rea"}),
            ("FROM debian:13-slim AS qemu-arm", {"rea"}),
            ("FROM full-packages AS full", {"full"}),
            ("FROM lean AS full-packages", {"full", "rea"}),
            ("FROM download AS engineering", ALL),
            ("FROM download AS codex-download", ALL),
            ("FROM download AS github-cli", ALL),
        ]:
            with self.subTest(marker=marker):
                self.assertIn(marker, self.dockerfile)
                changed = self.dockerfile.replace(marker, marker + "\nENV CHANGED=1", 1)
                self.assertEqual(affected(self.dockerfile, changed), expected)
                self.assertEqual(affected(changed, self.dockerfile), expected)
        renamed = self.dockerfile.replace("AS jadx", "AS new-stage")
        self.assertEqual(affected(self.dockerfile, renamed), ALL)

    @patch.dict(os.environ, IMAGE_REPOSITORY="ghcr.io/example/codex")
    @patch("select_images.subprocess.check_output", return_value=b"old index")
    def test_recovery(self, inspect):
        base = self.dockerfile
        rea = base.replace("ARG REA_VERSION=", "ARG REA_VERSION=1")
        self.assertEqual(plan({"README.md"}, base, base, {}), (set(), set()))
        pins = dict.fromkeys(ALL, "sha256:" + hashlib.sha256(b"old index").hexdigest())
        self.assertEqual(plan({"Dockerfile"}, base, rea, pins), ({"rea"}, {"rea"}))
        pins["full"] = "sha256:" + "0" * 64
        both = {"full", "rea"}
        self.assertEqual(plan({"Dockerfile"}, base, rea, pins), (both, both))
        self.assertEqual(plan(set(), base, base, pins), ({"full"}, {"full"}))
        inspect.side_effect = OSError("registry unavailable")
        with self.assertRaises(OSError):
            plan(set(), base, base, pins)
        self.assertEqual(
            plan({"Dockerfile", "entrypoint.sh"}, base, rea, {}), (ALL, ALL)
        )
        self.assertEqual(plan({"smoke-test.sh"}, base, base, {}), (ALL, set()))

    def test_missed_release_then_docs_push(self):
        # The previous push already contained the REA update, but catalog did not.
        with tempfile.TemporaryDirectory() as work:
            output = Path(work) / "outputs"
            env = {
                "GITHUB_EVENT_NAME": "push",
                "GITHUB_REF": "refs/heads/main",
                "PUSH_BEFORE": "previous",
                "GITHUB_OUTPUT": str(output),
            }
            pins = dict.fromkeys(ALL, "sha256:" + "1" * 64)
            trees = {
                "published:Dockerfile": self.dockerfile,
                "HEAD:Dockerfile": self.dockerfile.replace(
                    "ARG REA_VERSION=", "ARG REA_VERSION=1"
                ),
            }

            def read(*args):
                if args[0] == "rev-parse":
                    return "catalog-tip"
                if args[0] == "diff":
                    return (
                        "Dockerfile\0README.md"
                        if args[-2] == "published"
                        else "README.md"
                    )
                return trees[args[1]]

            with (
                patch.dict(os.environ, env),
                patch("select_images.git", read),
                patch("select_images.previous", return_value=("published", pins)),
                patch("select_images.subprocess.run") as exists,
                patch("select_images.drifted", return_value=[]),
            ):
                exists.return_value.returncode = 0
                main()
            result = dict(
                line.split("=", 1) for line in output.read_text().splitlines()
            )
            self.assertEqual(json.loads(result["verify"]), ["rea"])
            self.assertEqual(json.loads(result["release"]), ["rea"])
            self.assertEqual(set(json.loads(result["reuse"])), {"lean", "full"})


if __name__ == "__main__":
    unittest.main()
