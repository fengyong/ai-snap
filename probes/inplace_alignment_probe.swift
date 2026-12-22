// 就地编辑画布对齐探针（回归 2026-12-22 发现的几何错位）。
//
// 场景：工具栏折行后宽度大于窄选区时，窗口为避免出屏整体左移，而画布若固定在窗口 x=0
// 就会跟着一起左移，脱离用户刚框住的位置。旧探针只断言「窗口不出屏」，没断言
// 「画布在屏幕上的坐标 == 选区坐标」，因此错位在测试全绿的情况下上线。
//
//      run_probe inplace_alignment_probe "${ALL_SOURCES[@]}"
import Cocoa

setbuf(stdout, nil)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

_ = NSApplication.shared

let screenFrame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
let cg = CGContext(data: nil, width: 240, height: 180, bitsPerComponent: 8,
                   bytesPerRow: 240 * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
cg.setFillColor(NSColor.systemBlue.cgColor)
cg.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
let image = NSImage(cgImage: cg.makeImage()!, size: NSSize(width: 120, height: 90))

var windows: [AnnotationWindow] = []
defer { windows.forEach { $0.close() } }

print("=== 1. 屏幕右侧各位置的窄选区：画布屏幕坐标必须等于选区坐标 ===")
for offsetFromRight: CGFloat in [120, 320, 500, 600] {
    let anchor = NSRect(x: screenFrame.maxX - offsetFromRight, y: screenFrame.minY + 320,
                        width: 120, height: 90)
    let w = AnnotationWindow(image: image, anchor: anchor)
    windows.append(w)
    guard let canvas = w.contentView?.subviews.first(where: { $0 is AnnotationView }) else {
        check("找到画布视图", false)
        continue
    }
    let canvasMinX = w.frame.minX + canvas.frame.minX
    let canvasMinY = w.frame.minY + canvas.frame.minY
    check("距右缘 \(Int(offsetFromRight))pt：画布左边缘 == 选区左边缘",
          abs(canvasMinX - anchor.minX) < 0.5,
          "canvasX=\(canvasMinX) anchorX=\(anchor.minX) windowW=\(w.frame.width)")
    check("距右缘 \(Int(offsetFromRight))pt：画布底边 == 选区底边",
          abs(canvasMinY - anchor.minY) < 0.5,
          "canvasY=\(canvasMinY) anchorY=\(anchor.minY)")
    check("距右缘 \(Int(offsetFromRight))pt：外窗透明、只有画布绘制截图像素",
          !w.isOpaque && (w.backgroundColor?.alphaComponent ?? 1) == 0)
}

print("\n=== 2. 左侧选区与贴底选区（工具栏翻到上方）同样对齐 ===")
for (label, anchor) in [
    ("左侧常规选区", NSRect(x: screenFrame.minX + 100, y: screenFrame.minY + 320, width: 120, height: 90)),
    ("贴底选区（工具栏翻上方）", NSRect(x: screenFrame.minX + 600, y: screenFrame.minY + 5, width: 150, height: 100)),
] {
    let w = AnnotationWindow(image: image, anchor: anchor)
    windows.append(w)
    let canvas = w.contentView!.subviews.first { $0 is AnnotationView }!
    let cx = w.frame.minX + canvas.frame.minX
    let cy = w.frame.minY + canvas.frame.minY
    check("\(label)：画布左边缘与底边同时对齐",
          abs(cx - anchor.minX) < 0.5 && abs(cy - anchor.minY) < 0.5,
          "canvas=(\(cx), \(cy)) anchor=(\(anchor.minX), \(anchor.minY))")
}

print("\n=== 3. 画布尺寸必须等于选区尺寸，且整窗（含工具栏）留在屏内 ===")
// 旧探针只查左/底边：画布被缩放或裁掉一半也能全绿。
// 「工具栏点得到」这条原始诉求，则要求窗口右缘与顶缘都不出屏。
for offsetFromRight: CGFloat in [120, 320, 500, 600] {
    let anchor = NSRect(x: screenFrame.maxX - offsetFromRight, y: screenFrame.minY + 320,
                        width: 120, height: 90)
    let w = AnnotationWindow(image: image, anchor: anchor)
    windows.append(w)
    let canvas = w.contentView!.subviews.first { $0 is AnnotationView }!
    check("距右缘 \(Int(offsetFromRight))pt：画布宽高 == 选区宽高",
          abs(canvas.frame.width - anchor.width) < 0.5 && abs(canvas.frame.height - anchor.height) < 0.5,
          "canvas=\(canvas.frame.width)×\(canvas.frame.height) anchor=\(anchor.width)×\(anchor.height)")
    check("距右缘 \(Int(offsetFromRight))pt：整窗在屏内（工具栏点得到）",
          w.frame.minX >= screenFrame.minX - 0.5 && w.frame.maxX <= screenFrame.maxX + 0.5
            && w.frame.minY >= screenFrame.minY - 0.5 && w.frame.maxY <= screenFrame.maxY + 0.5,
          "window=\(w.frame) screen=\(screenFrame)")
}

print("\n=== 4. 贴底选区必须真的把工具栏翻到上方，而不是沉到屏外 ===")
// 画布在窗口内的 y 直接暴露朝向：工具栏在下时 canvas.frame.minY == toolbarHeight（> 0），
// 翻到上方时 == 0。旧探针只查「画布对齐」，于是「不翻上方、工具栏沉出屏」照样全绿。
do {
    let bottomAnchor = NSRect(x: screenFrame.minX + 600, y: screenFrame.minY + 5, width: 150, height: 100)
    let w = AnnotationWindow(image: image, anchor: bottomAnchor)
    windows.append(w)
    let canvas = w.contentView!.subviews.first { $0 is AnnotationView }!
    check("贴底选区：画布在窗口内贴底（minY == 0）→ 工具栏确实翻到了上方",
          abs(canvas.frame.minY) < 0.5, "canvas.minY=\(canvas.frame.minY)")
    check("贴底选区：窗口底边 == 选区底边（工具栏没有沉到屏外）",
          abs(w.frame.minY - bottomAnchor.minY) < 0.5,
          "window.minY=\(w.frame.minY) anchor.minY=\(bottomAnchor.minY)")

    let normalAnchor = NSRect(x: screenFrame.minX + 100, y: screenFrame.minY + 320, width: 120, height: 90)
    let w2 = AnnotationWindow(image: image, anchor: normalAnchor)
    windows.append(w2)
    let canvas2 = w2.contentView!.subviews.first { $0 is AnnotationView }!
    check("常规选区：画布在窗口内抬高（minY > 0）→ 工具栏确实挂在下方",
          canvas2.frame.minY > 0.5, "canvas.minY=\(canvas2.frame.minY)")
}

print("\n=== 5. ⌘D 调试面板开关前后，画布都不许漂移 ===")
// 2026-12-22 修复引入的真实回归：toggleDebugPanel 先让 resizeWindow 按**新**落点补偿画布，
// 随后又把窗口原点恢复成开关前的位置 —— 画布补偿没有跟着重算，于是画布跟着
// 「两个原点之差」漂走。这里让画布宽到 ⌘D 必然改窗口宽度、且加宽后窗口必须左移，
// 把漂移量放大到不可能被容差吃掉。
do {
    let canvasW = max(screenFrame.width * 0.8, 1200)
    let canvasH: CGFloat = 200
    let wideCG = CGContext(data: nil, width: Int(canvasW * 2), height: Int(canvasH * 2),
                           bitsPerComponent: 8, bytesPerRow: Int(canvasW * 2) * 4,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    wideCG.setFillColor(NSColor.systemGreen.cgColor)
    wideCG.fill(CGRect(x: 0, y: 0, width: canvasW * 2, height: canvasH * 2))
    let wideImage = NSImage(cgImage: wideCG.makeImage()!,
                            size: NSSize(width: canvasW, height: canvasH))

    let anchor = NSRect(x: screenFrame.minX + screenFrame.width * 0.1,
                        y: screenFrame.minY + 400, width: canvasW, height: canvasH)
    let w = AnnotationWindow(image: wideImage, anchor: anchor)
    windows.append(w)
    let canvas = w.contentView!.subviews.first { $0 is AnnotationView }!
    func canvasX() -> CGFloat { w.frame.minX + canvas.frame.minX }

    let widthBefore = w.frame.width
    check("⌘D 之前：画布左边缘 == 选区左边缘", abs(canvasX() - anchor.minX) < 0.5,
          "canvasX=\(canvasX()) anchorX=\(anchor.minX) windowW=\(widthBefore)")

    w.toggleDebugPanel()
    check("⌘D 打开面板后窗口确实变宽（否则这条路径没被走到）", w.frame.width > widthBefore + 0.5,
          "before=\(widthBefore) after=\(w.frame.width)")
    check("⌘D 打开面板后：画布左边缘仍 == 选区左边缘（不得跟着窗口漂移）",
          abs(canvasX() - anchor.minX) < 0.5,
          "canvasX=\(canvasX()) anchorX=\(anchor.minX) windowW=\(w.frame.width)")

    w.toggleDebugPanel()
    check("⌘D 再关一次：画布左边缘仍 == 选区左边缘（可重复）",
          abs(canvasX() - anchor.minX) < 0.5,
          "canvasX=\(canvasX()) anchorX=\(anchor.minX) windowW=\(w.frame.width)")
}

print("\n========================================")
print("通过 \(count - failures) 项，失败 \(failures) 项")
exit(failures == 0 ? 0 : 1)
