#!/usr/bin/env bash
# 从一手活跃上游合并生成 cn.yaml：geolocation-cn (-gfw) + tld-cn + dnsmasq-china-list (-(gfw ∪ geolocation-!cn))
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
DNSMASQ_CHINA_URL="${DNSMASQ_CHINA_URL:-https://raw.githubusercontent.com/felixonmars/dnsmasq-china-list/master/accelerated-domains.china.conf}"
OUT_YAML="${OUT_YAML:-cn.yaml}"
MIN_RULES="${MIN_RULES:-50000}"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "${METACUBEX_GEOSITE_BASE}/geolocation-cn.list" -o "$tmpdir/geolocation-cn.list"
curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "${METACUBEX_GEOSITE_BASE}/tld-cn.list" -o "$tmpdir/tld-cn.list"
curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "${METACUBEX_GEOSITE_BASE}/gfw.list" -o "$tmpdir/gfw.list"
curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "${METACUBEX_GEOSITE_BASE}/geolocation-!cn.list" -o "$tmpdir/geolocation-not-cn.list"
curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 90 "$DNSMASQ_CHINA_URL" -o "$tmpdir/accelerated-domains.china.conf"

"$PYTHON" - "$tmpdir" "$OUT_YAML" "$MIN_RULES" "$METACUBEX_GEOSITE_BASE" "$DNSMASQ_CHINA_URL" <<'PY'
import pathlib
import re
import sys

tmpdir = pathlib.Path(sys.argv[1])
out_path = pathlib.Path(sys.argv[2])
min_rules = int(sys.argv[3])
base_url = sys.argv[4]
dnsmasq_url = sys.argv[5]

DOMAIN_RE = re.compile(r"^[a-z0-9*](?:[a-z0-9*-]*[a-z0-9*])?(?:\.[a-z0-9*](?:[a-z0-9*-]*[a-z0-9*])?)*$")
DNSMASQ_RE = re.compile(r"^server=/([^/]+)/")

FORBIDDEN_GFW_SAMPLES = (
    "mypikpak.com",
    "futunn.com",
    "moomoo.com",
    "itiger.com",
    "longbridgeapp.com",
    "binancezh.kim",
)


def parse_geosite_list(path: pathlib.Path) -> tuple[set[str], set[str]]:
    exact: set[str] = set()
    suffix: set[str] = set()
    for raw in path.read_text(encoding="utf-8").splitlines():
        s = raw.replace("\r", "").strip()
        if not s or s.startswith("#"):
            continue
        s = re.split(r"\s+#", s, maxsplit=1)[0].strip().lower()
        if not s:
            continue
        if s.startswith("+."):
            host = s[2:]
            if host and not host.startswith(".") and DOMAIN_RE.match(host):
                suffix.add(host)
        elif s.startswith("."):
            host = s[1:]
            if host and not host.startswith(".") and DOMAIN_RE.match(host):
                suffix.add(host)
        elif DOMAIN_RE.match(s):
            exact.add(s)
    return exact, suffix


def is_covered(host: str, exact_set: set[str], suffix_set: set[str]) -> bool:
    if host in exact_set or host in suffix_set:
        return True
    idx = host.find(".")
    while idx != -1:
        if host[idx + 1 :] in suffix_set:
            return True
        idx = host.find(".", idx + 1)
    return False


def is_covered_by_suffix_only(host: str, suffix_set: set[str], include_self: bool) -> bool:
    if include_self and host in suffix_set:
        return True
    idx = host.find(".")
    while idx != -1:
        if host[idx + 1 :] in suffix_set:
            return True
        idx = host.find(".", idx + 1)
    return False


geo_cn_exact, geo_cn_suffix = parse_geosite_list(tmpdir / "geolocation-cn.list")
tld_cn_exact, tld_cn_suffix = parse_geosite_list(tmpdir / "tld-cn.list")
gfw_exact, gfw_suffix = parse_geosite_list(tmpdir / "gfw.list")
not_cn_exact, not_cn_suffix = parse_geosite_list(tmpdir / "geolocation-not-cn.list")

if not (geo_cn_exact or geo_cn_suffix):
    raise SystemExit("error: geolocation-cn.list is empty")
if not (gfw_exact or gfw_suffix):
    raise SystemExit("error: gfw.list is empty")
if not (not_cn_exact or not_cn_suffix):
    raise SystemExit("error: geolocation-!cn.list is empty")

block_exact = gfw_exact | not_cn_exact
block_suffix = gfw_suffix | not_cn_suffix

dnsmasq_domains: set[str] = set()
dnsmasq_dropped = 0
for raw in (tmpdir / "accelerated-domains.china.conf").read_text(encoding="utf-8").splitlines():
    s = raw.replace("\r", "").strip()
    m = DNSMASQ_RE.match(s)
    if not m:
        continue
    host = m.group(1).strip().lstrip(".").lower()
    if not host or not DOMAIN_RE.match(host):
        continue
    if is_covered(host, block_exact, block_suffix):
        dnsmasq_dropped += 1
        continue
    dnsmasq_domains.add(host)

if not dnsmasq_domains:
    raise SystemExit("error: dnsmasq-china-list yielded 0 domains")

geo_cn_exact_clean = {h for h in geo_cn_exact if not is_covered(h, gfw_exact, gfw_suffix)}
geo_cn_suffix_clean = {h for h in geo_cn_suffix if not is_covered(h, gfw_exact, gfw_suffix)}
geo_cn_dropped = (len(geo_cn_exact) - len(geo_cn_exact_clean)) + (len(geo_cn_suffix) - len(geo_cn_suffix_clean))

# Merge suffix sets and exact sets, then collapse entries shadowed by a parent +.suffix
final_suffix = geo_cn_suffix_clean | tld_cn_suffix | dnsmasq_domains
final_exact = geo_cn_exact_clean | tld_cn_exact

collapsed_suffix = {
    h for h in final_suffix if not is_covered_by_suffix_only(h, final_suffix, include_self=False)
}
collapsed_exact = {
    h for h in final_exact if not is_covered_by_suffix_only(h, collapsed_suffix, include_self=True)
}

for sample in FORBIDDEN_GFW_SAMPLES:
    if is_covered(sample, collapsed_exact, collapsed_suffix):
        raise SystemExit(f"error: forbidden GFW sample leaked into cn.yaml: {sample}")

rules = sorted([f"+.{h}" for h in collapsed_suffix] + list(collapsed_exact))
if len(rules) < min_rules:
    raise SystemExit(f"error: cn rule count {len(rules)} < minimum threshold {min_rules}")

lines = [
    "# AUTO-GENERATED by scripts/sync-cn.sh — 请勿手改",
    f"# 上游: {base_url}/{{geolocation-cn,tld-cn}}.list + {dnsmasq_url}",
    f"# 差集排除: {base_url}/{{gfw,geolocation-!cn}}.list",
    "payload:",
]
lines.extend(f"  - '{item}'" for item in rules)
out_path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
print(
    f"sync-cn: {len(rules)} rule(s) -> {out_path} "
    f"(dnsmasq dropped={dnsmasq_dropped}, geo_cn gfw-dropped={geo_cn_dropped})"
)
PY
