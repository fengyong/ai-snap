# AISnap 深度 Review — 2026-11-24

- **评审日期**：2026-11-24
- **代码基线**：`master@1365974`，与 `origin/master` 一致，审查开始时工作树干净
- **项目规模**：47 个 Swift 文件，约 15,176 行
- **技术栈**：Swift 5.9 / SwiftPM / AppKit / ScreenCaptureKit / CoreGraphics / Vision
- **平台**：macOS 14+
- **范围**：技术架构、截图捕获、窗口与区域选择、标注画布、附着箭头、撤销重做、导出、历史、贴图及更新链路
- **审查方式**：全量源码梳理、核心调用链回源核实、直接链接真实源码的离屏探针、故障注入
- **代码改动**：无；本文只是评审记录

---

## 0. 结论摘要

架构方向总体清晰，捕获实现、坐标换算、工具拆点和探针体系是明显优点。

当前最高风险不是单个绘制算法，而是四个跨模块不变量：

1. 截图流程缺少统一状态机，异步操作可以重入并竞争窗口所有权。
2. 附着箭头依赖调用方手工刷新，多条几何变更路径漏掉刷新。
3. 未保存保护指纹不完整，部分真实改动无法触发关窗提醒。
4. 历史文件与索引不是事务，索引写失败仍可能删除旧历史并报告成功。

**没有已证实的 P0。**

| 级别 | 数量 | 含义 |
|---|---:|---|
| P0 | 0 | 已证实的全局阻断或严重安全缺陷 |
| P1 | 4 | 核心流程错误、数据丢失风险或静默失败 |
| P2 | 7 | 边界错误、robustness 或明显体验缺陷 |
| P3 | 2 | 安全硬化、性能和维护问题 |

### 验证基线

```bash
swift build --disable-sandbox --scratch-path /tmp/aisnap-review-build
AISNAP_PROBE_JOBS=6 ./probes/run_all.sh
```

- 构建成功，仅有一个既有隐式强捕获告警：`Sources/AnnotationWindow.swift:1331`。
- 仓库探针：**39 个通过，0 失败**。
- `permission_probe` 按安全默认跳过，因为它会向“屏幕录制”权限列表添加记录。
- `downscale_probe`、`export_perf_probe` 无断言，但退出码为 0。
- 补充源码链接探针执行 17 项检查，复现 15 个候选问题；另单独复现打码越界错位。
- 离屏结果不能替代 WindowServer、ScreenCaptureKit 和多屏真实环境验证。

### 证据类型

- **源码确认**：可以直接沿当前源码路径推出行为。
- **离屏复现**：探针直接链接真实源码，已观察到对应现象。
- **需真机验证**：依赖系统权限、窗口服务器、ScreenCaptureKit 时序或多屏环境，尚不能仅靠离屏探针定案。

---

## 1. 架构判断

### 1.1 核心调用链

```text
AppDelegate
  ├─ 区域截图
  │    └─ RegionSelectionWindow
  │         └─ ScreenCapture
  │              └─ CaptureProviderSCK
  │
  ├─ 窗口截图
  │    └─ WindowPickOverlay
  │         └─ ScreenCapture
  │              └─ CaptureProviderSCK
  │
  └─ CapturedImage
       └─ AnnotationWindow
            └─ AnnotationView
                 ├─ Models / HitTestBuffer
                 ├─ Tools
                 └─ AnnotationView+Attachments / TextEditing / UndoRedo / Rendering

外围：CaptureHistory / Pin / OCR / Update / Preferences / Hotkey / Export
```

### 1.2 值得保留的设计

#### 截图决策与捕获实现分离

`Sources/ScreenCapture.swift:38` 负责窗口候选、坐标和统一入口；`Sources/Capture/CaptureProviderSCK.swift:13` 负责 ScreenCaptureKit。

窗口选择仍使用 `CGWindowList` 的 Z 序，实际捕获再按 `CGWindowID` 交给 SCK。这个边界合理，避免把最容易变化的捕获 API 与窗口判定逻辑绑死。

#### 倍率由实际像素尺寸反推

`Sources/ScreenCapture.swift:15` 的 `CapturedImage` 同时携带图像、倍率和区域锚点；`Sources/Capture/ScreenGeometry.swift:41` 统一处理缩放、Y 翻转和边界夹取。

这比显示侧另读 `backingScaleFactor` 更可靠，尤其适合跨屏、混合 DPI 和 SCK 返回非预期倍率的场景。

#### 导出后台编码前固化 CGImage

`Sources/AnnotationWindow.swift:1213` 将 AppKit 绘制留在主线程，把编码和写盘移到后台，并明确后台不触碰 `NSImage`。

这是正确的线程所有权设计，也避免了 `NSImage` 跨线程触碰导致的过度释放风险。

#### 探针体系直接链接真实源码

当前探针不仅覆盖纯逻辑，还覆盖合成鼠标事件、撤销配对、坐标换算、渲染和生命周期，明显强于复制一份逻辑做单元测试。

### 1.3 主要架构债

#### 截图编排不是单一状态机

`Sources/AppDelegate.swift:420` 同时使用：

- `countdownHUD`
- `windowPickOverlay`
- `windowCaptureInFlight`
- `regionSelectionWindow`
- `captureGeneration`
- 多个 `Task`

这些标志各自局部正确，但组合后没有完整表达“当前处于哪个模态阶段”，这是 P1-1 的根因。

#### 核心模块过大

| 文件 | 行数 |
|---|---:|
| `Sources/Models.swift` | 2,661 |
| `Sources/AnnotationView.swift` | 1,869 |
| `Sources/AnnotationWindow.swift` | 1,618 |
| `Sources/SettingsWindow.swift` | 1,460 |
| `Sources/RegionSelectionWindow.swift` | 774 |
| **合计** | **8,382** |

五个最大文件占全项目约 55%。文件拆分了，但画布状态、交互状态和业务不变量仍高度集中。

#### 关键不变量依赖手工调用点

`undoStack.append` / `redoStack.removeAll` 在三个文件中出现 28 次；附件刷新、命中层重绘、脏标记也靠各路径自己记得调用。

现有探针覆盖得很好，但新增工具或新手势时很容易再次漏项。

---

## 2. P1：应优先修复

### P1-1 截图流程可重入，标注窗口所有权可能被旧回调破坏

**证据**：源码确认；并发完成时序需真机验证。

**位置**：

- `Sources/AppDelegate.swift:420-429`
- `Sources/AppDelegate.swift:525-580`
- `Sources/AppDelegate.swift:626-653`

**问题**：

1. 区域入口没有统一的 in-flight 守卫。
2. 窗口选择完成后，在真正异步抓图前就执行：

   ```swift
   self.windowPickOverlay = nil
   self.windowCaptureInFlight = false
   ```

   因而抓图期间可以再次发起窗口截图，也可以在抓图期间发起区域截图。
3. `openAnnotationWindow` 直接覆盖 `annotationWindow`；旧窗口的 `onClose` 又无条件执行 `self.annotationWindow = nil`。

**可能的用户后果**：

- 同时出现两套覆盖层或两次抓图。
- 先完成的截图打开标注窗，后完成的截图再次覆盖它，旧窗口变成孤儿。
- 用户关闭旧窗口时，旧回调把新窗口的引用清空，导致未保存保护和窗口所有权失效。

**最小修复方向**：

引入单一 `CaptureCoordinator`，用枚举表达：

```text
idle / checkingPermission / selecting / freezing / capturing
```

每次操作带 generation token，所有异步完成都验证 token 和窗口身份。关闭回调必须只在 `self.annotationWindow === window` 时清引用。

---

### P1-2 附着箭头在旋转、缩放和文字变更后不刷新

**证据**：源码确认 + 离屏复现。

**位置**：

- `Sources/AnnotationView.swift:689-728`
- `Sources/AnnotationView.swift:918-941`
- `Sources/AnnotationView+Attachments.swift:81-95`
- `Sources/AnnotationView+TextEditing.swift:64-92`
- `Sources/Models.swift:1266-1282`

**问题**：

- 移动路径会调用 `updateAttachedArrows`，但旋转和缩放路径没有调用；对应 `mouseUp` 的成功分支也没有补刷。
- 文字提交只更新文字和命中层，不更新附件。
- 直接旋转或缩放箭头时，只改端点，不解除或重算 attachment。

**离屏复现**：

| 场景 | 端点误差 |
|---|---:|
| 父形状旋转 | 约 139.92pt |
| 父形状缩放 | 约 223.61pt |
| 文字变宽 | 约 7.07pt |
| 箭头直接旋转后保留旧 attachment | 父对象下次移动时端点跳回旧附着点 |

**用户后果**：箭头与形状脱节；直接变换箭头后，附着关系与实际几何不一致。

**最小修复方向**：

所有改变父对象几何或文本尺寸的路径统一进入一个 `geometryDidChange` / `documentDidMutate` 入口，由它刷新附件、命中层和脏状态。直接变换箭头时应解除附件，或根据新端点重新附着。

---

### P1-3 未保存指纹漏水印、alpha，并吞掉合法亚点移动

**证据**：源码确认 + 离屏复现。

**位置**：

- `Sources/AnnotationView.swift:144-175`
- `Sources/AnnotationView.swift:1825-1828`
- `Sources/Models.swift:721-743`

**问题**：

`contentFingerprint` 只组合 `zOrder` 和对象状态；水印参与导出，却不参与指纹。

`Models.swift` 还有两处精度问题：

- 中心坐标按整点量化。
- 颜色只混入 RGB，不混入 alpha。

**离屏复现**：

| 改动 | 结果 |
|---|---|
| 同 RGB，alpha 从 1.0 改为 0.2 | 指纹完全相同 |
| 中心从 100.51 移到 101.11 | 合法移动 0.60pt，指纹完全相同 |
| 已有对象时切换水印 | `hasUnsavedAnnotations == false` |
| 无对象时切换水印 | `hasUnsavedAnnotations == false` |

**用户后果**：导出后修改水印、透明度或某些小幅位置，再关窗时不提醒，最新版本没有被保存。

**最小修复方向**：

把完整导出状态纳入文档指纹，包括水印；颜色加入 alpha；中心至少使用与移动记账阈值兼容的精度。无对象但有水印时，也应视为存在未保存的导出状态。

---

### P1-4 历史淘汰顺序错误，索引写失败会静默丢历史

**证据**：源码确认 + 离屏故障注入。

**位置**：

- `Sources/History/CaptureHistory.swift:126-153`
- `Sources/History/CaptureHistory.swift:251-257`

**问题**：

当前顺序是：

1. 写入新 PNG。
2. 内存插入并截断到上限。
3. 删除被淘汰的旧 PNG。
4. 调用 `saveIndex()`。
5. 无条件成功回调。

而 `saveIndex()` 使用 `try?`，失败不通知调用方。

**故障注入**：

预置 30 条历史，将 `index.json` 替换为目录，再记录第 31 张：

- 仍回调成功。
- 最旧 PNG 已被删除。
- 重启后 `entries = 0`，剩余 PNG 全部成为孤儿。

**最小修复方向**：

先原子提交新索引，再删除淘汰文件；索引写失败必须走 `onFailure`，并保留旧文件。更进一步可在启动时对索引和 PNG 做对账修复，避免留下不可见孤儿。

---

## 3. P2：边界与 robustness 问题

### P2-1 权限探测的 3 秒超时不是真超时

**证据**：源码语义确认；SCK 实际挂起需真机验证。

**位置**：`Sources/AppDelegate.swift:262-281`

`withTaskGroup` 退出作用域时会等待所有子任务结束。`cancelAll()` 不能强制 ScreenCaptureKit 响应取消。

因此计时任务先返回后，如果 SCK 请求仍挂起，`canQueryShareableContent()` 本身仍不会返回。

**最小修复方向**：使用非结构化任务加 continuation，让调用方在 3 秒时先返回 `false`；SCK 请求允许在后台结束，但不能阻塞截图入口。

---

### P2-2 窗口选择点击消费缓存候选

**证据**：源码确认；Z 序和事件竞争需真机验证。

**位置**：`Sources/WindowPick/WindowPickOverlay.swift:111-164`

只在 `mouseMoved` 时刷新候选，`leftMouseDown` 直接使用缓存。虽然初始显示会强制刷新一次，但指针不动时窗口 Z 序变化、窗口关闭，或移动事件与点击事件衔接异常，都可能截到旧窗口。

**最小修复方向**：点击前调用 `refreshHighlight(force: true)`，再根据最新候选决定确认或取消。

---

### P2-3 副屏冻结失败仍允许交互，最终静默取消

**证据**：源码确认；副屏失败需多屏真机验证。

**位置**：

- `Sources/RegionSelectionWindow.swift:106-118`
- `Sources/RegionSelectionWindow.swift:182-187`

非目标屏使用 `try?`，失败后仍返回 `true`。该屏随后仍显示为可交互覆盖层，但完成选区时因没有冻结图而静默回调 `nil`。

**用户后果**：用户以为选区有效，实际截图被无声取消。

**最小修复方向**：任一屏失败则整体中止，或明确禁用失败屏并显示原因；不能把“透出实时画面”误当成“仍可截图”。

---

### P2-4 越界打码框会压缩可见内容，造成视觉错位

**证据**：源码确认 + 离屏像素复现。

**位置**：

- `Sources/Capture/ScreenGeometry.swift:41-60`
- `Sources/Redaction/RedactionShape.swift:171-209`

`ScreenGeometry` 会把像素矩形夹到图像边界，但 `RedactionShape` 之后仍把处理结果缩放回原始 `rect.size`。

**离屏复现**：源图可见区域左红右蓝；越界马赛克后，可见条带被压缩成同色。

**边界说明**：没有证据表明会漏出未打码原像素。这是采样和绘制映射错误，不应定性为隐私泄漏。

**最小修复方向**：使用夹取后的实际像素矩形决定输出尺寸和目标绘制区域，保留原始采样坐标映射。

---

### P2-5 覆盖保存不是原子写

**证据**：源码确认；崩溃/磁盘异常后果需故障注入或真机验证。

**位置**：

- `Sources/AnnotationWindow.swift:1237-1238`
- 对照：`Sources/Pin/PinWindow.swift:243`

标注窗保存使用：

```swift
try data.write(to: url)
```

贴图保存已使用 `.atomic`。覆盖已有文件时，崩溃或写入异常可能留下半文件。

**最小修复方向**：统一使用 `options: .atomic`。

---

### P2-6 自由笔画旋转后，手柄和吸附点没有旋转

**证据**：源码确认 + 离屏复现。

**位置**：`Sources/Models.swift:2192-2208`

`selectionHandlePoints()` 和 `snapPoints()` 直接返回未旋转的 `points`，但 `boundingBox` 和周长点已经考虑 rotation。

**离屏复现**：旋转 90° 后，首/尾手柄误差均约 60.42pt。选择框、吸附提示和箭头落点会与可见笔迹错位。

**最小修复方向**：返回手柄和 snap points 前，绕 `center` 应用 `rotation`。

---

### P2-7 撤销系统是架构风险，但尚未证实数据损坏

**证据**：源码确认；属于设计风险，不是已复现 bug。

**位置**：

- `Sources/AnnotationView+UndoRedo.swift:16`
- `Sources/AnnotationView.swift:1657-1665`
- `Sources/AnnotationView.swift`
- `Sources/AnnotationView+UndoRedo.swift`
- `Sources/AnnotationView+TextEditing.swift`

**问题**：

- `performUndo/performRedo` 不显式结束当前手势或文字编辑。
- 撤销配对分散在多个路径，共 28 处手工 append/clear。
- 每次新增对象都保存完整 `zOrder` 前后数组，长期可能形成 O(N²) 内存占用。
- 现有 `undo_pairing_probe` 111 项全绿，说明已覆盖的正向/重做配对是正确的；不能据此断言“undo 一定产生错误历史”。

**建议**：将对象变更集中到 document/command 层，使“修改对象 + 刷新附件 + 重绘命中层 + 清理 redo”成为同一入口；手势和文字编辑定义明确的事务边界。z 序可记录增量而非完整快照。

---

## 4. P3：安全硬化与性能

### P3-1 更新检查缺少请求代次，且允许 HTTP feed

**位置**：

- `Sources/AppDelegate.swift:151-190`
- `Sources/Update/UpdateChecker.swift:139-146`
- `Sources/Preferences.swift:350-351`

**问题**：

- `runUpdateCheck` 没有 in-flight/generation 守卫，旧响应可能后到并弹出过期结果。
- feed 允许 HTTP。

默认 feed 是 HTTPS，下载地址也限制为 HTTPS，因此这不是默认链路高危；主要是自配 HTTP 时的中间人风险和 UX 问题。

**最小修复方向**：为更新检查增加请求代次；非 file feed 默认只允许 HTTPS，HTTP 仅作为显式高级选项。

---

### P3-2 贴图保存阻塞主线程

**位置**：`Sources/Pin/PinWindow.swift:223-249`

保存面板回调中同步执行 PNG 编码和写盘。大贴图会卡主线程。

**最小修复方向**：复用标注窗“主线程固化 `CGImage`、后台编码写盘”的模式。

---

## 5. 需真机验证清单

以下问题不适合仅靠离屏探针定案：

1. macOS 14、15.1、15.2+ 三条捕获路径。
2. 多屏、混合 DPI、负坐标副屏和跨屏选区。
3. SCK 不响应取消时的实际超时表现。
4. 快速重复热键、菜单与延迟截图并发时的窗口所有权。
5. 指针静止时窗口 Z 序变化后的点击选择。
6. 覆盖保存遇到磁盘满、权限变化或进程终止时的文件状态。
7. Intel 老机大图合成、编码和贴图保存性能。

---

## 6. 已排除或不建议夸大的候选

- `CountdownHUD` 只 `orderOut` 不 `close`，但真实 run loop + 弱引用探针显示对象已释放，`NSApp.windows` 中也没有残留徽章窗口，本环境未复现泄漏。
- 三窗口 `isReleasedWhenClosed=false` 的修复有真实 run loop + NSZombie 证据支持，不应改回 `true`。
- 打码越界问题没有证明会泄露原像素。
- 撤销系统目前没有证明会损坏历史，只能认定为高风险架构债。
- 构建只剩 `Sources/AnnotationWindow.swift:1331` 的既有隐式强捕获告警；外层强捕获可能用于维持编码输入生命周期，暂不能直接定性为错误。

---

## 7. 建议修复顺序

1. **先修 P1-1**：统一截图状态与 generation，消除窗口所有权竞争。
2. **修 P1-3 和 P1-4**：补全未保存指纹；把历史写入改为“索引成功后再淘汰”。
3. **修 P1-2**：建立对象变更统一入口，保证附件、命中层和脏状态同步。
4. **处理 P2 边界问题**：权限超时、缓存候选、副屏冻结、打码映射、原子保存和自由笔手柄。
5. **再考虑撤销架构重构**：先补活动手势/文字编辑策略测试，再收敛到 command/document 层，避免无证据的大改。
6. **补真机矩阵**：至少覆盖 macOS 14、15.1、15.2+，以及多屏和混合 DPI。

---

本文是 2026-11-24、代码基线 `1365974` 下的评审快照。后续如果修复或推翻了其中某条，应另记修复结果，不追溯修改本文，以保留当时的判断链。
