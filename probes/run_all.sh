#!/bin/bash
#
# 跑全部探针。每个探针都在临时目录里编译（顶层代码那份必须叫 main.swift），
# 因此互不干扰、可以**并行**跑。
#
#   ./probes/run_all.sh             跑全部
#   ./probes/run_all.sh redaction   只跑名字里含 redaction 的
#   AISNAP_PROBE_JOBS=4 ./probes/run_all.sh   限制并行度（默认按核数，上限 6）
#
set -u
cd "$(dirname "$0")/.." || exit 1

FILTER="${1:-}"
PASS=0
FAIL=0
KNOWN_RED=0
FAILED_NAMES=()

# ── 已知红灯 ─────────────────────────────────────────────────────
#
# 这些探针断言的是「**应该怎样**」，而对应的修复还没进代码。
# 它们**照样注册**为常驻回归 —— 红灯本身就在盯住那个行为，
# 等修复落地那一刻它会自己转绿，比事后补测试可靠。
#
# 规矩只有一条：**对应批次落地后，必须把这里的条目删掉**。
# 留着不删 = 那个位置的回归从此被静默吞掉（已知红灯变成遮羞布）。
# 所以脚本会在探针**意外转绿**时报错并要求清理 —— 清单自己会喊。
#
# 格式：探针名=待修批次/问题
EXPECTED_FAIL=()
TURNED_GREEN=()

# 取某个探针的「已知红灯」说明；不在清单里则返回 1
expected_reason() {
  local name="$1" entry
  # bash 3.2 + set -u：空数组直接展开会报 unbound variable，用这个惯用法兜住
  for entry in ${EXPECTED_FAIL[@]+"${EXPECTED_FAIL[@]}"}; do
    case "$entry" in
      "$name="*) echo "${entry#*=}"; return 0 ;;
    esac
  done
  return 1
}

# 整模块源码。有三个探针要构造真实的 AnnotationView 并合成鼠标事件，
# 得把整个模块链进来（除了 Sources/main.swift —— 顶层代码那份由探针自己提供）。
# 用 while read 而不是 mapfile：macOS 自带的是 bash 3.2，没有 mapfile。
ALL_SOURCES=()
while IFS= read -r f; do
  ALL_SOURCES+=("$f")
done < <(ls Sources/*.swift Sources/*/*.swift | grep -v '^Sources/main.swift$')

# ── 并行度 ───────────────────────────────────────────────────────
#
# 探针之间没有共享状态（各自的编译目录、各自的 UserDefaults 域），
# 所以并行是安全的。并行度按核数取，上限 6 —— 再高就只是让机器更热，
# 而编译本来就是 CPU 密集的（几个 swiftc 抢同一个核，谁也没快）。
NCPU=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
JOBS="${AISNAP_PROBE_JOBS:-$(( NCPU < 6 ? NCPU : 6 ))}"

WORK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aisnap-probes.XXXXXX")"
# 脚本被 Ctrl-C / 超时杀掉时也要把编译目录清掉 —— 否则 TMPDIR 里会留下一堆
# 探针目录（实测被我自己的 60 秒超时杀掉过一次，就漏了）。
trap 'rm -rf "$WORK_ROOT"' EXIT

# ── 探针登记 ─────────────────────────────────────────────────────
#
# 这里只**登记**（名字 + 需要链接的源文件），真正编译与执行在登记完之后并行做。
# 源文件列表按仓库既有约定「只列真实需要的」—— 这样「这个探针依赖哪些模块」
# 在脚本里看得见。
PROBE_NAMES=()
PROBE_SOURCES=()

run_probe() {
  local name="$1"; shift
  local sources=("$@")

  if [ -n "$FILTER" ] && [[ "$name" != *"$FILTER"* ]]; then return; fi
  if [ ! -f "probes/$name.swift" ]; then
    echo "  ⚠️  找不到 probes/$name.swift，跳过"; return
  fi
  PROBE_NAMES+=("$name")
  # bash 3.2 + set -u：空数组直接展开会报 unbound variable（downscale_probe 不链源码）
  if [ ${#sources[@]} -eq 0 ]; then
    PROBE_SOURCES+=("")
  else
    PROBE_SOURCES+=("${sources[*]}")
  fi
}

# ── NSZombie 探针 ─────────────────────────────────────────────────
#
# 生命周期类探针必须在 NSZombieEnabled=YES 下跑：过度释放（崩溃根因，
# 11-16 起六份崩溃报告）在普通模式下可能只是静默写坏内存、探针照样全绿；
# 僵尸模式下会打出 "message sent to deallocated instance" —— worker 把它判红。
ZOMBIE_PROBES=" pin_lifetime_probe window_lifetime_probe "

# ── worker：编译一份探针并跑它 ──────────────────────────────────────
#
# 可执行文件**用探针自己的名字** —— macOS 对「没有 bundle 的裸可执行文件」
# 用进程名当 UserDefaults.standard 的域，于是每份探针的偏好落在**自己**的
# plist 里，而不是共用一个 `run.plist`：
#   · 探针之间不再互相污染 → 可以安全并行
#   · 上一次探针的取值不会漏给下一次
# （以前所有探针都叫 `run`，共用 `~/Library/Preferences/run.plist`，
#   只能靠串行 + 事后清理来躲开"上一次的取值漏给下一次"。）
worker() {
  local name="$1" srcs="$2"
  local dir="$WORK_ROOT/$name"
  mkdir -p "$dir" || return 1

  cp "probes/$name.swift" "$dir/main.swift"

  local cmd=(swiftc -O -target arm64-apple-macos14.0 -o "$dir/$name")
  local s
  for s in $srcs; do cmd+=("$s"); done
  cmd+=("$dir/main.swift")

  if ! "${cmd[@]}" > "$dir/compile.log" 2>&1; then
    echo "compile_failed" > "$dir/status"
    return 0
  fi
  local rc
  case "$ZOMBIE_PROBES" in
    *" $name "*)
      NSZombieEnabled=YES "$dir/$name" > "$dir/out" 2>&1
      rc=$?
      # 僵尸消息 = 过度释放实锤：探针自己可能来不及断言就退出 0，这里兜底判红
      if grep -q "message sent to deallocated instance" "$dir/out"; then
        echo "zombie" > "$dir/status"
        return 0
      fi
      ;;
    *)
      "$dir/$name" > "$dir/out" 2>&1
      rc=$?
      ;;
  esac
  echo "$rc" > "$dir/status"
  return 0
}

echo "=== 探针（链接真实源码）· 并行度 $JOBS ==="
# Preferences 现在依赖 HotkeyConfig，所以 prefs_probe 也得链上 HotkeyManager
run_probe prefs_probe            Sources/Models.swift Sources/Preferences.swift \
                                 Sources/HotkeyManager.swift Sources/Capture/ScreenGeometry.swift
run_probe hotkey_probe           Sources/Models.swift Sources/Preferences.swift Sources/HotkeyManager.swift \
                                 Sources/Capture/ScreenGeometry.swift
run_probe hotkey_ignore_probe    Sources/Models.swift Sources/Preferences.swift Sources/HotkeyManager.swift \
                                 Sources/Capture/ScreenGeometry.swift
run_probe cyclic_index_probe     Sources/Models.swift Sources/Capture/ScreenGeometry.swift
run_probe text_shape_probe       Sources/Models.swift Sources/Capture/ScreenGeometry.swift
run_probe screen_geometry_probe  Sources/Capture/ScreenGeometry.swift
run_probe window_pick_probe      Sources/Models.swift Sources/ScreenCapture.swift \
                                 Sources/Capture/CaptureProviderSCK.swift \
                                 Sources/Capture/ScreenCaptureError.swift \
                                 Sources/Capture/ScreenGeometry.swift \
                                 Sources/WindowPick/WindowPickSupport.swift
run_probe export_encode_probe    Sources/Export/ImageEncode.swift
run_probe anchored_placement_probe Sources/AnchoredPlacement.swift
run_probe overlay_style_probe    Sources/OverlayWindowStyle.swift
run_probe toolbar_layout_probe   Sources/ToolbarLayout.swift
run_probe redaction_probe        Sources/Models.swift Sources/Capture/ScreenGeometry.swift \
                                 Sources/Redaction/ImageRedaction.swift \
                                 Sources/Redaction/RedactionShape.swift \
                                 Sources/Tools/AnnotationToolHandler.swift \
                                 Sources/Tools/ArrowToolHandler.swift \
                                 Sources/Tools/ClickPlacementToolHandler.swift \
                                 Sources/Tools/MagnifierToolHandler.swift \
                                 Sources/Tools/PenToolHandler.swift \
                                 Sources/Tools/RedactionToolHandlers.swift \
                                 Sources/Tools/ShapeToolHandlers.swift \
                                 Sources/Tools/TextToolHandler.swift
run_probe downscale_probe        # 自带全部实现，不依赖仓库源码
run_probe history_probe          Sources/History/CaptureHistory.swift \
                                 Sources/Export/ImageEncode.swift
run_probe update_probe           Sources/Models.swift \
                                 Sources/Update/UpdateChecker.swift \
                                 Sources/Capture/ScreenGeometry.swift
# 这些要整模块编译：它们构造真实的画布并合成鼠标事件
run_probe eraser_probe           "${ALL_SOURCES[@]}"
run_probe picker_probe           "${ALL_SOURCES[@]}"
run_probe ocr_probe              "${ALL_SOURCES[@]}"
run_probe toolbar_width_probe    "${ALL_SOURCES[@]}"
# 折行预算 == 真实排布（O4，2026-11-12）：预算是排布代码的干跑，偏差恒为 0
run_probe toolbar_budget_probe   "${ALL_SOURCES[@]}"
# 设置窗口布局（E06 → 2026-11-12 改版为分类侧栏）：窗口尺寸固定、与列表长度无关；
# 「忽略的应用」独立子面板（改版步骤②）
run_probe settings_scroll_probe  Sources/Models.swift Sources/Capture/ScreenGeometry.swift \
                                 Sources/Preferences.swift Sources/HotkeyManager.swift \
                                 Sources/LaunchAtLogin.swift Sources/History/CaptureHistory.swift \
                                 Sources/Export/ImageEncode.swift Sources/Update/UpdateChecker.swift \
                                 Sources/SettingsWindow.swift
# 本轮修复的回归探针：整模块（要构造真实画布与标注窗口）
run_probe postfix_probe          "${ALL_SOURCES[@]}"
# A 区分叉里那些 master 仍然缺失的修复：重新实现后的对齐验证
run_probe master_parity_probe    "${ALL_SOURCES[@]}"
# 画笔/马克笔：合成真实拖拽 + 像素实测半透明
run_probe freehand_probe         "${ALL_SOURCES[@]}"
# 放大镜：取样位置（Y 翻转）/ 拖动重取样 / 命中 / 缩放下限
run_probe magnifier_probe        "${ALL_SOURCES[@]}"
# 滚动长截图拼接算法 spike：偏移识别 / 接缝连续 / nil 边界 / 性能预算
run_probe stitch_scroll_probe    Sources/ScrollCapture/ImageStitch.swift
# 吸附优先：落笔 vs 移动的优先级（吸附指示的承诺必须兑现）
run_probe snap_priority_probe    "${ALL_SOURCES[@]}"
# 选区可调整态：松手后移动/缩放/重选/微调，双击/Enter 确认（Snipaste 两步语义）
run_probe selection_adjust_probe "${ALL_SOURCES[@]}"
# 聚光灯/矩形族边角手柄：单维调整 / 对边锚定 / Esc 还原 / 下限 / 等比回归
run_probe resize_handle_probe    "${ALL_SOURCES[@]}"
# 2026-10-23 批次 1 新增：
#   resize_drag_probe —— 手柄**多事件**拖拽（已有探针每节只发一个 mouseDragged，
#                        测不出中心二次累加；拖 30 个事件后中心会跑到 2625）
#   resize_undo_probe —— .resize / .scale / .move 三类变换的撤销是否完整还原
run_probe resize_drag_probe      "${ALL_SOURCES[@]}"
run_probe resize_undo_probe      "${ALL_SOURCES[@]}"
# 文字标注撤销：创建态首编 ⌘Z 会不会留下隐形空对象
run_probe text_undo_probe        "${ALL_SOURCES[@]}"
# 导出路径成本拆解（P2-8 量化基准；对比探针，以退出码为准）
run_probe export_perf_probe      "${ALL_SOURCES[@]}"
# 贴图窗口生命周期：真实 run loop + 持有链 + NSZombie 过度释放检测（2026-11-20 重写）
run_probe pin_lifetime_probe     Sources/Pin/PinWindow.swift Sources/Pin/PinManager.swift \
                                 Sources/Export/ImageEncode.swift
# 标注窗 / OCR 面板生命周期：同上（旧「NSApp.windows 泄漏」判据是无 run loop 假象）
run_probe window_lifetime_probe  "${ALL_SOURCES[@]}"
# 2026-10-23 批次 2 新增：
#   ocr_order_probe —— OCR 结果面板：显示顺序 ↔ 区间 ↔ 识别框必须同源
#                     （Vision 返回顺序 ≠ 阅读顺序时，原来会高亮到别的段的框）
#   redaction_preview_probe —— 打码预览与最终对象必须画在同一块地方
#                     （drawingFromCenter 原来只在落框一侧被处理）
run_probe ocr_order_probe         "${ALL_SOURCES[@]}"
run_probe redaction_preview_probe "${ALL_SOURCES[@]}"
# 形状状态指纹（O11）：逐字段断言「改一个可变字段 → 指纹变化」
#   —— 旧实现由画布单方面枚举字段，漏了线型/贴纸类型/放大倍数/序号/打码参数，
#      那些改动的后果是**关窗时不再提醒还有没存的东西**
run_probe fingerprint_probe       "${ALL_SOURCES[@]}"
# 撤销栈配对不变量（O12 步骤 0）：正向变更必须清空 redo 栈，重做**不得**清空它
#   —— 这条不对称今天靠人手在 18 个点上维持，代码里没有任何表达。
#      写错的后果是「重做只能做一次」，静默：不崩、不报错，只是第二次 ⇧⌘Z 没反应。
#      它是 O12 动结构（把 undoStack/redoStack 搬进 AnnotationDocument）之前的护栏。
run_probe undo_pairing_probe      "${ALL_SOURCES[@]}"

# 2026-12-22 深度评审修复批次回归：
#   inplace_alignment_probe     —— 工具栏撑宽/右缘左移时，画布屏幕坐标必须仍等于选区坐标
#   export_trust_probe          —— 放大镜不穿透打码、OCR 输入含打码、指纹覆盖水印/alpha、Enter 复制补全文件 URL
#   history_transaction_probe   —— 历史索引写失败回滚且保留旧文件；恢复后正常淘汰
#   attachment_consistency_probe —— 旋转/缩放/文字/撤销重做后附着贴合；箭头自变换解附着；自由笔旋转手柄
run_probe inplace_alignment_probe "${ALL_SOURCES[@]}"
run_probe export_trust_probe      "${ALL_SOURCES[@]}"
run_probe history_transaction_probe Sources/History/CaptureHistory.swift \
                                 Sources/Export/ImageEncode.swift
run_probe attachment_consistency_probe "${ALL_SOURCES[@]}"
# 2026-12-24 退出链路修复回归：初始焦点在画布、⌘W/Esc/⌘Esc 关窗、确认用 sheet 不被画布盖住、
# 选区右键取消与可点确认/取消按钮、菜单栏穿透、边界钳制同源、热键失败回滚（不发真实抓屏请求）
run_probe exit_flow_probe          "${ALL_SOURCES[@]}"

# 权限探针**不默认跑** —— 它必须真的发一次抓屏请求，而那会让探针二进制被登记进
# 「系统设置 → 隐私与安全性 → 屏幕录制」。探针每次都编译到新的临时路径，于是跑一次
# 就多一条垃圾记录；这类按路径识别的裸可执行文件 `tccutil reset` 清不掉，只能手删。
# （2026-09-28 实测踩到：用户列表里冒出了 `run`、`scktest` 等条目。）
#
#   AISNAP_PROBE_ALLOW_CAPTURE=1 ./probes/run_all.sh permission    # 要验时显式跑
case "${AISNAP_PROBE_ALLOW_CAPTURE:-0}" in 1) _perm=1 ;; *) _perm=0 ;; esac
case "${FILTER:-}" in *permission*) _perm=1 ;; esac
if [ "$_perm" = "1" ]; then
  run_probe permission_probe     "${ALL_SOURCES[@]}"
  PERM_SKIPPED=0
else
  PERM_SKIPPED=1
fi

# ── 并行执行 ─────────────────────────────────────────────────────
#
# 滑动窗口：始终保持至多 $JOBS 个探针在跑。bash 3.2 没有 `wait -n`，
# 所以用「等最老那个、把它从窗口里摘掉」的办法。
pids=()
for i in "${!PROBE_NAMES[@]}"; do
  ( worker "${PROBE_NAMES[$i]}" "${PROBE_SOURCES[$i]}" ) &
  pids+=($!)
  if [ ${#pids[@]} -ge "$JOBS" ]; then
    wait "${pids[0]}"
    pids=("${pids[@]:1}")
  fi
done
for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid"; done

# ── 汇总 ─────────────────────────────────────────────────────────
for i in "${!PROBE_NAMES[@]}"; do
  name="${PROBE_NAMES[$i]}"
  dir="$WORK_ROOT/$name"
  status="$(cat "$dir/status" 2>/dev/null || echo compile_failed)"
  out="$(cat "$dir/out" 2>/dev/null)"

  if [ "$status" = "compile_failed" ]; then
    echo "❌ $name —— 编译失败"
    grep -E "error:" "$dir/compile.log" 2>/dev/null | head -5
    FAIL=$((FAIL + 1)); FAILED_NAMES+=("$name(编译)")
    continue
  fi

  if [ "$status" = "zombie" ]; then
    echo "  ☠️  $name 检测到过度释放（NSZombie 僵尸消息）："
    grep "message sent to deallocated instance" "$dir/out" | head -3 | sed 's/^/     /'
  fi

  # 新探针以「通过 N 项，失败 M 项」收尾，早期探针以「全部通过」收尾 —— 两种都接住
  summary=$(echo "$out" | grep -E "^通过 " | tail -1)
  if [ -z "$summary" ]; then
    summary=$(echo "$out" | grep -vE "^[[:space:]]*$" | tail -1)
  fi
  # 对比型探针没有断言（它只给出实测数字让人判断），说明一下免得看着像漏了汇总
  case "$summary" in
    *通过*|*失败*|*✅*|*❌*) ;;
    *) summary="（对比探针，无断言：以退出码为准）" ;;
  esac

  reason=
  if [ "$status" = "0" ]; then
    if reason=$(expected_reason "$name"); then
      # 本该是红的却绿了 → 修复已落地，清单该删这条了
      echo "🟢 $name  $summary  ← 已转绿（待修：$reason）"
      TURNED_GREEN+=("$name")
    else
      echo "✅ $name  $summary"
    fi
    PASS=$((PASS + 1))
  else
    if reason=$(expected_reason "$name"); then
      echo "🟡 $name  $summary  ← 已知红灯，待修：$reason"
      echo "$out" | grep -E "^  ❌" | head -8 | sed 's/^/     /'
      KNOWN_RED=$((KNOWN_RED + 1))
    else
      echo "❌ $name  $summary"
      echo "$out" | grep -E "^  ❌" | head -8
      FAIL=$((FAIL + 1)); FAILED_NAMES+=("$name")
    fi
  fi
done

if [ "$PERM_SKIPPED" = "1" ]; then
  echo "⏭️  permission_probe  已跳过（会往「屏幕录制」列表里加一条记录，默认不跑）"
  echo "     要跑：AISNAP_PROBE_ALLOW_CAPTURE=1 ./probes/run_all.sh permission"
fi

# ── 清理测试偏好域 ─────────────────────────────────────────────────────
#
# prefs_probe / hotkey_probe 会用 UserDefaults(suiteName:) 建一个隔离的测试域。
# 早期 suite 名带 UUID()，于是**每跑一次就往 ~/Library/Preferences 里多一个 plist**
# （实测在用户机器上累积了 24 个）。
#
# 现在 suite 名固定了（不会累积），但探针**自己删不干净**：removePersistentDomain
# 清的是进程视角的域，而持久化由 cfprefsd 负责 —— 实测 prefs_probe 删掉之后
# 文件又被写了回来。
#
# 所以放到这里、探针**退出之后**删：那时 cfprefsd 已经没有客户端，
# 不会再把它写回来。名字限定 com.aisnap.probe.*，不会误删别的东西。
#
# 而且要「等一下再删、删完复查」：cfprefsd 是**异步落盘**的，探针刚退出时
# 写入可能还没到磁盘 —— 立刻删等于删了个空气，文件随后才出现（实测踩到）。
# 清理失败**必须可见**：`removed` 只记录「文件当时存不存在」，不代表删掉了。
# 实测（受限沙箱）rm 被拦截 36 次，而脚本照报「失败 0 个」并 exit 0 ——
# 守门脚本不该自带静默失效：残留的 plist 里是真实偏好键（线宽 / 水印 / 上次工具），
# 会跨运行保留，下一次探针的初值就不再是干净的。环境差异要变成红灯，不是「看起来干净」。
CLEANUP_FAILED=""
for _attempt in 1 2 3 4 5; do
  removed=0
  for f in "$HOME"/Library/Preferences/com.aisnap.probe.*.plist; do
    if [ -e "$f" ]; then
      rm -f "$f" || CLEANUP_FAILED="$CLEANUP_FAILED$f
"
      removed=1
    fi
  done
  [ "$removed" = "0" ] && break
  sleep 0.3
done

# ── 还有一份漏网的：每份探针自己的偏好域 ──────────────────────────────
#
# 探针的可执行文件现在**用它自己的名字**（`$name`），于是
# `UserDefaults.standard` 的域就是那个名字 —— 探针之间不再共用一个 plist。
# 但仍可能有探针写过它（实测 settings_scroll_probe 会写
# `Preferences.shared.ignoredBundleIdentifiers`），所以按名字逐个清掉。
#
# ⚠️ 2026-11-11（O2）实测结论：这一段**还不能删**。
# 设计稿原以为「O6 落地 ⇒ 探针不再写 UserDefaults.standard ⇒ 整段删掉」，
# 但 O6 的范围是**纯逻辑层**去全局化，不是「所有生产代码都不读 Preferences.shared」。
# 仍有两份探针**必须**走 `Preferences.shared` —— 因为它们要验的正是
# 生产代码读真实偏好的那条路径：
#   · settings_scroll_probe —— 设置窗的内容行数由 `Preferences.shared.ignoredBundleIdentifiers`
#     决定（SettingsWindowController.refreshFromPreferences 直接读它，没有注入点）
#   · postfix_probe §5 —— `AnnotationWindow.init` 读 `Preferences.shared.color` / paletteIndex
# 而 `Preferences.shared` 是 `static let shared = Preferences()`（用 .standard），
# 不可重定向 → 这两份探针必然写标准域 → 清理段必须留着。
# 要删掉它，得给 SettingsWindowController / AnnotationWindow 加 Preferences 注入点，
# 那是比 O2 大得多的改动，不在本项范围内。
#
# cfprefsd 异步落盘：探针退出后写入可能还没到磁盘 —— 同样要「等一下再删、
# 删完复查」。
for _attempt in 1 2 3 4 5; do
  removed=0
  for name in "${PROBE_NAMES[@]}"; do
    f="$HOME/Library/Preferences/$name.plist"
    if [ -e "$f" ]; then
      rm -f "$f" || CLEANUP_FAILED="$CLEANUP_FAILED$f
"
      removed=1
    fi
  done
  # 旧版本留下的：那时所有探针都叫 `run`，共用这一个域
  if [ -e "$HOME/Library/Preferences/run.plist" ]; then
    rm -f "$HOME/Library/Preferences/run.plist" \
      || CLEANUP_FAILED="$CLEANUP_FAILED$HOME/Library/Preferences/run.plist
"
    removed=1
  fi
  [ "$removed" = "0" ] && break
  sleep 0.3
done

echo
echo "========================================"
echo "通过 $PASS 个探针，失败 $FAIL 个"
if [ $KNOWN_RED -gt 0 ]; then
  echo "已知红灯 $KNOWN_RED 个（对应修复尚未落地，见 EXPECTED_FAIL）"
fi

if [ -n "$CLEANUP_FAILED" ]; then
  echo
  echo "⚠️  偏好域清理未完成（探针结果不受影响，但下一次跑的初值不再干净）："
  printf '%s' "$CLEANUP_FAILED" | sort -u | sed 's/^/     /'
fi

# 已知红灯**意外转绿** = 对应批次已落地 → 清单该删那条了。
# 不清理的话，那个位置的回归从此被静默吞掉（已知红灯变成遮羞布）。
# 所以这里**故意报错**：清单必须随修复一起更新。
if [ ${#TURNED_GREEN[@]} -gt 0 ]; then
  echo
  echo "❌ 以下探针已转绿，请从 run_all.sh 的 EXPECTED_FAIL 里删除对应条目："
  printf '   %s\n' "${TURNED_GREEN[@]}"
  exit 1
fi

if [ $FAIL -gt 0 ]; then
  printf '失败的：%s\n' "${FAILED_NAMES[*]}"
  exit 1
fi

# 清理失败也要红：见上方清理段的说明。放在最后，让探针失败优先报出来。
if [ -n "$CLEANUP_FAILED" ]; then
  echo "❌ 偏好域清理未完成 —— 环境差异必须可见，不能报「失败 0 个」了事"
  exit 1
fi
