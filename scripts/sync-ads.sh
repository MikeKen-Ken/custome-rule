#!/usr/bin/env bash
# 合并 AWAvenue-Ads-Rule + 217heidai/adblockfilters (lite) 原生 .mrs，解码去重后生成单文件 ads.yaml
# 由 build-mrs.sh 统一编译为单个 ads.mrs，保持桌面/Android 端 RULE-SET,ads,REJECT 开关 100% 兼容
set -euo pipefail

export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$ROOT"

MIHOMO="${MIHOMO:-./mihomo}"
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
AWAVENUE_MRS_URL="${AWAVENUE_MRS_URL:-https://raw.githubusercontent.com/TG-Twilight/AWAvenue-Ads-Rule/main/Filters/AWAvenue-Ads-Rule-Clash.mrs}"
HEIDAI_LITE_MRS_URL="${HEIDAI_LITE_MRS_URL:-https://raw.githubusercontent.com/217heidai/adblockfilters/main/rules/adblockmihomolite.mrs}"
OUT_YAML="${OUT_YAML:-ads.yaml}"
ADS_ALLOWLIST="${ADS_ALLOWLIST:-ads-allowlist.yaml}"
MIN_RULES="${MIN_RULES:-3000}"

if [[ ! -x "$MIHOMO" ]]; then
  echo "error: mihomo 不可执行: $MIHOMO" >&2
  exit 1
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "$AWAVENUE_MRS_URL" -o "$tmpdir/awavenue.mrs"
curl -fsSL --retry 3 --retry-all-errors --retry-delay 2 --max-time 60 "$HEIDAI_LITE_MRS_URL" -o "$tmpdir/heidai-lite.mrs"

"$MIHOMO" convert-ruleset domain mrs "$tmpdir/awavenue.mrs" "$tmpdir/awavenue.list"
"$MIHOMO" convert-ruleset domain mrs "$tmpdir/heidai-lite.mrs" "$tmpdir/heidai-lite.list"

"$PYTHON" "${SCRIPT_DIR}/sync_ads_merge.py" \
  "$tmpdir" "$OUT_YAML" "$MIN_RULES" "$AWAVENUE_MRS_URL" "$HEIDAI_LITE_MRS_URL" "$ADS_ALLOWLIST"
