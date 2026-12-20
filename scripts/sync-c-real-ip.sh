#!/usr/bin/env bash
# 从 MetaCubeX/meta-rules-dat (v2fly) 游戏分类列表过滤 Steam real-ip 域名，合并补丁后生成 c-real-ip.yaml
set -euo pipefail

export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

resolve_python() {
  if [[ -n "${PYTHON:-}" ]]; then
    printf '%s\n' "$PYTHON"
    return 0
  fi
  for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "" >/dev/null 2>&1; then
      command -v "$cand"
      return 0
    fi
  done
  echo "error: no working python3/python interpreter found" >&2
  return 1
}
PYTHON="$(resolve_python)"
METACUBEX_GEOSITE_BASE="${METACUBEX_GEOSITE_BASE:-https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite}"
EXTRA_YAML="${EXTRA_YAML:-c-real-ip.extra.yaml}"
OUT_YAML="${OUT_YAML:-c-real-ip.yaml}"
MIN_RULES="${MIN_RULES:-40}"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

CN_GAME_SOURCES=(
  "category-games-cn.list"
  "category-games@cn.list"
  "category-game-platforms-download.list"
  "category-game-accelerator-cn.list"
)
# category-games-!cn 仅用于提取符合白名单正则的 Steam 下载/云存档/国内镜像域名，严禁混入其它非 Steam 域
EXTRA_STEAM_SOURCES=(
  "category-games-!cn.list"
)

for name in "${CN_GAME_SOURCES[@]}" "${EXTRA_STEAM_SOURCES[@]}"; do
  curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 \
    "${METACUBEX_GEOSITE_BASE}/${name}" \
    -o "${tmpdir}/${name}"
done

"$PYTHON" - "$tmpdir" "$EXTRA_YAML" "$OUT_YAML" "$MIN_RULES" "$METACUBEX_GEOSITE_BASE" <<'PY'
import pathlib
import re
import sys

tmpdir = pathlib.Path(sys.argv[1])
extra_path = pathlib.Path(sys.argv[2])
out_path = pathlib.Path(sys.argv[3])
min_rules = int(sys.argv[4])
base_url = sys.argv[5]

cn_sources = [
    "category-games-cn.list",
    "category-games@cn.list",
    "category-game-platforms-download.list",
    "category-game-accelerator-cn.list",
]
extra_steam_sources = ["category-games-!cn.list"]

STEAM_REAL_IP_ALLOW_RE = re.compile(
    r"steamcloud|steamugc|steampipe|steamcdn|steamcontent|steamchina|steamserver\.net|wmsjsteam|clngaa\.com|8686c\.com|qtlglb\.com|steam\.cdn\.",
    re.IGNORECASE,
)
DOMAIN_RE = re.compile(r"^[a-z0-9*](?:[a-z0-9*-]*[a-z0-9*])?(?:\.[a-z0-9*](?:[a-z0-9*-]*[a-z0-9*])?)*$")
YAML_ITEM_RE = re.compile(r"""^\s*-\s*(?:['"]([^'"]+)['"]|([^\s#]+))(?:\s*#.*)?\s*$""")


def normalize_entry(raw: str) -> str | None:
    s = raw.replace("\r", "").strip()
    if not s or s.startswith("#") or s == "payload:":
        return None
    s = re.split(r"\s+#", s, maxsplit=1)[0].strip()
    if not s:
        return None
    if ":" in s and not s.startswith("+."):
        prefix, rest = s.split(":", 1)
        p = prefix.strip().lower()
        if p in ("domain", "suffix", "domain-suffix"):
            s = "+." + rest.strip().lstrip(".")
        elif p in ("full", "exact"):
            s = rest.strip()
        else:
            return None
    s = s.lower()
    if s.startswith("+."):
        host = s[2:]
        if not host or host.startswith(".") or not DOMAIN_RE.match(host):
            return None
        return "+." + host
    if s.startswith("."):
        host = s[1:]
        if not host or host.startswith(".") or not DOMAIN_RE.match(host):
            return None
        return "+." + host
    if not DOMAIN_RE.match(s):
        return None
    return s


def is_covered_by_suffix(host: str, suffixes: set[str], include_self: bool) -> bool:
    if include_self and host in suffixes:
        return True
    idx = host.find(".")
    while idx != -1:
        parent = host[idx + 1 :]
        if parent in suffixes:
            return True
        idx = host.find(".", idx + 1)
    return False


entries: set[str] = set()
steam_matched = 0

for name in cn_sources + extra_steam_sources:
    text = (tmpdir / name).read_text(encoding="utf-8")
    valid_lines = 0
    for line in text.splitlines():
        norm = normalize_entry(line)
        if not norm:
            continue
        valid_lines += 1
        if STEAM_REAL_IP_ALLOW_RE.search(norm):
            entries.add(norm)
            steam_matched += 1
    if valid_lines == 0:
        raise SystemExit(f"error: upstream file yielded 0 valid rules: {name}")

if steam_matched == 0:
    raise SystemExit("error: 0 Steam domains matched across upstream game lists")

if extra_path.is_file():
    for line in extra_path.read_text(encoding="utf-8").splitlines():
        stripped = line.replace("\r", "")
        m = YAML_ITEM_RE.match(stripped)
        if not m:
            continue
        raw_val = m.group(1) if m.group(1) is not None else m.group(2)
        norm = normalize_entry(raw_val)
        if not norm:
            raise SystemExit(f"error: invalid domain entry in {extra_path}: {line!r}")
        entries.add(norm)

suffixes = {e[2:] for e in entries if e.startswith("+.")}
deduped: list[str] = []
for e in sorted(entries):
    if e.startswith("+."):
        if is_covered_by_suffix(e[2:], suffixes, include_self=False):
            continue
    else:
        if is_covered_by_suffix(e, suffixes, include_self=True):
            continue
    deduped.append(e)

if len(deduped) < min_rules:
    raise SystemExit(f"error: c-real-ip rule count {len(deduped)} < minimum threshold {min_rules}")

lines = [
    "# AUTO-GENERATED by scripts/sync-c-real-ip.sh — 请勿手改",
    f"# 上游: {base_url}/{{{','.join(cn_sources + extra_steam_sources)}}}",
    f"# 补丁: {extra_path}",
    "payload:",
]
lines.extend(f"  - '{item}'" for item in deduped)
out_path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
print(f"sync-c-real-ip: {len(deduped)} rule(s) (steam upstream matched {steam_matched}) -> {out_path}")
PY
