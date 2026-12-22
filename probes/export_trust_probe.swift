// 导出信任链路探针（2026-12-22 深审 P0/P1 回归）：
// 1. 放大镜不得穿透马赛克读取原图（含先加放大镜、后加马赛克与删除马赛克后的缓存失效）
// 2. OCR 输入图像是合成后的对外图像（打码区域已糊平），而非未打码原图
// 3. 未送出指纹覆盖水印、alpha 与亚点移动；纯水印也有未送出保护
// 4. OCR 结果失效：识别后画布再改动，旧面板与旧识别框必须作废（否则能复制过期文字）
// 5. 安全底图缓存键：不相交短路不得误伤、部分重叠判据不得偏、移动已有打码必须失效
// 6. 真实主循环：识别途中改动 → 在跑任务整条作废；Enter 复制并关闭既释放窗口又补上文件 URL
//
//      run_probe export_trust_probe "${ALL_SOURCES[@]}"
import Cocoa

setbuf(stdout, nil)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

// 探针可重复单独运行：清掉自身偏好域上次运行残留的水印状态，保证初值确定
Preferences.shared.watermarkEnabled = false
Preferences.shared.watermarkText = "PROBE-INITIAL"

func makeStripeImage(pxW: Int, pxH: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
                        bytesPerRow: pxW * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
    var x = Int(Double(pxW) * 0.2)
    while x < Int(Double(pxW) * 0.75) {
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: x, y: Int(Double(pxH) * 0.2), width: 4, height: Int(Double(pxH) * 0.6)))
        x += 8
    }
    return ctx.makeImage()!
}

/// 先把任意像素格式归一化成 RGBA8888，再统计指定圆半径内（或方形内）的红色通道亮度
func stats(in cg: CGImage, centerX: Int, centerY: Int, halfSpan: Int, circle: Bool = false) -> (mean: Double, std: Double, min: Int, max: Int) {
    let w = cg.width, h = cg.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    pixels.withUnsafeMutableBytes { rawBuf in
        let ctx = CGContext(data: rawBuf.baseAddress, width: w, height: h,
                            bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    var values: [Double] = []
    for dy in -halfSpan...halfSpan {
        for dx in -halfSpan...halfSpan where !circle || (dx * dx + dy * dy <= halfSpan * halfSpan) {
            let x = centerX + dx, y = centerY + dy
            guard x >= 0, x < w, y >= 0, y < h else { continue }
            values.append(Double(pixels[(y * w + x) * 4]))
        }
    }
    let mean = values.reduce(0, +) / Double(max(values.count, 1))
    let variance = values.reduce(0.0) { $0 + pow($1 - mean, 2) } / Double(max(values.count, 1))
    return (mean, sqrt(variance), values.map(Int.init).min() ?? 0, values.map(Int.init).max() ?? 0)
}

func outputCG(_ image: NSImage) -> CGImage? {
    image.representations.compactMap { $0 as? NSBitmapImageRep }.first?.cgImage
        ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

/// 白底黑字的清晰文字图（1x：像素尺寸 == 点尺寸）。
///
/// §6 的 OCR 阶段**必须**用有真文字的图：纯条纹图 Vision 会返回空 items，
/// 于是「结果面板没弹出」在回调被正常处理时也成立 —— 晚到断言就成了真空通过。
func makeTextImage(pxW: Int, pxH: Int) -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: pxW, height: pxH).fill()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 48, weight: .bold),
        .foregroundColor: NSColor.black,
    ]
    // 文字放在上半部；§6 的打码一律加在下半部，绝不盖住文字
    ("AISNAP TEST 987654321" as NSString).draw(at: CGPoint(x: 20, y: pxH - 110),
                                              withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

print("=== 1. 放大镜不得穿透马赛克（含缓存失效） ===")
do {
    let raw = makeStripeImage(pxW: 1200, pxH: 800)
    let view = AnnotationView(image: NSImage(cgImage: raw, size: NSSize(width: 600, height: 400)),
                              pixelSize: CGSize(width: 1200, height: 800))
    let mag = MagnifierShape(center: CGPoint(x: 300, y: 200), radius: 60, zoom: 2.5,
                             color: .red, lineWidth: 3, hitTestColorKey: 2)
    mag.sourceImage = raw
    mag.pixelScale = 2   // 与 MagnifierToolHandler 注入的实测像素倍率一致
    view.objects[2] = mag
    view.zOrder = [2]

    let rawOnlyStats = stats(in: outputCG(view.compositeImage())!, centerX: 600, centerY: 400, halfSpan: 50, circle: true)
    check("未打码时放大镜内确实有原始条纹（前置对照）", rawOnlyStats.std > 40,
          "std=\(rawOnlyStats.std)")

    // 放大镜已在画布上，之后才加马赛克 —— 同时覆盖「后加打码」与「换安全底图缓存」
    let red = RedactionShape(center: CGPoint(x: 300, y: 200), width: 220, height: 120,
                             style: .mosaic(blockSize: 16), hitTestColorKey: 1)
    red.sourceImage = raw
    red.pixelScale = 2
    view.objects[1] = red
    view.zOrder = [1, 2]   // 放大镜在上层，zOrder 顺序会触发穿透，除非走安全底图

    let covered = stats(in: outputCG(view.compositeImage())!, centerX: 600, centerY: 400, halfSpan: 50, circle: true)
    check("后加马赛克后，放大镜重叠区不再是原图条纹（马赛克被透视而非穿透）",
          covered.std < 25 && covered.min > 80 && covered.max < 180,
          "mean=\(covered.mean) std=\(covered.std) min=\(covered.min) max=\(covered.max)")

    // 移除马赛克后必须恢复透视原图，验证安全底图缓存失效
    view.objects.removeValue(forKey: 1)
    view.zOrder = [2]
    let afterRemove = stats(in: outputCG(view.compositeImage())!, centerX: 600, centerY: 400, halfSpan: 50, circle: true)
    check("移除马赛克后放大镜恢复显示原图内容", afterRemove.std > 40, "std=\(afterRemove.std)")
}

print("\n=== 2. OCR 输入源是含打码的对外图像 ===")
do {
    let raw = makeStripeImage(pxW: 1200, pxH: 800)
    let w = AnnotationWindow(image: NSImage(cgImage: raw, size: NSSize(width: 600, height: 400)), anchor: nil)
    let view = w.contentView!.subviews.compactMap { $0 as? AnnotationView }.first!
    let red = RedactionShape(center: CGPoint(x: 300, y: 200), width: 220, height: 120,
                             style: .mosaic(blockSize: 24), hitTestColorKey: 1)
    red.sourceImage = raw
    red.pixelScale = 2
    view.objects[1] = red
    view.zOrder = [1]

    let rawStats = stats(in: raw, centerX: 600, centerY: 400, halfSpan: 60)
    let ocrOut = w.makeOCROutputImage()!
    let ocrStats = stats(in: ocrOut.image, centerX: Int(300 * ocrOut.image.width / Int(600)), centerY: Int(200 * ocrOut.image.height / Int(400)), halfSpan: 60)
    // 取样框横跨若干马赛克块，块间均值有细微差别（std 约 10–15），
    // 但块平均后绝不会再出现原图的纯黑 0 / 纯白 255 极值；原图 std≈127、极值 0/255。
    check("OCR 输入中打码区域已糊平（无原图黑白极值，对比度大幅压低）",
          rawStats.std > 80 && ocrStats.std < 25 && ocrStats.min > 80 && ocrStats.max < 180,
          "raw std=\(rawStats.std) ocr std=\(ocrStats.std) min=\(ocrStats.min) max=\(ocrStats.max) mean=\(ocrStats.mean)")
    w.close()
}

print("\n=== 3. 未送出指纹覆盖水印、alpha 与亚点移动 ===")
do {
    let cg = makeStripeImage(pxW: 800, pxH: 400)
    let view = AnnotationView(image: NSImage(cgImage: cg, size: NSSize(width: 400, height: 200)),
                              pixelSize: CGSize(width: 800, height: 400))
    check("初始无标注无水印 → 无未送出内容", !view.hasUnsavedAnnotations)
    view.watermarkConfig.enabled = true
    check("仅开启水印（无对象）→ 有未送出内容", view.hasUnsavedAnnotations)
    view.markContentExported()
    check("导出水印后未再改 → 无未送出内容", !view.hasUnsavedAnnotations)
    view.watermarkConfig.text = "WATERMARK-\(UUID().uuidString)"
    check("导出后改水印文字 → 有未送出内容", view.hasUnsavedAnnotations)

    let baseRed = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let rect = RectangleShape(center: CGPoint(x: 100.51, y: 100), width: 80, height: 60,
                              color: baseRed, hitTestColorKey: 1)
    view.objects[1] = rect
    view.zOrder = [1]
    view.markContentExported()
    rect.color = baseRed.withAlphaComponent(0.2)
    check("alpha 1.0 → 0.2 → 有未送出内容", view.hasUnsavedAnnotations)
    view.markContentExported()
    rect.move(by: CGVector(dx: 0.6, dy: 0))
    check("移动 0.6pt（100.51→101.11）→ 有未送出内容", view.hasUnsavedAnnotations)
}

print("\n=== 4. OCR 结果失效：识别后画布再改动，旧面板与旧识别框必须作废 ===")
// 这条链路是 12-22 那批修复的 P0（否则用户能复制到打码之前的过期文字），
// 在此之前整个 probes/ 里零覆盖 —— 面板是私有引用，没有任何可观测出口。
_ = NSApplication.shared   // presentOCRResults 会走 NSApp.activate，先把共享实例建起来
do {
    let raw = makeStripeImage(pxW: 1200, pxH: 800)
    let w = AnnotationWindow(image: NSImage(cgImage: raw, size: NSSize(width: 600, height: 400)), anchor: nil)
    let view = w.contentView!.subviews.compactMap { $0 as? AnnotationView }.first!

    check("初始：无面板、无在跑任务、无识别框",
          !w.ocrSnapshot.panelOpen && !w.ocrSnapshot.inFlight && view.ocrHighlights.isEmpty,
          "panel=\(w.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

    w.presentOCRResults([RecognizedText(text: "订单号 12345",
                                        box: CGRect(x: 20, y: 20, width: 120, height: 24))])
    check("展示结果后：面板打开、画布有识别框",
          w.ocrSnapshot.panelOpen && view.ocrHighlights.count == 1,
          "panel=\(w.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

    // 阴性对照：指纹没变（只移动选中框、悬停指示这类不改导出内容的操作）不得误关面板。
    // 少了这一条，「内容一变就无脑关面板」这种过度实现也能全绿。
    view.onContentSnapshotChanged?()
    check("内容未变时再次通知 → 面板与识别框都还在（不得误关）",
          w.ocrSnapshot.panelOpen && view.ocrHighlights.count == 1,
          "panel=\(w.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

    // 真改动：补一块打码 —— 正是「旧结果可继续复制」那个洞的触发方式
    let red = RedactionShape(center: CGPoint(x: 300, y: 200), width: 220, height: 120,
                             style: .mosaic(blockSize: 16), hitTestColorKey: 1)
    red.sourceImage = raw
    red.pixelScale = 2
    view.objects[1] = red
    view.zOrder = [1]
    view.onContentSnapshotChanged?()
    check("补加打码后：旧面板已关、旧识别框已清空（不能继续复制过期文字）",
          !w.ocrSnapshot.panelOpen && view.ocrHighlights.isEmpty,
          "panel=\(w.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

    // 再展示一次、再改一次：作废必须可重复，不能只生效头一回
    w.presentOCRResults([RecognizedText(text: "再次识别",
                                        box: CGRect(x: 40, y: 40, width: 80, height: 20))])
    view.objects.removeValue(forKey: 1)
    view.zOrder = []
    view.onContentSnapshotChanged?()
    check("再次展示后删掉打码 → 同样作废（可重复）",
          !w.ocrSnapshot.panelOpen && view.ocrHighlights.isEmpty,
          "panel=\(w.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

    w.close()
}

print("\n=== 5. 安全底图缓存键：不相交短路 / 部分重叠 / 移动已有打码 ===")
// §1 只覆盖了「无打码 ↔ 有打码」两种状态，而那条路径恰好绕开了带 key 的缓存
// （无打码时 privacySafeBaseImage 在 redactionKeys.isEmpty 就提前返回）。
// 真正会命中缓存、也真正会因缓存键陈旧而穿透的，是「打码一直在、只是变了」：
// 移动、缩放、改样式 —— 这里逐条补上。
do {
    let raw = makeStripeImage(pxW: 1200, pxH: 800)
    // 放大镜：圆心 (300,200)、半径 60、2.5× → 取样半径 24pt → 取样区 (276,176)-(324,224)
    func makeMag() -> MagnifierShape {
        let m = MagnifierShape(center: CGPoint(x: 300, y: 200), radius: 60, zoom: 2.5,
                               color: .red, lineWidth: 3, hitTestColorKey: 2)
        m.sourceImage = raw
        m.pixelScale = 2
        return m
    }
    func makeRed(_ center: CGPoint, _ w: CGFloat, _ h: CGFloat) -> RedactionShape {
        let r = RedactionShape(center: center, width: w, height: h,
                               style: .mosaic(blockSize: 16), hitTestColorKey: 1)
        r.sourceImage = raw
        r.pixelScale = 2
        return r
    }
    func makeView() -> AnnotationView {
        AnnotationView(image: NSImage(cgImage: raw, size: NSSize(width: 600, height: 400)),
                       pixelSize: CGSize(width: 1200, height: 800))
    }

    // 5a. 打码存在但与取样区不相交 → 短路回原图。
    // 这条守的是「短路不得误伤」：判错方向只会让镜面多合成一次，绝不能把没打码的地方糊掉。
    do {
        let view = makeView()
        view.objects[2] = makeMag()
        view.objects[1] = makeRed(CGPoint(x: 100, y: 350), 220, 120)
        view.zOrder = [1, 2]
        let s = stats(in: outputCG(view.compositeImage())!,
                      centerX: 600, centerY: 400, halfSpan: 50, circle: true)
        check("打码与取样区不相交 → 镜面仍是原图条纹（短路不得误伤）", s.std > 40, "std=\(s.std)")
    }

    // 5b. 打码只盖住取样区的左半 → 镜面左半必须糊平、右半必须仍是原图条纹。
    // 这条守的是「相交判据不能偏」：偏小会把打码边缘漏成穿透，偏大会把旁边糊掉。
    // 取样区 x 276..324；打码盖 252..300 = 取样区左半。
    // 镜面内换算：lensX = 240 + (sampleX - 276) × 2.5，输出像素 = 画布点 × 2。
    do {
        let view = makeView()
        view.objects[2] = makeMag()
        view.objects[1] = makeRed(CGPoint(x: 276, y: 200), 48, 48)
        view.zOrder = [1, 2]
        let cg = outputCG(view.compositeImage())!
        let left = stats(in: cg, centerX: 600 - 70, centerY: 400, halfSpan: 20)
        let right = stats(in: cg, centerX: 600 + 70, centerY: 400, halfSpan: 20)
        check("部分重叠：镜面左半（打码覆盖侧）已糊平",
              left.std < 25 && left.min > 80 && left.max < 180,
              "mean=\(left.mean) std=\(left.std) min=\(left.min) max=\(left.max)")
        check("部分重叠：镜面右半（未覆盖侧）仍是原图条纹", right.std > 40,
              "mean=\(right.mean) std=\(right.std) min=\(right.min) max=\(right.max)")
    }

    // 5c. 同一块打码从「不相交」移到「相交」→ 缓存键必须失效，镜面跟着变。
    // 这是带 key 的 safeBaseCache 唯一会被真正命中的路径。
    do {
        let view = makeView()
        view.objects[2] = makeMag()
        let red = makeRed(CGPoint(x: 100, y: 350), 220, 120)
        view.objects[1] = red
        view.zOrder = [1, 2]
        let before = stats(in: outputCG(view.compositeImage())!,
                           centerX: 600, centerY: 400, halfSpan: 50, circle: true)
        red.center = CGPoint(x: 300, y: 200)
        let after = stats(in: outputCG(view.compositeImage())!,
                          centerX: 600, centerY: 400, halfSpan: 50, circle: true)
        check("移动已有打码 → 安全底图缓存键失效，镜面由条纹变为糊平",
              before.std > 40 && after.std < 25 && after.min > 80 && after.max < 180,
              "before std=\(before.std) after std=\(after.std) min=\(after.min) max=\(after.max)")
    }
}

// ── 6. 真实主循环：识别途中改动 + Enter 复制并关闭 ──
final class ClipboardDriver: NSObject, NSApplicationDelegate {
    let image: NSImage
    var holder: AnnotationWindow?
    weak var weakWindow: AnnotationWindow?
    let pasteboard = NSPasteboard.general
    let saved: [[(String, Data)]]
    var done = false

    override init() {
        saved = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t.rawValue, $0) } }
        }
        image = NSImage(cgImage: makeStripeImage(pxW: 800, pxH: 500), size: NSSize(width: 400, height: 250))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        runOCRInFlightPhase()
    }

    /// 阶段一：识别途中画布再改动 → 在跑任务必须整条作废，事后不得冒出面板。
    ///
    /// 这条必须跑在真实主循环里：Vision 的回调是 `DispatchQueue.main.async`，
    /// 手动 spin run loop 不可靠，只有 NSApplication.run 才保证它落地。
    ///
    /// **两段式**：先做阳性对照（这张图确实能被 Vision 读出文字并弹面板），
    /// 再做失效对照（识别途中改画布 → 回调被丢弃、面板始终不弹）。
    /// 少了阳性对照，第二段的「面板没弹」在「Vision 返回空结果」时也成立。
    private func runOCRInFlightPhase() {
        let textImage = NSImage(cgImage: makeTextImage(pxW: 800, pxH: 500),
                                size: NSSize(width: 800, height: 500))
        let ocrWindow = AnnotationWindow(image: textImage, anchor: nil)
        let view = ocrWindow.contentView!.subviews.compactMap { $0 as? AnnotationView }.first!
        ocrWindow.makeKeyAndOrderFront(nil)

        // ── 阳性对照 ──
        // 30 秒是**上限**而不是预算：轮询每 50ms 一次，命中就立刻返回。
        // 放宽它是因为 Vision 首次 `.accurate` 请求要加载模型，冷启动可能超过 10 秒 ——
        // 超时判负会把「模型还在加载」误报成「这张图读不出文字」。
        ocrWindow.runOCR()
        waitFor(30, { ocrWindow.ocrSnapshot.panelOpen }) {
            check("阳性对照：正常识别确实弹出了结果面板（证明这张图在当前机器 Vision 下读得出文字）",
                  ocrWindow.ocrSnapshot.panelOpen && !view.ocrHighlights.isEmpty,
                  "panel=\(ocrWindow.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

            // 收干净：改一次内容 → 面板关闭、识别框清空（顺带在主循环里复验 §4 那条链路）
            self.addRedaction(to: view, key: 9,
                              rect: CGRect(x: 40, y: 40, width: 200, height: 80),
                              source: textImage)
            check("阳性对照收尾：改内容后旧面板与识别框都已作废",
                  !ocrWindow.ocrSnapshot.panelOpen && view.ocrHighlights.isEmpty,
                  "panel=\(ocrWindow.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")

            self.startInvalidationPhase(ocrWindow: ocrWindow, view: view, textImage: textImage)
        }
    }

    /// 失效对照：识别途中改画布 → 在跑任务作废，晚到的回调整条丢弃。
    private func startInvalidationPhase(ocrWindow: AnnotationWindow, view: AnnotationView,
                                       textImage: NSImage) {
        let gen0 = ocrWindow.ocrSnapshot.generation
        ocrWindow.runOCR()
        check("发起第二次识别后进入在跑态且代号递增",
              ocrWindow.ocrSnapshot.inFlight && ocrWindow.ocrSnapshot.generation == gen0 + 1,
              "inFlight=\(ocrWindow.ocrSnapshot.inFlight) gen=\(ocrWindow.ocrSnapshot.generation)")

        // 回调落地**之前**立即改画布（再加一块打码）：内容指纹变了
        addRedaction(to: view, key: 10,
                     rect: CGRect(x: 300, y: 40, width: 200, height: 80),
                     source: textImage)
        check("识别途中内容变化 → 在跑任务被作废（忙态复位、代号再递增）",
              !ocrWindow.ocrSnapshot.inFlight && ocrWindow.ocrSnapshot.generation == gen0 + 2,
              "inFlight=\(ocrWindow.ocrSnapshot.inFlight) gen=\(ocrWindow.ocrSnapshot.generation)")

        // 阳性对照已经证明这张图读得出文字，所以这里「面板没弹」只可能是因为回调被丢弃。
        // 5 秒是等回调**落地**的余量：Vision 此时已经热身过（阳性对照刚跑完），
        // 正常远快于这个数；给足是为了不出现「回调还没到、断言就已经通过」的假绿。
        Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            guard let self else { return }
            check("过期识别回调被丢弃：面板始终未弹出、画布无识别框",
                  !ocrWindow.ocrSnapshot.panelOpen && view.ocrHighlights.isEmpty,
                  "panel=\(ocrWindow.ocrSnapshot.panelOpen) boxes=\(view.ocrHighlights.count)")
            ocrWindow.close()
            self.runClipboardPhase()
        }
    }

    /// 往画布上加一块打码并触发内容变化通知。打码一律加在下半部，不碰 §6 的文字。
    private func addRedaction(to view: AnnotationView, key: UInt32, rect: CGRect, source: NSImage) {
        let red = RedactionShape(center: CGPoint(x: rect.midX, y: rect.midY),
                                 width: rect.width, height: rect.height,
                                 style: .mosaic(blockSize: 12), hitTestColorKey: key)
        red.sourceImage = outputCG(source)
        red.pixelScale = 1
        view.objects[key] = red
        view.zOrder = view.zOrder + [key]
        view.onContentSnapshotChanged?()
    }

    /// 在主循环里轮询到条件成立或超时，然后回调。
    private func waitFor(_ timeout: TimeInterval, _ cond: @escaping () -> Bool,
                         then next: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if cond() || Date() >= deadline { next(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
        }
        poll()
    }

    /// 阶段二：Enter「复制并关闭」既释放窗口，又把文件 URL 写进剪贴板。
    private func runClipboardPhase() {
        holder = AnnotationWindow(image: image, anchor: nil)
        weakWindow = holder
        holder?.onClose = { [weak self] in self?.holder = nil }
        holder?.makeKeyAndOrderFront(nil)
        pasteboard.clearContents()
        holder?.copyAndClose()
        Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            guard let self else { return }
            let urls = (self.pasteboard.pasteboardItems ?? []).compactMap {
                $0.string(forType: .fileURL)
            }
            let existing = urls.filter {
                if let u = URL(string: $0), FileManager.default.fileExists(atPath: u.path) {
                    try? FileManager.default.removeItem(at: u)
                    return true
                }
                return false
            }
            check("Enter 复制并关闭后窗口已释放", self.weakWindow == nil,
                  "weakNil=\(self.weakWindow == nil)")
            check("Enter 关窗后剪贴板仍有文件 URL 且文件存在", !urls.isEmpty && existing.count == urls.count,
                  "urls=\(urls.count) existing=\(existing.count)")
            self.restoreClipboard()
            print("\n========================================")
            print("通过 \(count - failures) 项，失败 \(failures) 项")
            exit(failures == 0 ? 0 : 1)
        }
    }

    func restoreClipboard() {
        pasteboard.clearContents()
        let items = saved.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (rawType, data) in pairs {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawType))
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
let driver = ClipboardDriver()
NSApplication.shared.delegate = driver
NSApplication.shared.run()
