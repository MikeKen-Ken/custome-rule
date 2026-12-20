#!/usr/bin/env bash
# note: 将 c-*.yaml、games-cn.yaml、cn.yaml、trackerslist.yaml、ads.yaml 转为 domain .mrs；c-proc-*.list 原样发布
set -euo pipefail

export LC_ALL=C

CALLER_PWD="$PWD"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$ROOT"

resolve_caller_path() {
  local raw="$1"
  if [[ "$raw" == /* ]]; then
    printf '%s\n' "$raw"
  else
    printf '%s/%s\n' "$CALLER_PWD" "$raw"
  fi
}

if [[ -n "${MIHOMO:-}" ]]; then
  MIHOMO="$(resolve_caller_path "$MIHOMO")"
else
  MIHOMO="./mihomo"
fi
if [[ -n "${PUBLISH:-}" ]]; then
  PUBLISH="$(resolve_caller_path "$PUBLISH")"
else
  PUBLISH="./publish"
fi

if [[ ! -x "$MIHOMO" ]]; then
  echo "error: mihomo 不可执行: $MIHOMO" >&2
  exit 1
fi

if [[ "${SKIP_SYNC_ALL:-0}" != "1" ]]; then
  if [[ "${SKIP_SYNC_GAMES_CN:-0}" != "1" ]]; then
    bash "${SCRIPT_DIR}/sync-games-cn.sh"
  fi
  if [[ "${SKIP_SYNC_C_REAL_IP:-0}" != "1" ]]; then
    bash "${SCRIPT_DIR}/sync-c-real-ip.sh"
  fi
  if [[ "${SKIP_SYNC_CN:-0}" != "1" ]]; then
    bash "${SCRIPT_DIR}/sync-cn.sh"
  fi
  if [[ "${SKIP_SYNC_TRACKERSLIST:-0}" != "1" ]]; then
    bash "${SCRIPT_DIR}/sync-trackerslist.sh"
  fi
  if [[ "${SKIP_SYNC_ADS:-0}" != "1" ]]; then
    MIHOMO="$MIHOMO" bash "${SCRIPT_DIR}/sync-ads.sh"
  fi
fi

# 剥离 \r 以及行尾「空白（空格或 Tab）+ #」注释；整行 # 与空行原样保留
strip_trailing_comment() {
  local line="${1%$'\r'}"
  if [[ "$line" =~ ^[[:space:]]*# ]] || [[ "$line" =~ ^[[:space:]]*$ ]]; then
    printf '%s\n' "$line"
    return
  fi
  if [[ "$line" =~ ^([^#]*[^[:space:]#])[[:space:]]+# ]]; then
    line="${BASH_REMATCH[1]}"
  fi
  printf '%s\n' "$line"
}

write_stripped_file() {
  local src="$1" dest="$2"
  while IFS= read -r line || [[ -n "$line" ]]; do
    strip_trailing_comment "$line"
  done <"$src" >"$dest"
}

mkdir -p "$PUBLISH"
if [[ "${BUILD_MRS_CLEAN_PUBLISH:-1}" == "1" ]]; then
  rm -rf "${PUBLISH:?}"/*
fi

# Mihomo domain 规则行：+. / 精确域名 / 通配域名（排除注释与空行）
_domain_rule_re='^[[:space:]]*-[[:space:]]*["'\'']?[+.A-Za-z0-9*]'

shopt -s nullglob
for src in c-*.yaml games-cn.yaml cn.yaml trackerslist.yaml ads.yaml; do
  # 补丁模板，仅由 sync 脚本读取，不参与单独编译
  [[ "$src" == *.extra.yaml ]] && continue
  [[ ! -f "$src" ]] && continue
  base="${src%.yaml}"
  mrs="${PUBLISH}/${base}.mrs"
  publish_yaml="${PUBLISH}/${src}"
  list_out="${PUBLISH}/${base}.list"

  count=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ $_domain_rule_re ]] || continue
    count=$((count + 1))
  done <"$src"

  if [[ "$count" -eq 0 ]]; then
    echo "skip (no rules): $src"
    continue
  fi

  write_stripped_file "$src" "$publish_yaml"

  "$MIHOMO" convert-ruleset domain yaml "$publish_yaml" "$mrs"
  "$MIHOMO" convert-ruleset domain mrs "$mrs" "$list_out"
  write_stripped_file "$list_out" "${list_out}.tmp"
  mv "${list_out}.tmp" "$list_out"
  echo "built: $mrs ($count rules)"
done

for src in c-proc-*.list; do
  [[ -f "$src" ]] || continue
  write_stripped_file "$src" "${PUBLISH}/${src}"
  count=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*PROCESS-(NAME|PATH)(-WILDCARD|-REGEX)?, ]] || continue
    count=$((count + 1))
  done <"${PUBLISH}/${src}"
  echo "copied: $src ($count rules)"
done

echo "done. artifacts in $PUBLISH"
