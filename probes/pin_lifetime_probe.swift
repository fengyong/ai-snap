// 贴图（Pin）窗口的生命周期探针 —— 真实 run loop + 真实持有链 + NSZombie。
//
// 2026-11-20 重写。旧版有两个致命缺陷，恰好让崩溃根因从眼皮底下溜走：
//   1. 判据只有「NSApp.windows 计数」，且探针**没有 run loop** ——
//      无 run loop 时已关窗口不会及时摘出列表，于是「false 泄漏」是假象，
//      把 isReleasedWhenClosed 置 true 的"修复"反而引入过度释放；
//   2. 探针本地 `let pin` 强引用横跨 close()，把引用计数打高，
//      过度释放不会当场引爆 —— 探针全绿 ≠ 没有崩溃（11-16 起六份崩溃报告）。
//
// 本版判据（run_all.sh 以 NSZombieEnabled=YES 运行本探针并 grep 僵尸消息）：
//   · 关窗 + run loop 排空后 weak 归 nil（真的释放了，不泄漏）；
//   · NSApp.windows 回到 baseline（不累积）；
//   · PinManager.count 归零（unregister 确实执行）；
//   · 输出里不得出现 "message sent to deallocated instance"
//     （出现 = 过度释放，runner 直接判红 —— 这正是旧版测不到的崩溃根因）。
//
// 持有链与生产一致：PinManager.shared.pin() 返回后调用方丢弃返回值
//（AnnotationWindow.pinImage 是唯一生产调用方），管理器数组是唯一强引用，
// close() override 里 unregister 摘掉它。探针不额外持有强引用。
//
//      run_probe pin_lifetime_probe    Sources/Pin/PinWindow.swift Sources/Pin/PinManager.swift \
//                                      Sources/Export/ImageEncode.swift
import Cocoa

setbuf(stdout, nil)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

func makeImage(_ w: Int, _ h: Int) -> NSImage {
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus()
    NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    img.unlockFocus()
    return img
}

class Driver: NSObject, NSApplicationDelegate {
    var round = 0
    let rounds = 5
    weak var weakPin: PinWindow?
    var baseline = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        baseline = NSApp.windows.count
        print("=== PinWindow：真实持有链 × \(rounds) 轮（NSZombie 下跑）===\n")
        openPin()
    }
    func later(_ s: TimeInterval, _ f: @escaping () -> Void) {
        Timer.scheduledTimer(withTimeInterval: s, repeats: false) { _ in f() }
    }
    func openPin() {
        round += 1
        // 生产路径：pin() 登记进管理器数组，返回值丢弃（唯一强引用在管理器）
        weakPin = PinManager.shared.pin(makeImage(400, 300))
        later(0.3) { self.closePin() }
    }
    func closePin() {
        weakPin?.close()
        later(0.5) { self.assertRound() }
    }
    func assertRound() {
        check("轮\(round): 关窗排空后 weak 归 nil（真的释放，不泄漏）", weakPin == nil)
        check("轮\(round): NSApp.windows 回到 baseline", NSApp.windows.count == baseline,
              "baseline=\(baseline) → \(NSApp.windows.count)")
        check("轮\(round): PinManager.count 归零", PinManager.shared.count == 0,
              "count=\(PinManager.shared.count)")
        if round >= rounds {
            print()
            if failures == 0 { print("通过 \(count) 项，失败 0 项"); exit(0) }
            print("通过 \(count - failures) 项，失败 \(failures) 项"); exit(1)
        }
        openPin()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let driver = Driver()
app.delegate = driver
app.run()