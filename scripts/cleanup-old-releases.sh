#!/usr/bin/env bash
# 清理历史 YYYYMMDDHHMM 格式的 GitHub Releases 与 Tags（默认 dry-run，不删除任何远端数据）
# 用法：
#   bash scripts/cleanup-old-releases.sh                   # 仅预览待删除数量与样本
#   bash scripts/cleanup-old-releases.sh --keep 1          # 预览（保留最新 1 个非 draft Release 及其对应 Tag）
#   bash scripts/cleanup-old-releases.sh --apply --keep 1  # 实际执行删除
set -euo pipefail

export LC_ALL=C

APPLY=0
KEEP=0
REPO="${REPO:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)
      APPLY=1
      shift
      ;;
    --keep)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "error: --keep requires a non-negative integer argument" >&2
        exit 2
      fi
      KEEP="$2"
      shift 2
      ;;
    --repo)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "error: --repo requires an owner/name argument" >&2
        exit 2
      fi
      REPO="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,6p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if ! [[ "$KEEP" =~ ^[0-9]+$ ]]; then
  echo "error: --keep must be a non-negative integer, got: $KEEP" >&2
  exit 2
fi

if [[ -z "$REPO" ]]; then
  REPO="$(gh repo view --json nameWithOwner --jq '.nameWithOwner')"
fi

echo "Repository: $REPO (mode=$([[ "$APPLY" -eq 1 ]] && echo APPLY || echo DRY-RUN), keep=$KEEP)"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

gh api --paginate "repos/${REPO}/releases?per_page=100" \
  --jq '.[] | select(.tag_name | test("^[0-9]{12}$")) | [.id, .tag_name, (.draft | tostring)] | @tsv' \
  | sort -k2,2r >"$tmpdir/releases.tsv"

gh api --paginate "repos/${REPO}/git/refs/tags" \
  --jq '.[].ref | sub("^refs/tags/"; "") | select(test("^[0-9]{12}$"))' \
  | sort -r >"$tmpdir/tags.txt"

# 以最新 KEEP 个非 draft Release 的 tag 名为配对保留集合；draft 与孤儿 tag 均进入待清理列表
awk -F'\t' -v keep="$KEEP" '$3 == "false" { count++; if (count <= keep) print $2 }' "$tmpdir/releases.tsv" >"$tmpdir/keep-tags.txt"

if [[ -s "$tmpdir/keep-tags.txt" ]]; then
  awk -F'\t' 'NR==FNR { k[$1]=1; next } !($3 == "false" && ($2 in k))' "$tmpdir/keep-tags.txt" "$tmpdir/releases.tsv" >"$tmpdir/releases-del.tsv"
  awk 'NR==FNR { k[$1]=1; next } !($1 in k)' "$tmpdir/keep-tags.txt" "$tmpdir/tags.txt" >"$tmpdir/tags-del.txt"
else
  cp "$tmpdir/releases.tsv" "$tmpdir/releases-del.tsv"
  cp "$tmpdir/tags.txt" "$tmpdir/tags-del.txt"
fi

rel_total="$(wc -l <"$tmpdir/releases.tsv" | tr -d ' ')"
tag_total="$(wc -l <"$tmpdir/tags.txt" | tr -d ' ')"
rel_del="$(wc -l <"$tmpdir/releases-del.tsv" | tr -d ' ')"
tag_del="$(wc -l <"$tmpdir/tags-del.txt" | tr -d ' ')"
keep_actual="$(wc -l <"$tmpdir/keep-tags.txt" | tr -d ' ')"

echo "Matched timestamp releases: $rel_total (paired keep: $keep_actual, will delete: $rel_del)"
echo "Matched timestamp tags:     $tag_total (paired keep: $keep_actual, will delete: $tag_del)"

if [[ "$rel_del" -gt 0 ]]; then
  echo "Sample releases to delete (first 5 / last 5):"
  head -n 5 "$tmpdir/releases-del.tsv" | sed 's/^/  /'
  if [[ "$rel_del" -gt 5 ]]; then
    echo "  ..."
    tail -n 5 "$tmpdir/releases-del.tsv" | sed 's/^/  /'
  fi
fi

if [[ "$tag_del" -gt 0 ]]; then
  echo "Sample tags to delete (first 5 / last 5):"
  head -n 5 "$tmpdir/tags-del.txt" | sed 's/^/  /'
  if [[ "$tag_del" -gt 5 ]]; then
    echo "  ..."
    tail -n 5 "$tmpdir/tags-del.txt" | sed 's/^/  /'
  fi
fi

if [[ "$APPLY" -ne 1 ]]; then
  echo "Dry-run complete. Re-run with --apply to actually delete the items listed above."
  exit 0
fi

while IFS=$'\t' read -r rel_id tag_name is_draft; do
  [[ -z "$rel_id" ]] && continue
  echo "Deleting release id=$rel_id tag=$tag_name draft=$is_draft"
  gh api -X DELETE "repos/${REPO}/releases/${rel_id}"
done <"$tmpdir/releases-del.tsv"

while IFS= read -r tag_name; do
  [[ -z "$tag_name" ]] && continue
  echo "Deleting tag=$tag_name"
  gh api -X DELETE "repos/${REPO}/git/refs/tags/${tag_name}"
done <"$tmpdir/tags-del.txt"

echo "Done. Deleted $rel_del release(s) and $tag_del tag(s)."
