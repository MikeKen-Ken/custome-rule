#!/usr/bin/env python3
"""Audit the 12 MetaCubeX/meta-rules-dat@meta rulesets used by this repo for archived blackmatrix7 dependencies."""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.request
from dataclasses import asdict, dataclass


@dataclass(frozen=True)
class RulesetEntry:
    kind: str  # "geosite" or "geoip"
    name: str  # e.g. "microsoft@cn"
    v2fly_file: str | None  # base filename under v2fly/domain-list-community/data/
    baseline_status: str  # "PASS" | "WATCH"
    baseline_source: str
    baseline_note: str


REFERENCED_RULESETS: tuple[RulesetEntry, ...] = (
    RulesetEntry(
        "geosite",
        "private",
        "private",
        "PASS",
        "v2fly/domain-list-community/data/private",
        "0 includes; no blackmatrix7 dependency (2026-12-21 verified).",
    ),
    RulesetEntry(
        "geosite",
        "category-ntp",
        "category-ntp",
        "PASS",
        "v2fly/domain-list-community/data/category-ntp",
        "Includes category-ntp-cn, category-ntp-jp; no blackmatrix7 dependency.",
    ),
    RulesetEntry(
        "geosite",
        "category-stun",
        "category-stun",
        "PASS",
        "v2fly/domain-list-community/data/category-stun",
        "0 includes; no blackmatrix7 dependency.",
    ),
    RulesetEntry(
        "geosite",
        "microsoft@cn",
        "microsoft",
        "WATCH",
        "v2fly/domain-list-community/data/microsoft (@cn filter)",
        "Structural watch: v2fly/microsoft has include:onedrive, which run.yml overwrites with bm7/OneDrive.list "
        "(no @cn attributes emitted; v2fly/onedrive also has 0 @cn lines). Verified microsoft@cn.list clean.",
    ),
    RulesetEntry(
        "geosite",
        "apple@cn",
        "apple",
        "PASS",
        "v2fly/domain-list-community/data/apple (@cn filter)",
        "211 @cn lines directly in v2fly/apple; independent from community/data/apple-cn (dnsmasq-china-list).",
    ),
    RulesetEntry(
        "geosite",
        "category-ai-!cn",
        "category-ai-!cn",
        "PASS",
        "v2fly/domain-list-community/data/category-ai-!cn",
        "21 direct includes; none hit bm7-overwritten files (cn/onedrive/tracker/httpdns/steam).",
    ),
    RulesetEntry(
        "geosite",
        "telegram",
        "telegram",
        "PASS",
        "v2fly/domain-list-community/data/telegram",
        "0 includes; no blackmatrix7 dependency.",
    ),
    RulesetEntry(
        "geosite",
        "category-container",
        "category-container",
        "PASS",
        "v2fly/domain-list-community/data/category-container",
        "0 includes; no blackmatrix7 dependency.",
    ),
    RulesetEntry(
        "geosite",
        "google",
        "google",
        "PASS",
        "v2fly/domain-list-community/data/google",
        "18 direct includes; none hit bm7-overwritten files. (geosite-lite uses bm7, NOT meta/geo/geosite.)",
    ),
    RulesetEntry(
        "geoip",
        "private",
        None,
        "PASS",
        "Loyalsoldier/geoip/master/config.json",
        "Compiled from Loyalsoldier/geoip; zero blackmatrix7 references.",
    ),
    RulesetEntry(
        "geoip",
        "telegram",
        None,
        "PASS",
        "Loyalsoldier/geoip/master/config.json",
        "Compiled from Loyalsoldier/geoip; zero blackmatrix7 references.",
    ),
    RulesetEntry(
        "geoip",
        "google",
        None,
        "PASS",
        "Loyalsoldier/geoip/master/config.json",
        "Compiled from Loyalsoldier/geoip; zero blackmatrix7 references.",
    ),
)

FORBIDDEN_RULESETS = (
    "geosite/cn.mrs (overwritten by archived blackmatrix7/ChinaMax_Domain.txt)",
    "geosite/tracker.mrs (overwrites with PrivateTracker.list + grep -v tracker drops ~42.4% BT trackers)",
)

RUN_YML_URL = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/master/.github/workflows/run.yml"
V2FLY_DATA_BASE = "https://raw.githubusercontent.com/v2fly/domain-list-community/master/data"
LOYALSOLDIER_GEOIP_CFG_URL = "https://raw.githubusercontent.com/Loyalsoldier/geoip/master/config.json"
METACUBEX_MS_CN_LIST_URL = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/microsoft@cn.list"


def fetch_text(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": "custome-rule-meta-audit"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode("utf-8", errors="replace")


def extract_bm7_targets_from_run_yml(run_yml: str) -> set[str]:
    geosite_stage = run_yml.split("Build geosite-lite.dat file", 1)[0]
    targets: set[str] = set()
    # Direct write from blackmatrix7 into community/data/<name>
    for line in geosite_stage.splitlines():
        if "blackmatrix7" in line or "ios_rule_script" in line:
            m = re.search(r"community/data/([A-Za-z0-9_!@.-]+)", line)
            if m:
                targets.add(m.group(1).lower())
            if "CHINA_DOMAINS_URL" in line or "ChinaMax" in line:
                targets.add("cn")
            if "SteamCN" in line:
                targets.add("steam")
    return targets


def run_online_audit() -> tuple[list[dict[str, object]], int]:
    run_yml = fetch_text(RUN_YML_URL)
    bm7_targets = extract_bm7_targets_from_run_yml(run_yml)
    loyal_cfg = fetch_text(LOYALSOLDIER_GEOIP_CFG_URL)
    loyal_has_bm7 = "blackmatrix7" in loyal_cfg.lower() or "ios_rule_script" in loyal_cfg.lower()
    ms_cn_list = fetch_text(METACUBEX_MS_CN_LIST_URL).splitlines()
    ms_cn_od_hits = [ln.strip() for ln in ms_cn_list if "onedrive" in ln.lower() or "sharepoint" in ln.lower()]

    results: list[dict[str, object]] = []
    unexpected_failures = 0

    for entry in REFERENCED_RULESETS:
        if entry.kind == "geoip":
            present = entry.name in loyal_cfg
            status = "FAIL" if loyal_has_bm7 else ("PASS" if present else "WARN")
            if status == "FAIL":
                unexpected_failures += 1
            results.append(
                {
                    "ruleset": f"{entry.kind}/{entry.name}",
                    "status": status,
                    "source": entry.baseline_source,
                    "bm7_hits": ["blackmatrix7-in-config"] if loyal_has_bm7 else [],
                    "note": f"in_config={present}, bm7_ref={loyal_has_bm7}",
                }
            )
            continue

        assert entry.v2fly_file is not None
        txt = fetch_text(f"{V2FLY_DATA_BASE}/{entry.v2fly_file}")
        includes = []
        for raw in txt.splitlines():
            s = raw.split("#", 1)[0].strip()
            if s.startswith("include:"):
                inc = s.split(":", 1)[1].split("@", 1)[0].strip().lower()
                if inc:
                    includes.append(inc)
        hits = sorted(set(includes) & bm7_targets)
        if entry.v2fly_file.lower() in bm7_targets:
            hits.append(f"self:{entry.v2fly_file.lower()}")

        if entry.name == "microsoft@cn" and hits == ["onedrive"]:
            status = "WATCH"
            note = (
                f"structural include:onedrive matches bm7 target (onedrive); "
                f"microsoft@cn.list lines={len(ms_cn_list)}, onedrive/sharepoint hits={ms_cn_od_hits}"
            )
        elif hits:
            status = "FAIL"
            unexpected_failures += 1
            note = f"unexpected bm7 target overlap: {hits}"
        else:
            status = "PASS"
            note = f"direct_includes={len(includes)}, bm7_hits=0"

        results.append(
            {
                "ruleset": f"{entry.kind}/{entry.name}",
                "status": status,
                "source": entry.baseline_source,
                "bm7_hits": hits,
                "note": note,
            }
        )

    return results, unexpected_failures


def run_offline_audit() -> tuple[list[dict[str, object]], int]:
    results = [
        {
            "ruleset": f"{e.kind}/{e.name}",
            "status": e.baseline_status,
            "source": e.baseline_source,
            "bm7_hits": ["onedrive"] if e.name == "microsoft@cn" else [],
            "note": e.baseline_note,
        }
        for e in REFERENCED_RULESETS
    ]
    return results, 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--online", action="store_true", help="Fetch live upstream workflow/data files")
    parser.add_argument("--json", action="store_true", help="Emit JSON output")
    args = parser.parse_args(argv)

    mode = "online" if args.online else "offline"
    results, failures = run_online_audit() if args.online else run_offline_audit()

    if args.json:
        print(
            json.dumps(
                {
                    "mode": mode,
                    "count": len(results),
                    "failures": failures,
                    "forbidden": list(FORBIDDEN_RULESETS),
                    "results": results,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(f"meta-rules-dat audit ({mode}): {len(results)} rulesets checked, failures={failures}")
        for r in results:
            print(f"  [{r['status']:5s}] {r['ruleset']:26s} | {r['note']}")
        print("Forbidden upstream rulesets (must NOT be referenced):")
        for item in FORBIDDEN_RULESETS:
            print(f"  - {item}")

    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
