#!/usr/bin/env python3
"""Unit tests for sync_ads_merge allowlist normalization, exclusion, and MIN_RULES guard."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from sync_ads_merge import main, merge_ads_rules  # noqa: E402


class SyncAdsAllowlistTest(unittest.TestCase):
    def _write(self, path: pathlib.Path, content: str) -> pathlib.Path:
        path.write_text(content, encoding="utf-8", newline="\n")
        return path

    def test_missing_allowlist_keeps_all_rules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            t = pathlib.Path(tmp)
            aw = self._write(t / "aw.list", "ad1.example.com\n+.tracker.test\n")
            hd = self._write(t / "hd.list", "ad2.example.com\nad1.example.com\n")
            out = t / "ads.yaml"
            stats = merge_ads_rules(aw, hd, out, 3, "aw://", "hd://", t / "missing.yaml")
            self.assertEqual(stats["excluded"], 0)
            self.assertEqual(stats["merged"], 3)
            self.assertIn("  - 'ad1.example.com'", out.read_text(encoding="utf-8"))

    def test_empty_payload_allowlist(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            t = pathlib.Path(tmp)
            aw = self._write(t / "aw.list", "ad1.example.com\n")
            hd = self._write(t / "hd.list", "ad2.example.com\n")
            allow = self._write(t / "ads-allowlist.yaml", "# comment\npayload: []\n")
            out = t / "ads.yaml"
            stats = merge_ads_rules(aw, hd, out, 2, "aw://", "hd://", allow)
            self.assertEqual(stats["excluded"], 0)
            self.assertEqual(stats["merged"], 2)

    def test_exact_and_suffix_allowlist_matching(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            t = pathlib.Path(tmp)
            aw = self._write(
                t / "aw.list",
                "\n".join(
                    [
                        "exact-keep.example.com",
                        "+.exact-keep.example.com",
                        "safe.example.org",
                        "sub.safe.example.org",
                        "+.safe.example.org",
                        "+.sub.safe.example.org",
                        "notsafe.example.org",
                        "*.safe.example.org",
                        "keep-me.net",
                    ]
                )
                + "\n",
            )
            hd = self._write(t / "hd.list", "Ad-Keep.Net\nexact-keep.example.com\n")
            allow = self._write(
                t / "ads-allowlist.yaml",
                (
                    "# comment\r\n"
                    "payload:\r\n"
                    "  - 'EXACT-KEEP.EXAMPLE.COM'  # exact only\r\n"
                    "  - '+.safe.example.org' # suffix\r\n"
                    "  # - 'keep-me.net'\r\n"
                ),
            )
            out = t / "ads.yaml"
            stats = merge_ads_rules(aw, hd, out, 3, "aw://", "hd://", allow)
            text = out.read_text(encoding="utf-8")
            # Excluded: exact-keep.example.com (exact only), safe.example.org, sub.safe.example.org,
            # +.safe.example.org, +.sub.safe.example.org, *.safe.example.org = 6
            self.assertEqual(stats["excluded"], 6)
            self.assertEqual(stats["merged"], 4)
            self.assertNotIn("  - 'exact-keep.example.com'", text)
            self.assertIn("  - '+.exact-keep.example.com'", text)
            self.assertNotIn("  - 'safe.example.org'", text)
            self.assertNotIn("  - 'sub.safe.example.org'", text)
            self.assertNotIn("  - '+.safe.example.org'", text)
            self.assertNotIn("  - '*.safe.example.org'", text)
            self.assertIn("  - 'notsafe.example.org'", text)
            self.assertIn("  - 'keep-me.net'", text)
            self.assertIn("  - 'ad-keep.net'", text)
            self.assertIn("excluded=6", text)

    def test_min_rules_checked_after_exclusion(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            t = pathlib.Path(tmp)
            aw = self._write(t / "aw.list", "a.com\nb.com\n")
            hd = self._write(t / "hd.list", "c.com\n")
            allow = self._write(t / "ads-allowlist.yaml", "payload:\n  - 'a.com'\n  - 'b.com'\n")
            with self.assertRaises(SystemExit) as ctx:
                merge_ads_rules(aw, hd, t / "ads.yaml", 2, "aw://", "hd://", allow)
            self.assertIn("excluded=2", str(ctx.exception))

    def test_main_accepts_optional_allowlist_and_help(self) -> None:
        self.assertEqual(main(["sync_ads_merge.py", "--help"]), 0)
        self.assertEqual(main(["sync_ads_merge.py", "a", "b", "1", "u1"]), 2)
        self.assertEqual(main(["sync_ads_merge.py", "a", "b", "1", "u1", "u2", "allow", "extra"]), 2)

        with tempfile.TemporaryDirectory() as tmp:
            t = pathlib.Path(tmp)
            self._write(t / "awavenue.list", "a.com\nb.com\n")
            self._write(t / "heidai-lite.list", "c.com\n")
            out_no_allow = t / "ads-no-allow.yaml"
            rc6 = main(["sync_ads_merge.py", str(t), str(out_no_allow), "2", "aw://", "hd://"])
            self.assertEqual(rc6, 0)
            text6 = out_no_allow.read_text(encoding="utf-8")
            self.assertIn("  - 'a.com'", text6)
            self.assertIn("  - 'b.com'", text6)
            self.assertIn("  - 'c.com'", text6)

            allow = self._write(t / "ads-allowlist.yaml", "payload:\n  - 'b.com'\n")
            out_with_allow = t / "ads-with-allow.yaml"
            rc7 = main(["sync_ads_merge.py", str(t), str(out_with_allow), "2", "aw://", "hd://", str(allow)])
            self.assertEqual(rc7, 0)
            text7 = out_with_allow.read_text(encoding="utf-8")
            self.assertIn("  - 'a.com'", text7)
            self.assertNotIn("  - 'b.com'", text7)
            self.assertIn("  - 'c.com'", text7)


if __name__ == "__main__":
    unittest.main()
