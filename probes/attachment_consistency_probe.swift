// 附着与几何一致性探针（回归 P1-2 / P2-6）：
// 父对象旋转、缩放（含拖拽中）、文字提交与 editText 撤销/重做后，附着箭头端点必须始终等于
// 附着锚点的当前世界坐标；直接旋转已附着箭头会解除其附着且 ⌘Z 恢复附着与端点；
// 自由笔画旋转后手柄与吸附点跟可见笔画一致。
//
//      run_probe attachment_consistency_probe "${ALL_SOURCES[@]}"
import Cocoa

setbuf(stdout, nil)

var failures = 0
var count = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    count += 1
    print("  \(ok ? "✅" : "❌") \(label)\(detail.isEmpty ? "" : "  → \(detail)")")
    if !ok { failures += 1 }
}

func mouse(_ type: NSEvent.EventType, _ p: CGPoint,
           flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: 0,
                       windowNumber: 0, context: nil, eventNumber: 0,
                       clickCount: 1, pressure: 1)!
}
func drag(_ view: AnnotationView, _ points: [CGPoint], flags: NSEvent.ModifierFlags = []) {
    view.mouseDown(with: mouse(.leftMouseDown, points[0], flags: flags))
    for p in points.dropFirst() {
        view.mouseDragged(with: mouse(.leftMouseDragged, p, flags: flags))
    }
    view.mouseUp(with: mouse(.leftMouseUp, points[points.count - 1], flags: flags))
}
func blankImage(_ w: CGFloat, _ h: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: w, height: h))
    img.lockFocus(); NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill(); img.unlockFocus()
    return img
}
func near(_ a: CGPoint, _ b: CGPoint, tolerance: CGFloat = 0.5) -> Bool {
    hypot(a.x - b.x, a.y - b.y) < tolerance
}

func makeParentAndArrow() -> (AnnotationView, RectangleShape, UInt32, Arrow, UInt32) {
    let view = AnnotationView(image: blankImage(1000, 700))
    let rect = RectangleShape(center: CGPoint(x: 350, y: 250), width: 300, height: 300,
                              color: .black, hitTestColorKey: 10)
    let onEdge = CGPoint(x: 500, y: 250)
    let param = rect.perimeterParameter(for: onEdge)
    let att = Attachment(parentKey: 10, anchorType: .perimeter(parameter: param))
    let arrow = Arrow(startPoint: CGPoint(x: 650, y: 380), endPoint: onEdge,
                      color: .red, hitTestColorKey: 20)
    arrow.endAttachment = att
    view.objects[10] = rect
    view.objects[20] = arrow
    view.zOrder = [10, 20]
    return (view, rect, 10, arrow, 20)
}

print("=== 1. 父形状旋转 / 缩放时，箭头端点实时跟随附着锚点 ===")
// 每条「贴合」断言都配一条「确实变了」的对照：右侧期望值来自生产 resolver，
// 左侧是被同一个 resolver 刷新的端点 —— 两者相等在「什么都没发生」时也成立。
// 没有对照的话，拖拽手势压根没生效（没进 .rotating / .scaling）也能全绿。
do {
    let (view, _, _, arrow, _) = makeParentAndArrow()
    view.selectedKey = 10
    let origin = arrow.endPoint
    view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 450, y: 320), flags: [.option]))
    view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 320, y: 320), flags: [.option]))
    let resolvedDuring = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("旋转拖拽中箭头端点即跟随锚点", near(arrow.endPoint, resolvedDuring),
          "end=\(arrow.endPoint) expected=\(resolvedDuring)")
    check("旋转拖拽中锚点确实移动了（对照：排除手势没生效）", !near(arrow.endPoint, origin),
          "origin=\(origin) now=\(arrow.endPoint)")
    view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 320, y: 320), flags: [.option]))
    let resolvedAfter = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("旋转 mouseUp 后箭头端点保持贴合", near(arrow.endPoint, resolvedAfter))
}
do {
    let (view, _, _, arrow, _) = makeParentAndArrow()
    view.selectedKey = 10
    let origin = arrow.endPoint
    view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 400, y: 200), flags: [.shift]))
    view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 450, y: 250), flags: [.shift]))
    let during = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("缩放拖拽中箭头端点即跟随锚点", near(arrow.endPoint, during),
          "end=\(arrow.endPoint) expected=\(during)")
    check("缩放拖拽中锚点确实移动了（对照：排除手势没生效）", !near(arrow.endPoint, origin),
          "origin=\(origin) now=\(arrow.endPoint)")
    view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 450, y: 250), flags: [.shift]))
    let expected = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("缩放 mouseUp 后箭头端点贴合锚点", near(arrow.endPoint, expected),
          "end=\(arrow.endPoint) expected=\(expected)")
}

print("\n=== 2. 文字变更及其撤销/重做后，附着箭头贴合文字周长 ===")
do {
    let view = AnnotationView(image: blankImage(1000, 700))
    let text = TextShape(center: CGPoint(x: 300, y: 300), text: "Hi", fontSize: 20,
                         color: .black, rotation: 0, hitTestColorKey: 1)
    view.objects[1] = text
    let anchorPt = text.pointOnPerimeter(at: 0.15)
    let arrow = Arrow(startPoint: CGPoint(x: 600, y: 450), endPoint: anchorPt,
                      color: .red, hitTestColorKey: 2)
    arrow.endAttachment = Attachment(parentKey: 1, anchorType: .perimeter(parameter: 0.15))
    view.objects[2] = arrow
    view.zOrder = [1, 2]

    view.beginEditingText(text, key: 1)
    view.textEditingField?.stringValue = "A much longer piece of text than Hi"
    view.endTextEditing(commit: true)
    check("文字变宽后箭头贴合新周长",
          near(arrow.endPoint, view.resolveAttachmentPosition(arrow.endAttachment!)!))
    check("文字变宽后锚点确实移动了（对照：排除提交没生效）", !near(arrow.endPoint, anchorPt),
          "before=\(anchorPt) after=\(arrow.endPoint)")

    view.performUndo()
    check("撤销文字编辑后箭头贴合恢复的文字周长",
          near(arrow.endPoint, view.resolveAttachmentPosition(arrow.endAttachment!)!))
    check("撤销后端点确实回到了提交前的位置（对照）", near(arrow.endPoint, anchorPt),
          "before=\(anchorPt) after=\(arrow.endPoint)")
    view.performRedo()
    check("重做文字编辑后箭头贴合新文字周长",
          near(arrow.endPoint, view.resolveAttachmentPosition(arrow.endAttachment!)!))
    check("重做后端点确实又离开了提交前的位置（对照）", !near(arrow.endPoint, anchorPt),
          "before=\(anchorPt) after=\(arrow.endPoint)")
}

print("\n=== 3. 直接旋转箭头会解除附着，撤销恢复附着与端点、重做再解除 ===")
do {
    let (view, _, _, arrow, arrowKey) = makeParentAndArrow()
    view.selectedKey = arrowKey
    drag(view, [CGPoint(x: 630, y: 350), CGPoint(x: 610, y: 390)], flags: [.option])
    check("旋转已附着箭头后附着已解除", arrow.startAttachment == nil && arrow.endAttachment == nil,
          "startAtt=\(String(describing: arrow.startAttachment)) endAtt=\(String(describing: arrow.endAttachment))")
    let rotatedEnd = arrow.endPoint
    view.performUndo()
    let restoredAtt = arrow.endAttachment
    let restoredPos = restoredAtt.flatMap { view.resolveAttachmentPosition($0) } ?? .zero
    check("撤销旋转后附着恢复且端点回到附着锚点",
          restoredAtt != nil && near(arrow.endPoint, restoredPos),
          "end=\(arrow.endPoint) expected=\(restoredPos)")
    view.performRedo()
    check("重做旋转后保持解除附着且端点不跳回旧锚点",
          arrow.endAttachment == nil && near(arrow.endPoint, rotatedEnd, tolerance: 0.6),
          "end=\(arrow.endPoint) rotatedEnd=\(rotatedEnd)")
}

print("\n=== 4. 自由笔画旋转后手柄与吸附点跟随可见笔画 ===")
do {
    let shape = FreehandShape(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)],
                              color: .black, lineWidth: 4, isMarker: false, hitTestColorKey: 5)
    shape.rotation = .pi / 2
    // center = (50, 0)，点 (100, 0) 绕 (50, 0) 转 90° → (50, 50)
    let expectedEnd = CGPoint(x: 50, y: 50)
    let handles = shape.selectionHandlePoints()
    let snaps = shape.snapPoints()
    check("旋转 90° 后末端手柄位置正确", handles.last.map { near($0, expectedEnd, tolerance: 0.01) } == true,
          "handles=\(handles)")
    check("旋转 90° 后末端吸附点位置正确", snaps.last.map { near($0.point, expectedEnd, tolerance: 0.01) } == true,
          "snaps=\(snaps.map(\.point))")
}

print("\n=== 5. 手柄缩放（.resizing）拖拽中与结束后，箭头贴合新周长 ===")
// 这条路径与 Shift 等比缩放是两套代码：手柄是单维调整（.resize 撤销动作），
// 旧探针完全没走它，而旧账清单把「手柄缩放拖拽中刷新附件」算作已修。
do {
    let (view, rect, _, arrow, _) = makeParentAndArrow()
    view.selectedKey = 10
    let origin = arrow.endPoint
    // 选中矩形后按在右下角手柄上（无修饰键）→ 进 .resizing
    let corner = CGPoint(x: rect.center.x + rect.width / 2, y: rect.center.y - rect.height / 2)
    view.mouseDown(with: mouse(.leftMouseDown, corner))
    view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: corner.x + 60, y: corner.y - 60)))
    let during = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("手柄缩放拖拽中箭头端点即跟随锚点", near(arrow.endPoint, during),
          "end=\(arrow.endPoint) expected=\(during)")
    check("手柄缩放拖拽中锚点确实移动了（对照：排除没进 .resizing）", !near(arrow.endPoint, origin),
          "origin=\(origin) now=\(arrow.endPoint)")
    view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: corner.x + 60, y: corner.y - 60)))
    let after = view.resolveAttachmentPosition(arrow.endAttachment!)!
    check("手柄缩放 mouseUp 后箭头端点贴合锚点", near(arrow.endPoint, after),
          "end=\(arrow.endPoint) expected=\(after)")
}

print("\n=== 6. 直接缩放已附着箭头同样解除附着，撤销/重做对称 ===")
// §3 只测了旋转。这里补缩放，并且**两端都设附着** —— §3 的夹具只挂了 endAttachment，
// 于是 `startAttachment == nil` 那半句恒真、不提供任何保护。
do {
    let view = AnnotationView(image: blankImage(1000, 700))
    let rect = RectangleShape(center: CGPoint(x: 350, y: 250), width: 300, height: 300,
                              color: .black, hitTestColorKey: 10)
    view.objects[10] = rect
    // 两个端点都落在矩形右边线上，各挂一个周长附着
    let startPt = CGPoint(x: 500, y: 320)
    let endPt = CGPoint(x: 500, y: 180)
    let arrow = Arrow(startPoint: startPt, endPoint: endPt, color: .red, hitTestColorKey: 20)
    arrow.startAttachment = Attachment(parentKey: 10,
        anchorType: .perimeter(parameter: rect.perimeterParameter(for: startPt)))
    arrow.endAttachment = Attachment(parentKey: 10,
        anchorType: .perimeter(parameter: rect.perimeterParameter(for: endPt)))
    view.objects[20] = arrow
    view.zOrder = [10, 20]

    check("前置：两端都确实挂着附着（非空洞）",
          arrow.startAttachment != nil && arrow.endAttachment != nil)

    view.selectedKey = 20
    // 缩放手势要求落点离对象中心 > 1pt（`dist > 1` 门槛），按在正中不会进 .scaling。
    // 这里从中心上方 50pt 起手、拖到 90pt，倍率约 1.8。
    let c = arrow.center
    drag(view, [CGPoint(x: c.x, y: c.y + 50), CGPoint(x: c.x, y: c.y + 90)], flags: [.shift])
    check("缩放已附着箭头后两端附着都已解除",
          arrow.startAttachment == nil && arrow.endAttachment == nil,
          "startAtt=\(String(describing: arrow.startAttachment)) endAtt=\(String(describing: arrow.endAttachment))")

    let scaledStart = arrow.startPoint
    let scaledEnd = arrow.endPoint
    view.performUndo()
    let restoredStart = arrow.startAttachment.flatMap { view.resolveAttachmentPosition($0) } ?? .zero
    let restoredEnd = arrow.endAttachment.flatMap { view.resolveAttachmentPosition($0) } ?? .zero
    check("撤销缩放后两端附着都恢复且端点回到附着锚点",
          arrow.startAttachment != nil && arrow.endAttachment != nil
            && near(arrow.startPoint, restoredStart) && near(arrow.endPoint, restoredEnd),
          "start=\(arrow.startPoint) expected=\(restoredStart) end=\(arrow.endPoint) expected=\(restoredEnd)")

    view.performRedo()
    check("重做缩放后两端附着保持解除且端点不跳回旧锚点",
          arrow.startAttachment == nil && arrow.endAttachment == nil
            && near(arrow.startPoint, scaledStart, tolerance: 0.6)
            && near(arrow.endPoint, scaledEnd, tolerance: 0.6),
          "start=\(arrow.startPoint) scaledStart=\(scaledStart) end=\(arrow.endPoint) scaledEnd=\(scaledEnd)")
}

print("\n========================================")
print("通过 \(count - failures) 项，失败 \(failures) 项")
exit(failures == 0 ? 0 : 1)
