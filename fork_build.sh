#!/usr/bin/env bash
# fork_build.sh — trigger .github/workflows/fork-build.yml on a fork.
#
# Interactive:
#   ./fork_build.sh
#
# Non-interactive:
#   ./fork_build.sh --platform macos-x64 --branch dev --version 0.2.719 --yes
#   ./fork_build.sh --platform all --branch dev --version 0.2.719 --watch --download dist
#
# Requires the GitHub CLI and `gh auth login`: https://cli.github.com/

set -euo pipefail
cd "$(dirname "$0")"

WORKFLOW=fork-build.yml
PLATFORMS="all macos-arm64 macos-x64 linux-x64 linux-arm64 windows-x64 windows-arm64"

die() { printf 'fork_build: %s\n' "$*" >&2; exit 1; }
warn() { printf 'fork_build: warning: %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: ./fork_build.sh [options]

Triggers .github/workflows/fork-build.yml and prints the run URL.

Options:
  --platform NAME   all | macos-arm64 | macos-x64 | linux-x64 | linux-arm64 |
                    windows-x64 | windows-arm64
  --branch NAME     Branch to build (default: the current branch)
  --version X.Y.Z   Version to bake in (default: VERSION from the selected branch)
  --repo OWNER/NAME Repository (default: the current GitHub repository)
  --watch           Wait for the run to finish
  --download DIR    Wait, then download the artifacts into DIR (implies --watch)
  --yes, -y         Do not ask for confirmation
  --help, -h        Show this help

Requires the GitHub CLI and `gh auth login`.
EOF
}

platform=""
branch=""
version=""
repo=""
watch=false
download_dir=""
assume_yes=false

while (($#)); do
  case "$1" in
    --platform)
      [ $# -ge 2 ] || die "--platform needs a value"
      platform="$2"; shift 2 ;;
    --branch)
      [ $# -ge 2 ] || die "--branch needs a value"
      branch="$2"; shift 2 ;;
    --version)
      [ $# -ge 2 ] || die "--version needs a value"
      version="$2"; shift 2 ;;
    --repo)
      [ $# -ge 2 ] || die "--repo needs a value"
      repo="$2"; shift 2 ;;
    --watch)
      watch=true; shift ;;
    --download)
      [ $# -ge 2 ] || die "--download needs a directory"
      download_dir="$2"; watch=true; shift 2 ;;
    --yes|-y)
      assume_yes=true; shift ;;
    --help|-h)
      usage; exit 0 ;;
    *)
      die "unknown option: $1 (try --help)" ;;
  esac
done

command -v gh >/dev/null 2>&1 || die "找不到 gh。安装 GitHub CLI: https://cli.github.com/"
gh auth status >/dev/null 2>&1 || die "gh 未登录，请先运行: gh auth login"

if [ -z "$repo" ]; then
  repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" \
    || die "无法识别当前仓库；请用 --repo OWNER/NAME 指定"
fi
case "$repo" in
  */*) ;;
  *) die "--repo 的格式应为 OWNER/NAME" ;;
esac
case "${repo#*/}" in
  */*) die "--repo 的格式应为 OWNER/NAME" ;;
esac

default_branch="$(gh repo view "$repo" --json defaultBranchRef --jq .defaultBranchRef.name 2>/dev/null || true)"
if [ -n "$default_branch" ]; then
  if ! gh api "repos/$repo/contents/.github/workflows/$WORKFLOW?ref=$default_branch" \
    --jq .name >/dev/null 2>&1; then
    warn "工作流 $WORKFLOW 不在默认分支 $default_branch 上；先提交并推送它，否则 GitHub 找不到。"
  fi
fi

branches="$(gh api "repos/$repo/branches?per_page=100" --paginate --jq '.[].name' 2>/dev/null \
  | sort -u || true)"
current_branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
if [ "$current_branch" = "HEAD" ]; then
  current_branch=""
fi

if [ -z "$branch" ]; then
  [ -t 0 ] || die "非交互模式请用 --branch 指定分支"
  printf '\n仓库: %s\n' "$repo"
  if [ -n "$branches" ]; then
    printf '分支:\n'
    i=0
    for b in $branches; do
      i=$((i + 1))
      printf '  %2d) %s\n' "$i" "$b"
    done
  fi
  default_choice="${current_branch:-$default_branch}"
  printf '选择分支 [默认: %s]（序号或名称）: ' "${default_choice:-?}"
  read -r input || die "读取分支失败"
  if [ -z "$input" ]; then
    branch="$default_choice"
  else
    case "$input" in
      *[!0-9]*) branch="$input" ;;
      *) branch="$(printf '%s\n' $branches | sed -n "${input}p")" ;;
    esac
  fi
  [ -n "$branch" ] || die "没有选择分支"
fi

git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "无效的分支名: $branch"
if [ -n "$branches" ] && ! printf '%s\n' "$branches" | grep -Fxq "$branch"; then
  die "分支 $branch 不存在于 $repo"
fi
if ! gh api "repos/$repo/contents/.github/workflows/$WORKFLOW?ref=$branch" \
  --jq .name >/dev/null 2>&1; then
  die "工作流 $WORKFLOW 不在分支 $branch 上；请先提交并推送它。"
fi

if [ -z "$platform" ]; then
  [ -t 0 ] || die "非交互模式请用 --platform 指定平台"
  case "$(uname -m)" in
    arm64|aarch64) default_platform=macos-arm64 ;;
    *) default_platform=macos-x64 ;;
  esac
  printf '\n平台:\n'
  i=0
  for p in $PLATFORMS; do
    i=$((i + 1))
    printf '  %2d) %s\n' "$i" "$p"
  done
  printf '选择平台 [默认: %s]（序号或名称）: ' "$default_platform"
  read -r input || die "读取平台失败"
  if [ -z "$input" ]; then
    platform="$default_platform"
  else
    case "$input" in
      *[!0-9]*) platform="$input" ;;
      *) platform="$(printf '%s\n' $PLATFORMS | sed -n "${input}p")" ;;
    esac
  fi
fi
case " $PLATFORMS " in
  *" $platform "*) ;;
  *) die "未知平台: $platform" ;;
esac

if [ -z "$version" ]; then
  default_version="$(gh api "repos/$repo/contents/VERSION?ref=$branch" \
    -H "Accept: application/vnd.github.raw" 2>/dev/null | tr -d '[:space:]' || true)"
  if [ -z "$default_version" ] && [ -f VERSION ]; then
    default_version="$(tr -d '[:space:]' < VERSION)"
  fi
  if [ -t 0 ]; then
    printf '\n版本号 [默认: %s]: ' "${default_version:-?}"
    read -r input || die "读取版本号失败"
    version="${input:-$default_version}"
  else
    version="$default_version"
  fi
fi
[ -n "$version" ] || die "没有版本号；请用 --version 指定"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?([+][0-9A-Za-z.-]+)?$ ]]; then
  die "版本号格式无效: $version"
fi

if ! $assume_yes; then
  [ -t 0 ] || die "非交互模式请加 --yes"
  printf '\n仓库: %s\n分支: %s\n平台: %s\n版本: %s\n工作流: %s\n' \
    "$repo" "$branch" "$platform" "$version" "$WORKFLOW"
  printf '开始构建? [Y/n] '
  read -r answer || answer=""
  case "$answer" in
    [nN]*) printf '已取消。\n'; exit 0 ;;
  esac
fi

# Runs created before this (with a minute of clock slack) belong to an earlier dispatch.
if date -u -v-1M +%Y-%m-%dT%H:%M:%SZ >/dev/null 2>&1; then
  since="$(date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)"
else
  since="$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%SZ)"
fi

printf '\n触发构建...\n'
gh workflow run "$WORKFLOW" --repo "$repo" --ref "$branch" \
  -f platform="$platform" -f version="$version" || die "触发失败"

# Wait for the run to appear and show its URL.
sleep 2
run_id=""
attempt=0
while [ "$attempt" -lt 10 ]; do
  attempt=$((attempt + 1))
  run_id="$(gh run list --repo "$repo" --workflow "$WORKFLOW" --branch "$branch" \
    --limit 10 --json databaseId,createdAt \
    --jq "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty" \
    2>/dev/null || true)"
  if [ -n "$run_id" ]; then
    break
  fi
  sleep 3
done

if [ -n "$run_id" ]; then
  printf '运行: https://github.com/%s/actions/runs/%s\n' "$repo" "$run_id"
else
  printf '运行页面: https://github.com/%s/actions/workflows/%s\n' "$repo" "$WORKFLOW"
fi

status=0
if $watch; then
  if [ -n "$run_id" ]; then
    printf '\n等待构建完成...\n'
    gh run watch "$run_id" --repo "$repo" --exit-status || status=$?
  else
    warn "没有找到运行记录；请到 Actions 页面查看。"
  fi
fi

if [ -n "$download_dir" ] && [ -n "$run_id" ] && [ "$status" -eq 0 ]; then
  mkdir -p "$download_dir"
  gh run download "$run_id" --repo "$repo" --dir "$download_dir" || status=$?
  if [ "$status" -eq 0 ]; then
    printf '产物已下载到 %s\n' "$download_dir"
  fi
fi

if [ "$status" -ne 0 ]; then
  printf '构建失败。\n' >&2
  exit "$status"
fi

if $watch && [ -n "$run_id" ]; then
  printf '构建成功。\n'
fi
