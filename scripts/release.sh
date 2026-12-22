#!/bin/bash
#
# 一键发版：回归 → 版本号 → 构建 → 草稿 GitHub Release（含 SHA256）→ 发布 Release → 最后更新清单。
#
# 为什么按「先发布 Release，最后推 latest.json」的顺序：
#  · downloadURL 指向 `releases/latest/download/AISnap.dmg`，只有 Release 正式发布后它才切到新 DMG。
#  · 若先推 latest.json 再建 Release，中途失败会让应用看到新版本号、下载到的却仍是旧 DMG（坏方向）。
#  · 反过来先发 Release、最后推清单，最坏情况只是新包已可下载而检查更新晚几分钟提示（安全方向）。
#  · 远端草稿已存在或已发布时重跑同版本会自动续跑对应阶段，而不是卡死在「版本号已相同」。
#
# 用法：
#   ./scripts/release.sh 0.2.0                       完整发版（先跑探针，含装到本机）
#   ./scripts/release.sh 0.2.0 --dry-run             只做前置检查，不改文件、不跑探针、秒级退出
#   ./scripts/release.sh 0.2.0 --notes "说明"        自定义 release 说明
#   ./scripts/release.sh 0.2.0 --no-install          不装到本机
#   ./scripts/release.sh 0.2.0 --skip-probes         跳过本地探针（CI 已跑过时使用）
#   ./scripts/release.sh 0.2.0 --no-push             只到本地提交为止（不建远端 release）
#
# `--dry-run` **不跑探针**：退出点之后的构建与发布一步都不会走到，跑一遍 165 秒的探针
# 也预演不到任何顺序逻辑。要单独跑回归就直接用 ./probes/run_all.sh。
#
set -euo pipefail

cd "$(dirname "$0")/.."

DMG_NAME="AISnap.dmg"
CHECKSUM_NAME="SHA256SUMS.txt"
MANIFEST="latest.json"
BUILD_SCRIPT="build.sh"
VERSION_FILE="Sources/Update/UpdateChecker.swift"

DO_INSTALL=1
DO_PUSH=1
DRY_RUN=0
SKIP_PROBES=0
NOTES=""

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
die()  { printf '\033[1;31m❌ %s\033[0m\n' "$1" >&2; exit 1; }
info() { printf '   %s\n' "$1"; }

# ── 0. 参数 ────────────────────────────────────────────────────────────

NEW_VERSION=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)    DRY_RUN=1 ;;
    --no-install) DO_INSTALL=0 ;;
    --no-push)    DO_PUSH=0 ;;
    --skip-probes) SKIP_PROBES=1 ;;
    --notes)      shift; NOTES="${1:-}" ;;
    -h|--help)    sed -n '2,30p' "$0"; exit 0 ;;
    -*)           die "未知参数：$1（可用：--dry-run / --no-install / --no-push / --skip-probes / --notes）" ;;
    *)            NEW_VERSION="$1" ;;
  esac
  shift
done

[ -n "$NEW_VERSION" ] || die "必须给出版本号，例如：./scripts/release.sh 0.2.0"
[[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || die "版本号格式应为 X.Y.Z（收到「${NEW_VERSION}」）"

# ── 1. 读现状与前置检查 ─────────────────────────────────────────────────

step "读取当前版本"

read_build_version() {
  grep -oE '^VERSION="[^"]+"' "$BUILD_SCRIPT" | head -1 | sed -E 's/.*"([^"]+)"/\1/'
}
read_code_version() {
  grep -oE 'bundledFallbackVersion[[:space:]]*=[[:space:]]*"[^"]+"' "$VERSION_FILE" \
    | head -1 | sed -E 's/.*"([^"]+)"/\1/'
}
read_manifest_version() {
  [ -f "$MANIFEST" ] || { echo ""; return; }
  python3 -c "import json;print(json.load(open('$MANIFEST')).get('version',''))" 2>/dev/null || echo ""
}

BUILD_VERSION="$(read_build_version)"
CODE_VERSION="$(read_code_version)"
MANIFEST_VERSION="$(read_manifest_version)"

info "build.sh VERSION              = $BUILD_VERSION"
info "bundledFallbackVersion        = $CODE_VERSION"
info "latest.json version           = ${MANIFEST_VERSION:-（无清单）}"
info "目标版本                      = $NEW_VERSION"

[ "$BUILD_VERSION" = "$CODE_VERSION" ] || die "build.sh 与代码兜底版本不一致，先修好再来"

# 支持上次在「版本号已改并提交」之后中断的续跑（BUILD_VERSION == NEW_VERSION）；
# 但不允许拿比当前更小的版本号降级发布。
python3 - "$BUILD_VERSION" "$NEW_VERSION" <<'PY' \
  || die "$NEW_VERSION 小于当前版本 $BUILD_VERSION（只允许递增或续跑同一版本）"
import sys
def parse(v): return [int(x) for x in v.split('.')]
sys.exit(0 if parse(sys.argv[2]) >= parse(sys.argv[1]) else 1)
PY

TOUCHED=("$BUILD_SCRIPT" "$VERSION_FILE" "$MANIFEST")
DIRTY="$(git status --porcelain -- "${TOUCHED[@]}")"
if [ "$DRY_RUN" != "1" ] && [ -n "$DIRTY" ]; then
  printf '\033[1;31m❌ 发版涉及的文件有未提交改动，先提交或恢复：\033[0m\n%s\n' "$DIRTY" >&2
  exit 1
fi

step "检查前置条件"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ "$BRANCH" = "master" ] || die "只在 master 上发版（当前：${BRANCH}）"
info "分支：master"

if [ "$DO_PUSH" = "1" ]; then
  command -v gh >/dev/null || die "找不到 gh（GitHub CLI）"
  FENG_TOKEN="$(gh auth token -u fengyong 2>/dev/null || true)"
  [ -n "$FENG_TOKEN" ] \
    || die "keyring 里没有 fengyong 的 gh 凭据：跑一次 gh auth login 并登录 fengyong"
  export GH_TOKEN="$FENG_TOKEN"
  GH_USER="$(gh api user --jq .login 2>/dev/null || echo '?')"
  [ "$GH_USER" = "fengyong" ] || die "gh 实际身份是 $GH_USER，不是 fengyong"
  info "gh 发版身份：$GH_USER"

  # 远端同名 release 只有「**已正式发布**且清单已是该版本」才真的没东西可发。
  # 草稿（isDraft=true）一律续传：上次可能停在上传附件或核对那一步，重跑就该接着走完。
  REMOTE_STATE="$(gh release view "v$NEW_VERSION" --json isDraft --jq .isDraft 2>/dev/null || echo missing)"
  if [ "$REMOTE_STATE" = "false" ] && [ "$MANIFEST_VERSION" = "$NEW_VERSION" ]; then
    die "v$NEW_VERSION 已正式发布且 latest.json 已是该版本，没有需要发版的内容"
  fi
  info "远端 release 状态：$REMOTE_STATE"
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
  if xcrun notarytool history --keychain-profile "${NOTARY_PROFILE:-AC_NOTARY}" >/dev/null 2>&1; then
    info "公证凭据就绪（${NOTARY_PROFILE:-AC_NOTARY}）—— 构建将产出 Notarized Developer ID 包"
  else
    info "⚠️  有 Developer ID 证书但没有公证凭据「${NOTARY_PROFILE:-AC_NOTARY}」，本次发版不会公证。"
  fi
else
  info "未检测到 Developer ID 证书 —— 本次产出自签名/ad-hoc 包，仅适合本机或受控内测分发"
fi

# dry-run：只做前置检查，不改文件、不跑测试、秒级退出。
# 退出点必须在**探针之前**：exit 0 之后的版本号改写、构建、Draft 上传、正式发布、
# 清单推送本来就一步都不会走到，所以把退出点挪到探针之后并不能「预演顺序与续跑逻辑」，
# 只会把每次 dry-run 变成强制跑一遍 165 秒的探针。要单独跑回归就直接用 ./probes/run_all.sh。
if [ "$DRY_RUN" = "1" ]; then
  step "dry-run：以上前置检查通过，未改动任何文件、未触碰远端、未跑探针"
  info "将执行：跑探针 → 改版本号并构建 → 草稿 Release + $CHECKSUM_NAME → 核对附件 → 正式发布 → 最后推 $MANIFEST"
  exit 0
fi

# ── 2. 先跑回归（在改动任何版本文件之前，失败不留下脏版本号）────────────

if [ "$SKIP_PROBES" != "1" ]; then
  step "运行离屏回归探针"
  ./probes/run_all.sh
else
  info "已按 --skip-probes 跳过本地探针"
fi

# ── 3. 准备发版说明与下一版清单（清单最后才写入仓库并推送）──────────────

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/aisnap-release.XXXXXX")"
MOUNT=""
cleanup() {
  [ -n "$MOUNT" ] && hdiutil detach "$MOUNT" -quiet 2>/dev/null || true
  rm -rf "$WORK_TMP"
}
trap cleanup EXIT
NEXT_MANIFEST="$WORK_TMP/latest.json"

if [ -z "$NOTES" ]; then
  PREV_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  if [ -n "$PREV_TAG" ]; then
    NOTES="$(git log --oneline "$PREV_TAG"..HEAD | sed 's/^[0-9a-f]* //' | head -20 || true)"
  fi
fi
[ -n "$NOTES" ] || NOTES="AISnap $NEW_VERSION"

python3 - "$MANIFEST" "$NEXT_MANIFEST" "$NEW_VERSION" "$NOTES" <<'PY'
import json, sys
src, dst, version, notes = sys.argv[1:5]
try:
    data = json.load(open(src))
except Exception:
    data = {"downloadURL": "https://github.com/fengyong/ai-snap/releases/latest/download/AISnap.dmg"}
data["version"] = version
data["notes"] = notes
with open(dst, "w") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

# ── 4. 改代码内版本号并构建 ─────────────────────────────────────────────

step "同步 build.sh 与 UpdateChecker.swift 版本号"
python3 - "$BUILD_SCRIPT" "$VERSION_FILE" "$NEW_VERSION" <<'PY'
import re, sys
build_sh, version_file, new = sys.argv[1:4]
p = open(build_sh).read()
p2 = re.sub(r'^VERSION="[^"]+"', f'VERSION="{new}"', p, count=1, flags=re.M)
assert p2 != p or f'VERSION="{new}"' in p, 'build.sh 版本替换失败'
open(build_sh, 'w').write(p2)
p = open(version_file).read()
p2 = re.sub(r'(bundledFallbackVersion\s*=\s*")[^"]+(")', rf'\g<1>{new}\g<2>', p, count=1)
assert p2 != p or new in p2, 'bundledFallbackVersion 替换失败'
open(version_file, 'w').write(p2)
PY

step "构建"
if [ "$DO_INSTALL" = "1" ]; then
  ./build.sh --install
else
  ./build.sh
fi

[ -f "$DMG_NAME" ] || die "构建结束但没有 $DMG_NAME"
shasum -a 256 "$DMG_NAME" > "$WORK_TMP/$CHECKSUM_NAME"
info "SHA256: $(awk '{print $1}' "$WORK_TMP/$CHECKSUM_NAME")"

# 校验 DMG 内包版本与 Gatekeeper
ATTACH_OUT="$(hdiutil attach "$DMG_NAME" -nobrowse -readonly)"
MOUNT="$(echo "$ATTACH_OUT" | grep -oE '/Volumes/.*' | head -1)"
[ -n "$MOUNT" ] && [ -d "$MOUNT/AISnap.app" ] || die "挂载 DMG 失败"
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw "$MOUNT/AISnap.app/Contents/Info.plist")"
[ "$APP_VERSION" = "$NEW_VERSION" ] || die "包内版本是 ${APP_VERSION}，不是 $NEW_VERSION"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
  spctl -a -vv -t exec "$MOUNT/AISnap.app" 2>&1 | grep -q "accepted" \
    || die "包内应用未通过 Gatekeeper —— 检查公证/staple 日志"
fi
hdiutil detach "$MOUNT" -quiet
MOUNT=""

# ── 5. 提交代码版本号（不含 latest.json）并推 master ─────────────────────

step "提交并推送代码版本号"
git add "$BUILD_SCRIPT" "$VERSION_FILE"
if ! git diff --cached --quiet; then
  git commit -m "release: $NEW_VERSION 版本号"
fi

if [ "$DO_PUSH" != "1" ]; then
  cp "$NEXT_MANIFEST" "$MANIFEST"
  git add "$MANIFEST"
  git diff --cached --quiet || git commit -m "release: $NEW_VERSION 更新清单（本地）"
  info "--no-push：已提交到本地，未推送、未创建远端 release"
  exit 0
fi

git push origin master

# ── 6. Draft Release → 上传并核对附件 → 正式发布 → 最后切 latest.json ────

TAG="v$NEW_VERSION"
STATE="$(gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null || echo missing)"
if [ "$STATE" = "missing" ]; then
  step "创建草稿 Release $TAG"
  gh release create "$TAG" "$DMG_NAME" "$WORK_TMP/$CHECKSUM_NAME" \
    --draft --title "AISnap $NEW_VERSION" --notes "$NOTES"
elif [ "$STATE" = "true" ]; then
  step "续传草稿 Release $TAG 的附件"
  gh release upload "$TAG" "$DMG_NAME" "$WORK_TMP/$CHECKSUM_NAME" --clobber
else
  step "Release $TAG 已正式发布（续跑清单更新）"
fi

step "核对远端附件"
gh release view "$TAG" --json assets --jq '[.assets[].name]' | python3 -c '
import json, sys
names = json.load(sys.stdin)
assert "AISnap.dmg" in names and "SHA256SUMS.txt" in names, f"缺少发布附件: {names}"
print("   附件齐全：", ", ".join(names))
'

if [ "$STATE" != "false" ]; then
  step "正式发布 Release $TAG"
  gh release edit "$TAG" --draft=false --notes "$NOTES"
fi

step "更新并推送更新清单 latest.json"
cp "$NEXT_MANIFEST" "$MANIFEST"
git add "$MANIFEST"
git diff --cached --quiet || git commit -m "release: $NEW_VERSION 更新清单"
git push origin master

printf '\n✅ 发版完成：%s\n' "$NEW_VERSION"
printf '  Release : https://github.com/fengyong/ai-snap/releases/tag/%s\n' "$TAG"
printf '  下载校验 : 使用 Release 附件里的 %s 执行 shasum -a 256 -c\n' "$CHECKSUM_NAME"
