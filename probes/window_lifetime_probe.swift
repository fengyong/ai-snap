// 标注窗 / OCR 结果面板的生命周期探针 —— 真实 run loop + 真实持有链 + NSZombie。
//
// 2026-11-20 重写。旧版有两个致命缺陷，恰好让崩溃根因从眼皮底下溜走：
//   1. 判据只有「NSApp.windows 计数」，且探针**没有 run loop** ——
//      无 run loop 时已关窗口不会及时摘出列表，于是「false 泄漏」是假象，
//      把 isReleasedWhenClosed 置 true 的"修复"（83a216c）反而引入过度释放；
//   2. 探针本地 `let window` 强引用横跨 close()，把引用计数打高，
//      过度释放不会当场引爆 —— 探针全绿 ≠ 没有崩溃（11-16 起六份崩溃报告，
//      4289095 的「生命周期钉」净变化为零，同样挡不住，真机再崩）。
//
// 本版判据（run_all.sh 以 NSZombieEnabled=YES 运行本探针并 grep 僵尸消息）：
//   · 关窗 + run loop 排空后 weak 归 nil（真的释放了，不泄漏）；
//   · NSApp.windows 回到 baseline（不累积）；
//   · 主菜单随关清掉、再开时重建（菜单项 target 不悬挂）；
//   · 输出里不得出现 "message sent to deallocated instance"
//     （出现 = 过度释放，runner 直接判红 —— 这正是旧版测不到的崩溃根因）。
//
// 持有链与生产一致：
//   · AnnotationWindow —— 唯一强引用是 holder（模拟 AppDelegate.annotationWindow），
//     onClose 里置 nil（AppDelegate.swift 的真实闭包语义）；
//   · OCRResultWindow —— 唯一强引用是 holder（模拟 AnnotationWindow.ocrResultWindow），
//     onClose（windowWillClose 触发）里置 nil。
// 探针不额外持有横跨 close() 的强引用。
//
//      run_probe window_lifetime_probe   "${ALL_SOURCES[@]}"
import Cocoa

setbuf(stdout, nil)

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
    NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    img.unlockFocus()
    return img
}

func makeAnnotationWindow() -> AnnotationWindow {
    AnnotationWindow(image: blankImage(800, 500), anchor: nil,
                     pixelSize: CGSize(width: 800, height: 500))
}

class Driver: NSObject, NSApplicationDelegate {
    var awHolder: AnnotationWindow?
    var ocrHolder: OCRResultWindow?
    weak var awWeak: AnnotationWindow?
    weak var ocrWeak: OCRResultWindow?
    var round = 0
    let rounds = 3
    var baseline = 0
    var phase = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        baseline = NSApp.windows.count
        print("=== AnnotationWindow / OCRResultWindow：真实持有链 × \(rounds) 轮（NSZombie 下跑）===\n")
        nextRound()
    }
    func later(_ s: TimeInterval, _ f: @escaping () -> Void) {
        Timer.scheduledTimer(withTimeInterval: s, repeats: false) { _ in f() }
    }
    func nextRound() {
        round += 1
        if round > rounds { finish(); return }
        phase = 0
        let aw = makeAnnotationWindow()
        awHolder = aw
        awWeak = aw
        aw.onClose = { [weak self] in self?.awHolder = nil }
        aw.makeKeyAndOrderFront(nil)
        check("轮\(round): 开窗后主菜单已建立（菜单项 target = 本窗口）",
              NSApp.mainMenu != nil && !NSApp.mainMenu!.items.isEmpty)
        later(0.3) { self.step() }
    }
    func step() {
        phase += 1
        switch phase {
        case 1:
            awHolder?.close()
            later(0.5) { self.step() }
        case 2:
            check("轮\(round) AW: 关窗排空后 weak 归 nil（真的释放，不泄漏）", awWeak == nil)
            check("轮\(round) AW: NSApp.windows 回到 baseline", NSApp.windows.count == baseline,
                  "baseline=\(baseline) → \(NSApp.windows.count)")
            check("轮\(round) AW: 主菜单随关清掉（target 不悬挂）", NSApp.mainMenu == nil)
            // OCR 面板：所有者持有链
            let panel = OCRResultWindow(items: [])
            ocrHolder = panel
            ocrWeak = panel
            panel.onClose = { [weak self] in self?.ocrHolder = nil }
            panel.makeKeyAndOrderFront(nil)
            later(0.3) { self.step() }
        case 3:
            ocrHolder?.close()
            later(0.5) { self.step() }
        case 4:
            check("轮\(round) OCR: 关窗排空后 weak 归 nil（真的释放，不泄漏）", ocrWeak == nil)
            check("轮\(round) OCR: NSApp.windows 回到 baseline", NSApp.windows.count == baseline,
                  "baseline=\(baseline) → \(NSApp.windows.count)")
            nextRound()
        default:
            finish()
        }
    }
    func finish() {
        // 收尾：再开一个标注窗，验证菜单重建没有误伤下一个会话
        let aw = makeAnnotationWindow()
        awHolder = aw
        aw.onClose = { [weak self] in self?.awHolder = nil }
        check("收尾：再开标注窗时主菜单已重建",
              NSApp.mainMenu != nil && !NSApp.mainMenu!.items.isEmpty)
        aw.close()
        later(0.5) {
            check("收尾：窗口与菜单都干净",
                  NSApp.windows.count == self.baseline && NSApp.mainMenu == nil,
                  "windows=\(NSApp.windows.count) mainMenu=\(NSApp.mainMenu == nil ? "nil" : "非 nil")")
            print()
            if failures == 0 { print("通过 \(count) 项，失败 0 项"); exit(0) }
            print("通过 \(count - failures) 项，失败 \(failures) 项"); exit(1)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let driver = Driver()
app.delegate = driver
app.run()