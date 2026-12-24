// 退出链路与「不被锁死」回归探针（2026-12-24 批次，链接整模块真实源码）。
//
// 与旧探针最大的区别：**不直接假设 keyDown / close 被调用就等于用户能退出**。
// 本探针在真实 NSApp.run() 下检查：
//   1. 区域（无边框）标注窗打开后 firstResponder 必须是画布，而不是水印输入框；
//      随即按 P 切画笔、按 Enter 复制并关窗必须直接生效。
//   2. ⌘W 走菜单/画布都能关窗；有未送出标注按 Esc → 弹出挂在窗口上的 sheet
//      （断言 attachedSheet != nil，绝不走 level 8 会被画布盖住的 runModal），
//      点「继续编辑」不关窗、再 Esc 点「放弃修改」关窗。
//   3. ⌘Esc 在有未送出标注时免确认立即关窗；Esc 在有选中项时先取消选中而不关窗。
//   4. 选区覆盖层：非选区菜单栏点击穿透、右键取消、可点的「取消」「确认」按钮、
//      拖拽出屏边界钳制与 anchorRect 纯函数同源、取消幂等不重复回调。
//   5. 热键注册失败回滚偏好并恢复旧键注册，成功才落盘。
//
// 注意：本探针**绝不发起真实抓屏请求**（不调用 freezeScreens / SCK），
// 避免临时探针二进制被登记进系统「屏幕录制」权限列表（见 probes/README.md）。
import Cocoa
import Carbon.HIToolbox

setbuf(stdout, nil)

_ = NSApplication.shared
NSApp.setActivationPolicy(.regular)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

func blankImage(_ w: CGFloat, _ h: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus()
    NSColor.systemBlue.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    img.unlockFocus()
    return img
}

func keyEvent(_ code: UInt16, chars: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                     windowNumber: 0, context: nil,
                     characters: chars, charactersIgnoringModifiers: chars,
                     isARepeat: false, keyCode: code)!
}

func mouseEvent(_ type: NSEvent.EventType, _ p: CGPoint, clickCount: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                       windowNumber: 0, context: nil, eventNumber: 0,
                       clickCount: clickCount, pressure: 1)!
}

func allViews(_ root: NSView) -> [NSView] {
    root.subviews + root.subviews.flatMap { allViews($0) }
}

extension AnnotationWindow {
    var canvasForTest: AnnotationView {
        contentView!.subviews.compactMap { $0 as? AnnotationView }.first!
    }
    func drawOneRectForTest() {
        let av = canvasForTest
        selectTool(atIndex: 1)   // 矩形
        av.mouseDown(with: mouseEvent(.leftMouseDown, CGPoint(x: 80, y: 80)))
        av.mouseDragged(with: mouseEvent(.leftMouseDragged, CGPoint(x: 180, y: 140)))
        av.mouseUp(with: mouseEvent(.leftMouseUp, CGPoint(x: 180, y: 140)))
        av.selectedKey = nil     // 确保不处于选中态
    }
}

final class Driver: NSObject, NSApplicationDelegate {
    let img = NSImage(size: NSSize(width: 500, height: 360))
    let anchor = NSRect(x: 150, y: 150, width: 500, height: 360)
    var windowHolder: AnnotationWindow?

    override init() {
        super.init()
        img.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 500, height: 360).fill()
        img.unlockFocus()
    }

    func later(_ t: TimeInterval = 0.2, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f)
    }

    func makeRegionWindow() -> AnnotationWindow {
        let bw = AnnotationWindow(image: img, anchor: anchor, pixelSize: CGSize(width: 1000, height: 720))
        windowHolder = bw
        bw.onClose = { [weak self, weak bw] in
            if self?.windowHolder === bw { self?.windowHolder = nil }
        }
        bw.makeKeyAndOrderFront(nil)
        return bw
    }

    func sheetButton(_ title: String) -> NSButton? {
        guard let sheet = windowHolder?.attachedSheet, let content = sheet.contentView else { return nil }
        return allViews(content).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        runSection1()
    }

    // 1. 初始焦点、工具键、Enter 复制关窗、⌘W 关窗
    func runSection1() {
        print("\n=== 1. 区域标注窗初始焦点与键盘直达退出 ===")
        let bw = makeRegionWindow()
        later(0.2) {
            let av = bw.canvasForTest
            check("无边框区域标注窗 firstResponder 是画布（不是水印 field editor）",
                  bw.firstResponder === av, "\(String(describing: bw.firstResponder.map { type(of: $0) }))")

            // 按 P 切换画笔：焦点在画布上时必须生效，且不能往水印框里打字
            let wmField = allViews(bw.contentView!).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "水印文本" }
            let wmBefore = wmField?.stringValue
            bw.firstResponder?.keyDown(with: keyEvent(UInt16(kVK_ANSI_P), chars: "p"))
            check("开窗未点画布直接按 P 即切到画笔工具", av.currentTool == .pen)
            check("按 P 没有落进水印文本框", (wmField?.stringValue ?? "") == (wmBefore ?? ""))

            // 初始焦点下 Enter 复制并关窗（剪贴板内容写图成功才关窗）
            bw.focusCanvas()
            bw.firstResponder?.keyDown(with: keyEvent(36, chars: "\r"))
            check("初始焦点按 Enter 复制并关闭窗口", !bw.isVisible, "isVisible=\(bw.isVisible)")
            self.windowHolder = nil

            // ⌘W：菜单里有对应项，且窗口开着时按 ⌘W 能关掉
            let bw2 = self.makeRegionWindow()
            self.later(0.15) {
                let hasMenuW = NSApp.mainMenu?.items.contains { item in
                    item.submenu?.items.contains {
                        $0.keyEquivalent.lowercased() == "w" && $0.action != nil
                    } ?? false
                } ?? false
                check("主菜单含 keyEquivalent = ⌘W 的关闭项", hasMenuW)
                let handled = NSApp.mainMenu?.performKeyEquivalent(
                    with: keyEvent(13, chars: "w", flags: .command)) ?? false
                check("⌘W 菜单快捷键被消费且直接关闭无标注窗口",
                      handled && !bw2.isVisible, "handled=\(handled), visible=\(bw2.isVisible)")
                self.windowHolder = nil
                self.runSection2()
            }
        }
    }

    // 2. Esc 阶梯语义：有选中先取消 → 空闲有未送出开 sheet（可点按钮）→ ⌘Esc 免确认强退
    func runSection2() {
        print("\n=== 2. Esc 阶梯语义、确认 sheet 不被画布盖住、⌘Esc 免确认 ===")
        let bw = makeRegionWindow()
        later(0.2) {
            let av = bw.canvasForTest
            bw.drawOneRectForTest()
            check("画完一个矩形后存在未送出内容", av.hasUnsavedAnnotations)

            // 模拟有选中对象时按 Esc：只取消选中，不开确认框也不关窗
            av.selectedKey = av.objects.keys.first
            av.keyDown(with: keyEvent(53, chars: "\u{1b}"))
            check("有选中对象时 Esc 只取消选中（窗口保留、不弹确认）",
                  av.selectedKey == nil && bw.isVisible && bw.attachedSheet == nil)

            // 空闲态（无选中、无手势）按 Esc：未送出内容 → 弹挂在窗口上的确认 sheet
            av.keyDown(with: keyEvent(53, chars: "\u{1b}"))
            check("空闲且有未送出标注时 Esc 弹出窗口 sheet（attachedSheet 非空，非被盖住的模态框）",
                  bw.isVisible && bw.attachedSheet != nil,
                  "visible=\(bw.isVisible), sheet=\(String(describing: bw.attachedSheet))")

            self.later(0.15) {
                self.sheetButton("继续编辑")?.performClick(nil)
                self.later(0.2) {
                    check("点 sheet「继续编辑」后确认框消失、窗口与标注都还在",
                          bw.attachedSheet == nil && bw.isVisible && av.hasUnsavedAnnotations,
                          "visible=\(bw.isVisible), sheet=\(bw.attachedSheet != nil)")

                    // 再 Esc 点「放弃修改」→ 真正关窗
                    av.keyDown(with: keyEvent(53, chars: "\u{1b}"))
                    self.later(0.15) {
                        let clicked = (self.sheetButton("放弃修改") != nil)
                        self.sheetButton("放弃修改")?.performClick(nil)
                        self.later(0.2) {
                            check("再 Esc 点 sheet「放弃修改」后窗口关闭",
                                  clicked && !bw.isVisible, "clicked=\(clicked), visible=\(bw.isVisible)")
                            self.windowHolder = nil
                            self.testCommandEsc()
                        }
                    }
                }
            }
        }
    }

    func testCommandEsc() {
        let bw = makeRegionWindow()
        later(0.2) {
            bw.drawOneRectForTest()
            // 直接对画布 firstResponder 发 ⌘Esc
            bw.focusCanvas()
            bw.firstResponder?.keyDown(with: keyEvent(53, chars: "\u{1b}", flags: .command))
            check("⌘Esc 在有未送出标注时不弹确认立即关窗",
                  !bw.isVisible && bw.attachedSheet == nil, "visible=\(bw.isVisible)")
            self.windowHolder = nil
            self.runSection3()
        }
    }

    // 3. 选区覆盖层：右键取消、可点确认/取消按钮、菜单栏穿透、边界钳制
    func runSection3() {
        print("\n=== 3. 区域选区覆盖层：鼠标可取消/确认、菜单栏穿透、边界钳制 ===")
        let view = RegionSelectionView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.menuBarHeight = 25
        var cancelled = 0
        var completed: [NSRect] = []
        view.onCancel = { cancelled += 1 }
        view.onSelectionComplete = { completed.append($0) }

        check("非选区的菜单栏条带 hitTest 返回 nil（点击穿透给系统菜单栏/状态栏）",
              view.hitTest(NSPoint(x: 40, y: 590)) == nil)
        check("画面主体区域 hitTest 命中选区视图（覆盖层仍可框选）",
              view.hitTest(NSPoint(x: 40, y: 300)) != nil)

        view.mouseDown(with: mouseEvent(.leftMouseDown, CGPoint(x: 100, y: 100)))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, CGPoint(x: 300, y: 250)))
        view.mouseUp(with: mouseEvent(.leftMouseUp, CGPoint(x: 300, y: 250)))
        check("松手后显示带取消/确认按钮的控制条",
              view.visibleControlBarFrame != nil && view.adjustmentBarView.subviews.contains(view.cancelButton)
              && view.adjustmentBarView.subviews.contains(view.confirmButton))

        view.cancelButton.performClick(nil)
        check("点控制条「取消」按钮触发取消回调、清空待确认选区并收起控制条",
              cancelled == 1 && view.pendingAdjustmentRect == nil && view.visibleControlBarFrame == nil)

        view.mouseDown(with: mouseEvent(.leftMouseDown, CGPoint(x: 100, y: 100)))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, CGPoint(x: 300, y: 250)))
        view.mouseUp(with: mouseEvent(.leftMouseUp, CGPoint(x: 300, y: 250)))
        view.rightMouseDown(with: mouseEvent(.rightMouseDown, CGPoint(x: 180, y: 170)))
        check("adjustable 态右键取消整张选区（onCancel 再次触发）", cancelled == 2)

        view.mouseDown(with: mouseEvent(.leftMouseDown, CGPoint(x: 120, y: 120)))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, CGPoint(x: 260, y: 240)))
        view.mouseUp(with: mouseEvent(.leftMouseUp, CGPoint(x: 260, y: 240)))
        view.confirmButton.performClick(nil)
        check("点控制条「确认」按钮按当前选区矩形完成回调",
              completed.last == NSRect(x: 120, y: 120, width: 140, height: 120) && cancelled == 2,
              "\(String(describing: completed.last))")

        // 反向拖出屏幕左/上边缘：选区本身先被钳在 bounds 内
        view.mouseDown(with: mouseEvent(.leftMouseDown, CGPoint(x: 400, y: 300)))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, CGPoint(x: -200, y: 750)))
        view.mouseUp(with: mouseEvent(.leftMouseUp, CGPoint(x: -200, y: 750)))
        check("反向拖出左/上屏外，选区钳在本屏范围内（0,300,400,300）",
              view.pendingAdjustmentRect == NSRect(x: 0, y: 300, width: 400, height: 300),
              "\(String(describing: view.pendingAdjustmentRect))")
        view.keyDown(with: keyEvent(53, chars: "\u{1b}"))

        // 协调器 anchorRect 同源钳制纯函数（含负坐标副屏）
        let clamped = RegionSelectionWindow.clampedScreenRect(
            viewRect: NSRect(x: -100, y: 50, width: 400, height: 200),
            screenFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1080))
        check("anchorRect 与裁图共用同源钳制：副屏负坐标 -2020 起算钳回 -1920、宽缩为 300",
              clamped == NSRect(x: -1920, y: 50, width: 300, height: 200), "\(clamped)")

        // 标注期切走应用：就地标注窗降到普通层级，切回恢复 27；窗口截图（无锚）保持普通层级
        let anchoredWin = AnnotationWindow(image: img, anchor: anchor, pixelSize: CGSize(width: 1000, height: 720))
        let normalLevel = NSWindow.Level.statusBar.rawValue + 2
        check("就地标注窗默认层级为 .statusBar+2（27）", anchoredWin.level.rawValue == normalLevel)
        anchoredWin.suspendAboveOtherApps()
        check("切到其它应用时标注窗降到普通层级（不浮在别家窗口上）", anchoredWin.level == .normal)
        anchoredWin.restoreAboveOtherApps()
        check("切回 AISnap 时标注窗恢复原层级", anchoredWin.level.rawValue == normalLevel)
        anchoredWin.close()

        runSection4()
    }

    // 4. 协调器取消幂等与热键失败回滚
    func runSection4() {
        print("\n=== 4. 协调器幂等取消 + 热键失败回滚 ===")
        var results: [Bool] = []   // 每次回调 append true（区分 nil）
        let coord = RegionSelectionWindow { capture in
            results.append(capture != nil)
        }
        coord.beginSelection()
        check("beginSelection 后处于等待选区状态", coord.isAwaitingSelection)
        coord.cancelSelection()
        check("cancelSelection 后退出等待选区且只回调一次 nil（取消）",
              !coord.isAwaitingSelection && results.count == 1 && results.first == false, "\(results)")
        coord.cancelSelection()
        coord.hideOverlays()
        check("重复取消/收层幂等：不会二次回调（光标 pop 也有幂等保护）",
              results.count == 1, "\(results)")

        // 热键提交回滚测试（走真实控制器 UI 刷新，不碰真实 Carbon 注册）
        let oldRegion = Preferences.shared.regionCaptureHotkey
        let oldWindow = Preferences.shared.windowCaptureHotkey
        defer {
            Preferences.shared.regionCaptureHotkey = oldRegion
            Preferences.shared.windowCaptureHotkey = oldWindow
        }
        let controller = SettingsWindowController()
        controller.visibleHeightProvider = { 1050 }
        controller.present()
        guard let window = controller.window else {
            check("设置窗口可打开", false)
            exit(1)
        }

        let baseCombo = HotkeyConfig(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(cmdKey))
        let failedCombo = HotkeyConfig(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey | shiftKey))
        Preferences.shared.regionCaptureHotkey = baseCombo
        var calls = 0
        controller.onHotkeysChanged = { calls += 1; return ["模拟：热键已被占用"] }
        controller.commitRecordedConfig(failedCombo, isRegion: true)
        let labels = allViews(window.contentView!).compactMap { $0 as? NSTextField }.map { $0.stringValue }
        check("新热键注册失败：偏好回滚为原组合而不是失败组合",
              Preferences.shared.regionCaptureHotkey == baseCombo,
              "\(Preferences.shared.regionCaptureHotkey.displayString)")
        check("失败时重新触发一次旧键注册以恢复热键监听（共回调 2 次）", calls == 2, "calls=\(calls)")
        check("状态区明确提示已保留原快捷键", labels.contains { $0.contains("已保留原快捷键") })

        controller.onHotkeysChanged = { calls += 1; return [] }
        calls = 0
        controller.commitRecordedConfig(failedCombo, isRegion: true)
        check("新热键注册成功：正常落盘新组合且只调用一次注册",
              Preferences.shared.regionCaptureHotkey == failedCombo && calls == 1,
              "\(Preferences.shared.regionCaptureHotkey.displayString), calls=\(calls)")
        window.close()
        print("\n汇总：通过 \(count - failures) 项，失败 \(failures) 项")
        exit(failures == 0 ? 0 : 1)
    }
}

let driver = Driver()
NSApp.delegate = driver
NSApp.run()
