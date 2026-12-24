import Cocoa
import ImageIO

/// 标注窗口 — 包含工具栏和标注画布，右侧附带 Layer B 调试面板
class AnnotationWindow: NSWindow, NSWindowDelegate, NSTextFieldDelegate {
    private var annotationView: AnnotationView!
    private var toolButtons: [NSButton] = []
    private var colorButtons: [NSButton] = []
    private var colorButtonContainer: NSView!
    /// 当前调色板下标。初值取自偏好，改动时立刻写回（见 Preferences）。
    private var paletteIndex: Int = Preferences.shared.paletteIndex {
        didSet {
            guard paletteIndex != oldValue else { return }
            Preferences.shared.paletteIndex = paletteIndex
        }
    }
    private var watermarkField: NSTextField!
    private var lineWidthLabel: NSTextField!

    /// 线宽滑杆是否正处于**一次拖拽**当中。
    ///
    /// 拖拽期间实时改选中对象但不记撤销，松手时把"起点 → 终点"合成一条 ——
    /// 否则一次拖拽会往撤销栈里塞几十条记录（实测 37 条），⌘Z 一次只退 0.24px。
    private var lineWidthSliderDragging = false

    /// 工具栏实际排布出来的内容宽度（在 `createToolbar` 末尾由布局游标写入）。
    /// 窗口宽度据此决定，而不是用硬编码常量 —— 否则新增控件会被静默裁掉。
    private var toolbarContentWidth: CGFloat = 0

    /// 工具栏顶部那条通栏分隔线，窗口最终宽度确定后需要跟着调整。
    private var toolbarTopSeparator: NSBox?

    /// OCR 结果面板（识别完弹出来让用户挑要哪几段）
    private var ocrResultWindow: OCRResultWindow?

    /// OCR 任务代号：每发起一次识别就自增，回调带回的代号对不上就整条丢弃。
    /// 没有它，先发起的慢任务后返回会把新图的结果盖掉。
    private var ocrGeneration = 0
    /// 当前识别 / 已展示 OCR 结果对应的画布导出指纹；内容变了就作废结果与旧面板
    private var ocrSourceFingerprint: Int?
    /// 是否有识别正在跑：按钮置灰，重复点击也不再并发第二个任务。
    private var ocrInFlight = false
    /// 工具栏上的 OCR 按钮：用来表达"已经收到、正在处理"。
    private var ocrButton: NSButton?

    /// 工具栏挂在画布上方还是下方。
    ///
    /// 默认在下方（`origin.y = 选区底边 − 工具栏高度`）。但选区贴屏幕最底部时
    /// 那个值是负的、整条工具栏会沉出屏，于是翻到画布上方 ——
    /// 这样画布仍精确压在选区上，只是工具栏换了一侧。判定见 `AnchoredPlacement`。
    private var toolbarAtTop = false

    // MARK: 调试面板（默认隐藏，⌘D 开关）
    //
    // 视图一开始就建好、只是隐藏着：打开时不必重建，也不会因为"隐藏时干脆不建"
    // 而让 annotationView.debugImageView 为 nil。
    private weak var containerView: NSView?
    private weak var toolbarView: NSView?
    private var debugPanelView: NSImageView?
    private var debugLabelView: NSTextField?
    private var canvasWidth: CGFloat = 0
    private var debugPanelWidth: CGFloat = 0

    /// 就地编辑模式下要覆盖的选区（AppKit 屏幕坐标）。非 nil 时窗口不允许被居中搬走。
    private var anchoredRect: NSRect?

    /// 就地编辑的宿主屏（选区所在屏）的物理 frame。落点计算与重算（resizeWindow）
    /// 都用它，不再取 `NSScreen.main` —— 后者在多屏下会随 key window 漂移。
    /// 非 nil 的兜底值与原先的 `NSScreen.main` 缺省一致（1440×900）。
    private let hostScreenFrame: NSRect

    /// 关闭时回调（AppDelegate 用它把冻结的覆盖层收掉）。
    var onClose: (() -> Void)?

    override func close() {
        // 关窗时还在跑的识别不许把结果弹回来
        invalidateOCRTasks()

        // OCR 结果面板是独立窗口，不跟着关就会孤零零留在屏幕上
        ocrResultWindow?.close()
        ocrResultWindow = nil

        // 应用主菜单的菜单项 target 是本窗口（撤销/重做/复制/保存/帮助）。
        // 关窗后 AppDelegate 会在 onClose 里放掉最后一个强引用，窗口随之释放 ——
        // 菜单若还挂着，target 就是悬挂指针。清掉之后：
        //  · 应用回到 .accessory（下面那行），菜单栏本来就不显示；
        //  · 下一个标注窗打开时 setupMainMenu 会重建整套菜单。
        //  ⌘W 由 setupMainMenu 里的「关闭标注」菜单项承接（action 直接调 discardAndClose，
        //  不靠 performClose——无边框窗上 performClose 只响一声不关窗）。
        NSApp.mainMenu = nil

        if let sheet = attachedSheet {
            endSheet(sheet)
        }
        super.close()
        onClose?()
        onClose = nil
        discardConfirmationOpen = false

        // 关掉标注窗就退回"纯菜单栏"形态。
        //
        // 标注窗是**唯一**会把激活策略切成 .regular 的地方（见 setupMainMenu），
        // 不在这里还原的话策略就永远停在 .regular —— 因为此后无论截图被取消、
        // 没找到窗口还是权限不足，都不会再有新窗口来重置它，
        // 表现为 Dock 图标与菜单栏永久残留。
        // 放在 close() 而不是 windowWillClose，是为了同时覆盖"先置空 delegate
        // 再 close"这类收不到任何 delegate 回调的关窗路径。
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - 放弃 / 关闭确认

    /// 是否还有未送出的标注（供 AppDelegate 同步判断 ⌘Q 是否需要走确认）
    var hasUnsavedContent: Bool { annotationView.hasUnsavedAnnotations }

    /// 当前是否有一张「放弃确认」sheet 挂在窗口上（防重入，避免叠出多张确认框）。
    private var discardConfirmationOpen = false

    private func makeDiscardAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "放弃这张截图？"
        alert.informativeText = "图上的标注还没有保存或复制，关闭会一起丢掉。"
        alert.alertStyle = .warning
        // 顺序即默认键：安全项在前，回车是"继续编辑"；丢弃必须明确点一下。
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃修改")
        return alert
    }

    /// 无标注（或已送出）时同步返回 true；有标注的离屏场景走兜底模态框。
    ///
    /// **可见窗口上的交互入口请一律用 `confirmDiscardIfNeededAsync`**：
    /// `NSAlert.runModal()` 会把弹窗层级压到 `.modalPanel`(8)，而就地标注窗是
    /// `.statusBar + 2`(27)——确认框会被整个盖在画布后面，模态循环还不让点画布，
    /// 表现为"点了放弃没反应、界面锁死"。sheet 跟随父窗口层级，绝不会掉到后面。
    func confirmDiscardIfNeeded() -> Bool {
        guard annotationView.hasUnsavedAnnotations else { return true }
        let alert = makeDiscardAlert()
        alert.window.level = NSWindow.Level(rawValue: max(level.rawValue + 1, NSWindow.Level.popUpMenu.rawValue))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// 异步确认「是否放弃未送出内容」：窗口可见时用 sheet（不挡画布、不被遮挡）。
    /// 没东西可丢时**同步回调** `true`（「放弃」空画布仍立即关窗）。
    func confirmDiscardIfNeededAsync(_ completion: @escaping (Bool) -> Void) {
        guard annotationView.hasUnsavedAnnotations else {
            completion(true)
            return
        }
        guard isVisible else {
            completion(confirmDiscardIfNeeded())
            return
        }
        guard !discardConfirmationOpen else {
            completion(false)
            return
        }
        discardConfirmationOpen = true
        let alert = makeDiscardAlert()
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: self) { [weak self] response in
            self?.discardConfirmationOpen = false
            completion(response == .alertSecondButtonReturn)
        }
    }

    /// 把键盘焦点交回画布（开窗、结束水印输入、点画布后都要保证快捷键在画布上生效）。
    func focusCanvas() {
        makeFirstResponder(annotationView)
    }

    private var aboveAppsLevelSuspended = false

    /// 应用退到后台时：就地标注窗（默认 level 27）退回普通窗口层级，
    /// 配合冻结背景层撤下，用户切到别的应用后不再被盖在屏幕最上面。
    func suspendAboveOtherApps() {
        guard anchoredRect != nil, !aboveAppsLevelSuspended else { return }
        aboveAppsLevelSuspended = true
        level = .normal
    }

    func restoreAboveOtherApps() {
        guard aboveAppsLevelSuspended else { return }
        aboveAppsLevelSuspended = false
        if anchoredRect != nil {
            level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        }
    }

    /// 标题栏的关闭按钮（窗口截图路径有 .closable）走这里。
    /// 有未送出内容时先挂 sheet 确认，确认通过再 `close()`，不阻塞模态。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !annotationView.hasUnsavedAnnotations else {
            confirmDiscardIfNeededAsync { [weak self] confirmed in
                if confirmed { self?.close() }
            }
            return false
        }
        return true
    }

    /// 工具栏「放弃」按钮 / ⌘W / 空闲态 Esc：有未送出内容先确认再关窗。
    ///
    /// 无未送出内容时同步走到 `close()`（`close()` 自己不调 `windowShouldClose`，
    /// 不会走 `performClose`——无边框窗上 `performClose` 只响一声不关窗）。
    @objc func discardAndClose() {
        confirmDiscardIfNeededAsync { [weak self] confirmed in
            if confirmed { self?.close() }
        }
    }

    /// ⌘Esc / 右键菜单「直接丢弃退出」：不弹确认，立即丢弃并关窗（明确手势、一次到位）。
    @objc func forceDiscardAndClose() {
        close()
    }

    /// 可见时挂 sheet（跟随本窗层级 27，不会被冻屏覆盖层遮挡），离屏时退回普通模态。
    private func presentAlertOnTop(_ alert: NSAlert) {
        if isVisible {
            alert.beginSheetModal(for: self, completionHandler: nil)
        } else {
            alert.window.level = NSWindow.Level(rawValue: max(level.rawValue + 1, NSWindow.Level.popUpMenu.rawValue))
            alert.runModal()
        }
    }

    /// 取色器取到颜色：把 HEX 复制到剪贴板并提示。
    ///
    /// **顺带清掉调色板按钮的选中边框**：那些按钮用边框表示"当前用的是哪个颜色"，
    /// 而取来的颜色多半不在调色板里 —— 不清的话界面会指着 A 色、实际用的是 B 色。
    /// （当前颜色本身由画布在调用这里之前就写好了。）
    func didPickColor(hex: String) {
        for btn in colorButtons {
            btn.layer?.borderColor = NSColor.clear.cgColor
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hex, forType: .string)
        flashHUD("已取色 \(hex)　已复制")
    }

    /// 区域截图「就地编辑」模式下，画布精确覆盖在刚才的选区上。
    ///
    /// - Parameter anchor: 选区在 AppKit 屏幕坐标下的矩形；传 nil 则按普通方式居中开窗
    ///   （窗口截图走这条路）。
    /// - Parameter pixelSize: 源截图的**像素**尺寸。导出分辨率以它为准 ——
    ///   不传的话导出会退化成"按当前显示器分辨率"，在 1x 外接屏上标注 2x 截图会掉一半像素。
    /// 就地编辑的宿主屏：选区矩形落在哪块屏上就是哪块。
    /// 无锚（窗口截图路径）时退回 `NSScreen.main`，行为与旧版一致。
    private static func hostScreen(for anchor: NSRect?) -> NSScreen? {
        guard let anchor else { return NSScreen.main }
        return NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
    }

    init(image: NSImage, anchor: NSRect? = nil, pixelSize: CGSize? = nil) {
        let imageSize = image.size

        // 宿主屏 = 选区所在的那块屏。折行上限、缩放适配、就地落点与后续重算落点
        // 全部锚定它，而不是 `NSScreen.main` —— 后者的语义是「当前 key window 所在屏」，
        // 开窗时取决于上一个 key 窗在哪。多屏选区之后选区完全可能在副屏上，
        // 用 main 会把窗口锚到错误的屏（折行按错屏宽度、落点被夹到错误边界）。
        let hostScreen = Self.hostScreen(for: anchor)
        let screenFrame = hostScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        self.hostScreenFrame = hostScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // 工具栏占几行，必须在开窗**之前**定下来：它决定窗口要留多高，
        // 而窗口高度又参与画布缩放（maxH）与就地编辑的落点计算。
        //
        // 折行上限取屏幕可见宽度：窗口一旦比屏幕宽，就地编辑就只能整体左移，
        // 画布不再压在用户刚框住的选区上。宁可工具栏多占一行。
        //
        // 色块数取**调色板上限**而不是当前调色板（2026-11-12 评审 P1-4）：
        // `cyclePalette` 换板只换按钮、不重排，按当前色数算预算会让 4→5 色
        // 的切换把第 5 个色块挤出容器、压到线宽组。按上限算则任何调色板
        // 都装得进同一份预算。
        let paletteColorCount = ColorPalette.maxSwatchCount
        let toolbarCursor = ToolbarCursor(
            groupWidths: Self.measureToolbarGroupWidths(paletteColorCount: paletteColorCount),
            limit: ToolbarLayout.effectiveLimit(screenVisibleWidth: screenFrame.width))
        let toolbarHeight = toolbarCursor.totalHeight

        // 右侧 Layer B 调试面板的几何：尺寸按画布的一半算，但**默认不显示、也不占窗口宽度**。
        //
        // 它是开发期工具（实时显示命中缓冲区的唯一颜色图），普通用户看到右侧一块
        // 莫名的深色分屏只会困惑。评审提的"默认隐藏 + ⌘D 开关"就是这个意思：
        // 视图照建、随时可以打开，但默认不打扰人。
        let anchored = anchor
        let debugPanelScale: CGFloat = 0.5
        let debugPadding: CGFloat = 8

        let fitScale: CGFloat
        if anchored != nil {
            // 就地编辑：画布就是选区本身，不做任何缩放适配
            // （选区必然在屏幕内，而且它已经在屏幕上被用户看到过了，缩放会"跳"一下）
            fitScale = 1
        } else {
            let maxW = screenFrame.width * 0.9
            let maxH = screenFrame.height * 0.9 - toolbarHeight
            // 窗口的自然宽度不再包含调试面板 —— 它默认隐藏，不该占地方
            let naturalTotalW = imageSize.width
            fitScale = min(1.0, min(maxW / naturalTotalW, maxH / imageSize.height))
        }

        let canvasW = imageSize.width * fitScale
        let canvasH = imageSize.height * fitScale
        let debugWidth = canvasW * debugPanelScale
        let debugHeight = canvasH * debugPanelScale

        // 窗口内容宽度只算画布：调试面板默认隐藏，打开时再按需要撑宽
        let contentWidth = canvasW
        let contentHeight = canvasH + toolbarHeight

        let initialWidth = max(contentWidth, 400)

        // 就地编辑的落点：画布左下角钉在选区左下角、工具栏挂在画布某侧。
        // 具体挂哪一侧、以及贴屏幕边缘时怎么夹，都由 AnchoredPlacement 这个纯函数算 ——
        // 那几条边界在离屏进程里走不到（NSScreen.main 是 nil），抽出去才能逐个验证。
        let placement: AnchoredPlacement.Result?
        let initialOrigin: NSPoint
        var initialCanvasX: CGFloat = 0
        if let anchor = anchored {
            let result = AnchoredPlacement.compute(
                anchor: anchor,
                windowSize: NSSize(width: initialWidth, height: contentHeight),
                toolbarHeight: toolbarHeight,
                screenFrame: hostScreenFrame)
            placement = result
            initialOrigin = result.origin
            // 工具栏比选区宽时窗口会左移以保证工具栏不出屏；画布必须反向补偿这个偏移，
            // 保证画布在屏幕上的位置始终精确等于原选区，而不是跟着窗口左移。
            initialCanvasX = anchor.minX - result.origin.x
        } else {
            placement = nil
            initialOrigin = NSPoint(x: screenFrame.midX - initialWidth / 2,
                                    y: screenFrame.midY - contentHeight / 2)
        }
        let toolbarAtTop = placement?.toolbarAtTop ?? false
        self.toolbarAtTop = toolbarAtTop
        // 画布在容器里的下边缘：工具栏在下方时画布从 toolbarHeight 起，
        // 工具栏翻到上方时画布从 0 起
        let canvasBottom = toolbarAtTop ? 0 : toolbarHeight

        super.init(
            contentRect: NSRect(origin: initialOrigin,
                                size: NSSize(width: initialWidth, height: contentHeight)),
            // 就地编辑用无边框：带标题栏会让 contentRect 比 frame 内缩，
            // 画布就没法精确对齐选区了
            styleMask: anchored == nil ? [.titled, .closable, .miniaturizable] : [.borderless],
            backing: .buffered,
            defer: false
        )

        self.title = "AISnap - 标注"
        // **必须保持 false**（2026-11-20 崩溃修复，勿改回 true）：
        // ARC 下 true 会让 close() 多做一次无主 release —— 窗口被过度释放，
        // 悬垂对象留在 autorelease pool 里，下一圈 run loop 排空时 SIGSEGV
        //（11-16 起六份崩溃报告的根因；入口 retain/出口 release 的「钉」
        //  净变化为零，挡不住这次多放，4289095 已证伪）。
        // 释放由所有者负责：AppDelegate.onClose 置 nil 即释放，不泄漏。
        // 旧「false 时 NSApp.windows 泄漏」的诊断是无 run loop 探针的假象：
        // 生产 run loop 会把已关窗口摘出列表（window_lifetime_probe 实测）。
        // 前提：close() 里必须把应用主菜单一并清掉 —— setupMainMenu 的菜单项
        // target 是本窗口，窗口若被释放而菜单还在，点「撤销」就是悬挂 target。
        self.isReleasedWhenClosed = false
        // 外窗可能比画布宽（工具栏折行后宽于窄选区，或右边缘触发左移补偿）。外窗必须透明，
        // 只有画布本身绘制截图像素、工具栏容器绘制自己的背景，否则不透明底板会盖住周围画面。
        self.isOpaque = false
        self.backgroundColor = .clear
        self.anchoredRect = anchored
        // 【必须】windowShouldClose 只有在 delegate 被设上之后才会被调用。
        // 少了这一行，`windowShouldClose` 只是类上一个没人调用的普通方法 ——
        // 点标题栏 X / 「放弃」按钮都会**静默丢掉**整张图的标注。
        self.delegate = self

        if anchored != nil {
            // 压在冻结覆盖层之上（覆盖层是 .statusBar + 1）
            self.level = .statusBar + 2
        }

        // 设置应用菜单栏
        setupMainMenu()

        let container = NSView(frame: NSRect(origin: .zero,
                                             size: NSSize(width: initialWidth,
                                                          height: contentHeight)))

        // 标注画布
        annotationView = AnnotationView(image: image, pixelSize: pixelSize)
        annotationView.frame = NSRect(x: initialCanvasX, y: canvasBottom,
                                      width: canvasW, height: canvasH)
        annotationView.onContentSnapshotChanged = { [weak self] in
            self?.invalidateOCRIfContentChanged()
        }
        if fitScale < 1.0 {
            annotationView.setBoundsSize(imageSize)
        }
        container.addSubview(annotationView)

        // Layer B 调试面板（建好但默认隐藏，见 ⌘D）
        let debugImageView = NSImageView(frame: NSRect(
            x: initialCanvasX + canvasW + debugPadding,
            y: canvasBottom + (canvasH - debugHeight),
            width: debugWidth,
            height: debugHeight
        ))
        debugImageView.imageScaling = .scaleProportionallyDown
        debugImageView.wantsLayer = true
        debugImageView.layer?.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        debugImageView.layer?.borderColor = NSColor.separatorColor.cgColor
        debugImageView.layer?.borderWidth = 1
        debugImageView.layer?.cornerRadius = 4
        debugImageView.isHidden = true
        container.addSubview(debugImageView)

        annotationView.debugImageView = debugImageView

        let debugLabel = NSTextField(labelWithString: "Layer B (Debug)　⌘D 隐藏")
        debugLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        debugLabel.textColor = .secondaryLabelColor
        debugLabel.frame = NSRect(
            x: initialCanvasX + canvasW + debugPadding,
            y: canvasBottom + canvasH - debugHeight - 16,
            width: debugWidth,
            height: 14
        )
        debugLabel.alignment = .center
        debugLabel.isHidden = true
        container.addSubview(debugLabel)

        debugPanelView = debugImageView
        debugLabelView = debugLabel
        canvasWidth = canvasW
        debugPanelWidth = debugWidth + debugPadding
        containerView = container

        // 工具栏（可能挂在画布下方，也可能因为底部放不下而翻到上方）
        let toolbar = createToolbar(cursor: toolbarCursor, width: initialWidth)
        toolbar.frame.origin.y = toolbarAtTop ? canvasH : 0
        positionToolbarSeparator(for: toolbar)
        container.addSubview(toolbar)
        toolbarView = toolbar

        // 窗口宽度 = max(画布侧需求, 工具栏内容宽度 + 右侧留白)。
        //
        // 工具栏用绝对坐标排布、不换行不滚动，以前靠一个硬编码的最小宽度（1060）
        // 兜着；但工具栏内容已排到约 1050px，余量只有 10px，再加一个控件就会被
        // 静默裁掉（按钮直接消失，界面上没有任何提示）。改为按实际排布结果定宽。
        let requiredWidth = max(contentWidth, toolbarContentWidth + 8)
        if abs(requiredWidth - initialWidth) > 0.5 {
            resizeWindow(to: NSSize(width: requiredWidth, height: contentHeight),
                         container: container, toolbar: toolbar, screen: screenFrame)
        }

        self.contentView = container
        // 初始焦点必须落在画布上：工具栏里唯一的 NSTextField 是水印输入框，
        // 不设 initialFirstResponder 时 AppKit 会自动选它当 key view —— 用户刚进入
        // 标注按 P/数字键是在往水印框打字，按 Enter/Esc 也全部被 field editor 吞掉。
        self.initialFirstResponder = annotationView
        focusCanvas()
    }

    /// 工具栏与画布之间那条分隔线。
    ///
    /// 它标的是"工具栏与画布的交界"，不是"工具栏的顶边"：工具栏在下方时画在顶边，
    /// 翻到上方时画在底边 —— 否则翻上去之后那条线会跑到窗口最外侧，看着像窗口边框。
    private func positionToolbarSeparator(for toolbar: NSView) {
        let y: CGFloat = toolbarAtTop ? 0 : toolbar.frame.height - 1
        toolbarTopSeparator?.frame = NSRect(x: 0, y: y,
                                            width: toolbar.frame.width, height: 1)
    }

    /// ⌘D：显示 / 隐藏 Layer B 调试面板。
    ///
    /// 面板的视图一直在容器里（只是隐藏），所以这里只改可见性与窗口宽度，
    /// 不重建任何东西。窗口宽度仍取「画布需求」与「工具栏需求」的较大者 ——
    /// 工具栏本来就比画布 + 面板宽时，开关面板不会改变窗口宽度。
    /// 开关前后保持窗口原点不动：这只是一个开发期开关，窗口跟着跳动很干扰。
    @objc func toggleDebugPanel() {
        guard let panel = debugPanelView, let label = debugLabelView,
              let container = containerView, let toolbar = toolbarView else { return }

        let willShow = panel.isHidden
        panel.isHidden = !willShow
        label.isHidden = !willShow
        // 隐藏期间 refreshDebugView 是直接返回的（见那里），所以**显示时**必须补一次，
        // 否则面板会是一片空白 —— 这是"隐藏就不渲染"这个优化必须配上的另一半。
        if willShow { (annotationView as AnnotationView?)?.refreshDebugView() }
        (annotationView as AnnotationView?)?.needsDisplay = true

        let desired = canvasWidth + (willShow ? debugPanelWidth : 0)
        let newWidth = max(desired, toolbarContentWidth + 8)
        let contentHeight = contentView?.frame.height ?? frame.height
        guard abs(newWidth - frame.width) > 0.5 else { return }

        let originBefore = frame.origin
        resizeWindow(to: NSSize(width: newWidth, height: contentHeight),
                     container: container, toolbar: toolbar,
                     screen: hostScreenFrame)
        // resizeWindow 是按「重算后的落点」补偿画布的；这里把窗口原点恢复成开关前的位置，
        // 画布必须按**恢复后的**原点重新钉一次 —— 否则画布会跟着两个原点之差漂走，
        // 就地编辑最要紧的那条不变量（画布屏幕左缘 == 选区左缘）当场失效。
        setFrameOrigin(originBefore)
        pinCanvasToAnchor()
    }

    /// 把画布在窗口内的 x 钉回「画布屏幕左缘 == 选区左缘」。
    ///
    /// **任何一次 `setFrameOrigin` 之后都必须调它**：补偿值是从窗口原点推出来的
    /// （`anchor.minX - windowOrigin.x`），窗口原点一变，旧补偿立刻作废。
    /// 就地编辑是无边框窗口（contentRect == frame），所以 `frame.origin` 就是内容原点。
    private func pinCanvasToAnchor() {
        guard let anchor = anchoredRect else { return }
        annotationView.frame.origin.x = anchor.minX - frame.origin.x
    }

    /// 按工具栏的实际需求调整窗口宽度，并同步容器与工具栏的框架。
    private func resizeWindow(to size: NSSize, container: NSView,
                              toolbar: NSView, screen: NSRect) {
        setContentSize(size)
        container.frame = NSRect(origin: .zero, size: size)

        // 纵向位置由"挂在哪一侧"决定，**不能写成 y: 0** ——
        // 宽度调整发生在 init 里设好朝向之后，写死 0 会把"翻到上方"重置掉。
        // 这里只改宽度，高度不变，所以朝向不可能翻转，沿用已有的 toolbarAtTop 即可。
        let toolbarHeight = toolbar.frame.height
        toolbar.frame = NSRect(x: 0, y: toolbarAtTop ? annotationView.frame.height : 0,
                               width: size.width, height: toolbarHeight)
        positionToolbarSeparator(for: toolbar)

        if let anchor = anchoredRect {
            // 宽度变了要重算落点：同一个选区，窗口更宽时可能从"放得下"变成"要左移"。
            // 屏幕边界用 init 时定下的宿主屏 —— 选区在副屏时 NSScreen.main 可能已漂移。
            let result = AnchoredPlacement.compute(
                anchor: anchor,
                windowSize: size,
                toolbarHeight: toolbarHeight,
                screenFrame: hostScreenFrame)
            setFrameOrigin(result.origin)
            // 同步补偿画布在窗口内的 x，使画布屏幕原点永远钉在选区左边缘
            pinCanvasToAnchor()
        } else {
            setFrameOrigin(NSPoint(x: screen.midX - frame.width / 2,
                                   y: screen.midY - frame.height / 2))
        }
    }

    // MARK: - Main Menu Bar

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // ── AISnap 菜单 ──
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "关于 AISnap", action: #selector(showAbout), keyEquivalent: ""))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "退出 AISnap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // ── 文件菜单（关闭标注 ⌘W；⌘W 必须靠菜单 keyEquivalent，performClose 在无边框窗上无效）──
        let fileMenu = NSMenu(title: "文件")
        let closeItem = NSMenuItem(title: "关闭标注", action: #selector(discardAndClose), keyEquivalent: "w")
        closeItem.target = self
        fileMenu.addItem(closeItem)
        let fileMenuItem = NSMenuItem()
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // ── 编辑菜单 ──
        let editMenu = NSMenu(title: "编辑")
        let undoItem = NSMenuItem(title: "撤销", action: #selector(undoAction), keyEquivalent: "z")
        undoItem.target = self
        editMenu.addItem(undoItem)
        let redoItem = NSMenuItem(title: "重做", action: #selector(redoAction), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        redoItem.target = self
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        let deleteItem = NSMenuItem(title: "删除选中", action: #selector(deleteSelectedAction), keyEquivalent: "\u{8}")
        deleteItem.target = self
        editMenu.addItem(deleteItem)
        editMenu.addItem(NSMenuItem.separator())
        // 这两个在菜单里列出来主要是**可发现性**：快捷键本身在 AnnotationView.keyDown
        // 里也有一份实现，两条路都调用同一个方法。菜单若消费了事件，keyDown 就收不到，
        // 所以不会重复执行。
        let copyItem = NSMenuItem(title: "复制到剪贴板", action: #selector(copyImage), keyEquivalent: "c")
        copyItem.target = self
        editMenu.addItem(copyItem)
        let saveItem = NSMenuItem(title: "保存为文件…", action: #selector(saveImage), keyEquivalent: "s")
        saveItem.target = self
        editMenu.addItem(saveItem)
        let editMenuItem = NSMenuItem()
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // ── 帮助菜单 ──
        let helpMenu = NSMenu(title: "帮助")
        let helpItem = NSMenuItem(title: "使用帮助", action: #selector(showHelp), keyEquivalent: "/")
        helpItem.target = self
        helpMenu.addItem(helpItem)
        let helpMenuItem = NSMenuItem()
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        NSApp.mainMenu = mainMenu

        // 只有**真正的应用**才把激活策略切回 .regular（露出菜单栏、进 Dock 与 ⌘Tab）。
        //
        // 探针进程也会构造标注窗、走到这里 —— 它们是裸可执行文件（都叫 `run`）。
        // 以前无条件切换，于是每跑一个构造窗口的探针，Dock 里就蹦出一个 "run" 图标，
        // 跑一遍套件就是一路闪过去，还会把前台焦点抢走。
        //
        // 判据用「NSApp.delegate 是不是 AppDelegate」：真应用的入口 `main.swift`
        // 第一件事就是 `app.delegate = delegate`；探针只 `_ = NSApplication.shared`，
        // 有些虽然 `AppDelegate()` 一个实例来调方法，但不会把它设成 delegate。
        // 这样不必给生产代码加"测试开关"，也不必靠 bundle id（`swift run` 开发时也没有）。
        if NSApp.delegate is AppDelegate {
            NSApp.setActivationPolicy(.regular)
        }
    }

    // MARK: - Toolbar

    /// 工具栏的组。**按名字取排布，不按下标。**
    ///
    /// 为什么（2026-11-12）：`createToolbar` 原来写的是 `openGroup(3, "颜色", …)`，
    /// 下标靠手数。在 `layoutToolbarGroups` 中间插一组，后面每个下标都静默错位 ——
    /// 控件摆到别组的 x 上，编译器不说话，`toolbar_budget_probe` 也不说话
    /// （它核对的是「预算 == 排布」，而两边会一起错）。
    ///
    /// 声明顺序 = 走查顺序 = 屏幕上从左到右、从上到下的组序，
    /// 由 `toolbar_budget_probe` 逐个钉住。
    enum ToolbarGroup: CaseIterable {
        case tools, arrowStyle, edit, color, lineWidth, lineStyle
        case sticker, watermark, export, ocr, help, discard
    }

    /// 工具栏一组的排布结果：行基线、组间竖线位置、该组每个控件的 x。
    /// 由 `layoutToolbarGroups` 产出 —— 那是宽度公式的**唯一所在**。
    ///
    /// 非 private：`toolbar_budget_probe` 要直接驱动这份走查来核对预算与排布。
    struct ToolbarGroupLayout {
        let group: ToolbarGroup
        let baseY: CGFloat
        let separatorX: CGFloat?
        let xs: [CGFloat]
    }

    /// 按组走一遍排版游标，**不创建任何控件**。
    ///
    /// 同一份走查有两个用途，而且必须是同一份：
    ///   ① 干跑 → 量出各组内容宽 → 交给 `ToolbarLayout.wrap` 决定折行；
    ///   ② 实跑 → 把每个控件的 x 交给 `createToolbar` 摆控件。
    ///
    /// 以前这是两份代码：`toolbarGroupWidths` 手写 12 个宽度表达式，`createToolbar`
    /// 里另写一遍 `place(width:gapAfter:)`，靠人对齐。实测净偏差约 28pt
    /// （9 个组的预算漏加组尾留白，行首组又多算一条竖线），而旧注释把它说成
    /// "一两像素出入"，正好劝退了后来修它的人。现在预算就是排布本身的干跑，
    /// **偏差在结构上恒为 0**，加控件不需要再去改第二处。
    ///
    /// 必须是 `static`：折行行数决定窗口高度，而窗口高度要在 `super.init` 之前定下来 ——
    /// 那时还没有 `self`，量宽度不能依赖任何实例状态。
    ///
    /// 非 private：`toolbar_budget_probe` 用它核对「预算 == 真实排布」。
    static func layoutToolbarGroups(_ cursor: ToolbarCursor,
                                    paletteColorCount: Int) -> [ToolbarGroupLayout] {
        var result: [ToolbarGroupLayout] = []
        // 每组的控件占位（宽度 + 后间距）。组尾留白与组间竖线由游标统一负责，
        // 这里**只报内容** —— 那两项手写进表达式正是旧预算出错的根因。
        func group(_ key: ToolbarGroup, _ slots: [(width: CGFloat, gapAfter: CGFloat)]) {
            let g = cursor.beginGroup()
            let xs = slots.map { cursor.place(width: $0.width, gapAfter: $0.gapAfter) }
            cursor.endGroup()
            result.append(ToolbarGroupLayout(group: key, baseY: g.baseY,
                                             separatorX: g.separatorX, xs: xs))
        }
        let gap = ToolbarMetrics.gap

        group(.tools, toolbarTools.map { (width: ToolbarMetrics.buttonWidth($0.title), gapAfter: gap) })
        // 箭头样式（下拉）
        group(.arrowStyle, [(width: 84, gapAfter: 4)])
        // 撤销 / 重做
        group(.edit, [(width: ToolbarMetrics.buttonWidth("撤销"), gapAfter: gap),
                      (width: ToolbarMetrics.buttonWidth("重做"), gapAfter: gap)])
        // 换色 + 色块（色块宽按实际个数，不写死）
        group(.color, [(width: ToolbarMetrics.buttonWidth("换色"), gapAfter: 4),
                       (width: CGFloat(paletteColorCount) * 30, gapAfter: 4)])
        // 线宽（滑块 70 + 2 + 数值标签 32 = 104）
        group(.lineWidth, [(width: 104, gapAfter: 4)])
        // 线型（下拉）
        group(.lineStyle, [(width: 76, gapAfter: 4)])
        // 贴纸（下拉）
        group(.sticker, [(width: 56, gapAfter: 6)])
        // 水印（启用勾选 + 文本框）
        group(.watermark, [(width: 48, gapAfter: 2), (width: 72, gapAfter: 6)])
        // 导出
        group(.export, [(width: ToolbarMetrics.buttonWidth("保存"), gapAfter: gap),
                        (width: ToolbarMetrics.buttonWidth("复制"), gapAfter: gap),
                        (width: ToolbarMetrics.buttonWidth("贴图"), gapAfter: gap)])
        // 文字识别
        group(.ocr, [(width: ToolbarMetrics.buttonWidth("OCR"), gapAfter: 6)])
        // 帮助
        group(.help, [(width: ToolbarMetrics.buttonWidth("帮助"), gapAfter: 0)])
        // 放弃
        group(.discard, [(width: ToolbarMetrics.buttonWidth("放弃"), gapAfter: 0)])

        return result
    }

    /// 折行预算：干跑一遍排布，量出各组内容宽。**没有第二份宽度公式。**
    static func measureToolbarGroupWidths(paletteColorCount: Int) -> [CGFloat] {
        let cursor = ToolbarCursor.measuring()
        _ = layoutToolbarGroups(cursor, paletteColorCount: paletteColorCount)
        return cursor.groupContentWidths
    }

    /// 创建工具栏。
    ///
    /// 坐标**全部来自 `layoutToolbarGroups`** —— 它按折行方案走一遍游标，
    /// 这里只负责"按组、按顺序"把控件建出来，摆到它给好的 x 上。
    /// 组的顺序与个数由那份走查单独决定，不再有需要手工对齐的预算表。
    private func createToolbar(cursor: ToolbarCursor, width: CGFloat) -> NSView {
        let height = cursor.totalHeight
        let toolbar = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        // 通栏分隔线只在工具栏最上沿画一条（折成多行时也是，它标的是"工具栏与画布的交界"）
        let separator = NSBox(frame: NSRect(x: 0, y: height - 1, width: width, height: 1))
        separator.boxType = .separator
        toolbar.addSubview(separator)
        toolbarTopSeparator = separator

        // 与 init 里同一个口径：**色块数上限**（`ColorPalette.maxSwatchCount`）。
        // 实跑与干跑必须传同一个值 —— 按当前调色板取会让两者在换板后分叉
        // （2026-11-12 评审 P1-4 的根因之一）。
        let paletteColorCount = ColorPalette.maxSwatchCount
        let ordered = Self.layoutToolbarGroups(cursor, paletteColorCount: paletteColorCount)
        // 按**名字**取组。缺键就直接 trap —— 静默跳过一组正是本次要消掉的失效模式
        // （「加了枚举 case 却忘了写占位」由 toolbar_budget_probe 的覆盖断言先拦住）。
        let layouts = Dictionary(uniqueKeysWithValues: ordered.map { ($0.group, $0) })

        /// 摆一个组的竖线与标签，返回行基线。
        /// 标签要与该组第一个控件左对齐 —— 那个 x 就是 `xs[0]`。
        func openGroup(_ key: ToolbarGroup, _ title: String, labelWidth: CGFloat) -> CGFloat {
            let group = layouts[key]!
            if let sx = group.separatorX {
                self.addSeparator(to: toolbar, x: sx, baseY: group.baseY)
            }
            self.addGroupLabel(title, to: toolbar, at: group.xs[0],
                               baseY: group.baseY, width: labelWidth)
            return group.baseY
        }

        // ── 1. 绘图工具 ──
        var baseY = openGroup(.tools, "绘图工具", labelWidth: 430)
        for (i, item) in Self.toolbarTools.enumerated() {
            let btn = makeToolbarButton(title: item.title, tooltip: item.tip,
                                        at: layouts[.tools]!.xs[i],
                                        y: baseY + 12,
                                        tag: i, action: #selector(toolButtonClicked(_:)))
            toolbar.addSubview(btn)
            toolButtons.append(btn)
        }
        // 恢复上次使用的工具。tag 越界（比如版本更新后工具数变化）时回到第一个，
        // 而不是让工具栏处于「一个都没选中」的状态。
        let savedTag = Preferences.shared.lastToolTag
        let restoredTag = (savedTag >= 0 && savedTag < Self.toolbarTools.count) ? savedTag : 0
        annotationView.currentTool = Self.toolbarTools[restoredTag].tool
        updateToolButtonStates(selectedIndex: restoredTag)

        // ── 2. 箭头样式 ──
        // 注：常被选中的是箭头工具，样式选择放在工具组旁边最顺手。
        baseY = openGroup(.arrowStyle, "箭头样式", labelWidth: 84)
        let arrowStylePopup = NSPopUpButton(
            frame: NSRect(x: layouts[.arrowStyle]!.xs[0], y: baseY + 12,
                          width: 84, height: 24), pullsDown: false)
        arrowStylePopup.font = NSFont.systemFont(ofSize: 11)
        arrowStylePopup.addItems(withTitles: ArrowStyle.presetNames)
        arrowStylePopup.selectItem(at: ArrowStyle.allPresets
            .firstIndex(of: annotationView.currentArrowStyle) ?? 0)
        arrowStylePopup.toolTip = "选择箭头样式（双向 = 两端都有箭头）"
        arrowStylePopup.target = self
        arrowStylePopup.action = #selector(arrowStyleSelected(_:))
        toolbar.addSubview(arrowStylePopup)

        // ── 3. 撤销 / 重做 ──
        baseY = openGroup(.edit, "编辑", labelWidth: 72)
        let undoBtn = makeToolbarButton(
            title: "撤销", tooltip: "撤销 (Cmd+Z)",
            at: layouts[.edit]!.xs[0],
            y: baseY + 12, tag: 100, action: #selector(undoAction))
        toolbar.addSubview(undoBtn)

        let redoBtn = makeToolbarButton(
            title: "重做", tooltip: "重做 (Cmd+Shift+Z)",
            at: layouts[.edit]!.xs[1],
            y: baseY + 12, tag: 101, action: #selector(redoAction))
        toolbar.addSubview(redoBtn)

        // ── 4. 颜色 ──
        baseY = openGroup(.color, "颜色", labelWidth: 160)
        let paletteBtn = makeToolbarButton(
            title: "换色", tooltip: "切换调色板",
            at: layouts[.color]!.xs[0],
            y: baseY + 12, tag: 200, action: #selector(cyclePalette))
        toolbar.addSubview(paletteBtn)

        // 色块容器的框架宽度按**实际色块数**给，而不是写一个固定的 200。
        // 固定值比实际内容宽（调色板只有 4 个色块时实际占 120），虽然不影响布局
        // 游标，但会让"用最右子视图量宽度"这种写法量出虚数 —— 曾经就踩过。
        let swatchWidth = CGFloat(paletteColorCount) * 30
        colorButtonContainer = NSView(frame: NSRect(x: layouts[.color]!.xs[1],
                                                    y: baseY,
                                                    width: swatchWidth,
                                                    height: ToolbarMetrics.rowHeight))
        toolbar.addSubview(colorButtonContainer)
        rebuildColorButtons()

        // ── 5. 线宽 ──
        baseY = openGroup(.lineWidth, "线宽", labelWidth: 100)
        let widthX = layouts[.lineWidth]!.xs[0]
        let lineWidthSlider = GestureReportingSlider(frame: NSRect(x: widthX, y: baseY + 14, width: 70, height: 20))
        lineWidthSlider.minValue = 1
        lineWidthSlider.maxValue = 30
        lineWidthSlider.doubleValue = Double(annotationView.currentLineWidth)
        lineWidthSlider.target = self
        lineWidthSlider.action = #selector(lineWidthChanged(_:))
        lineWidthSlider.toolTip = "调节线条粗细 (1-30)"
        // 整段拖拽只记一条撤销：见 GestureReportingSlider 与 lineWidthChanged
        lineWidthSlider.onGestureBegin = { [weak self] in
            guard let self = self else { return }
            self.lineWidthSliderDragging = true
            self.annotationView.beginContinuousRestyle()
        }
        lineWidthSlider.onGestureEnd = { [weak self] in
            guard let self = self else { return }
            self.lineWidthSliderDragging = false
            self.annotationView.endContinuousRestyle()
        }
        toolbar.addSubview(lineWidthSlider)

        lineWidthLabel = NSTextField(labelWithString: "\(Int(annotationView.currentLineWidth))px")
        lineWidthLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        lineWidthLabel.textColor = .secondaryLabelColor
        lineWidthLabel.frame = NSRect(x: widthX + 72, y: baseY + 16, width: 32, height: 14)
        toolbar.addSubview(lineWidthLabel)

        // ── 6. 线型 ──
        // 只作用于矩形/椭圆这类形状；箭头的线型由「箭头样式」预设携带，两处各管一套。
        baseY = openGroup(.lineStyle, "线型", labelWidth: 76)
        let lineStylePopup = NSPopUpButton(
            frame: NSRect(x: layouts[.lineStyle]!.xs[0], y: baseY + 12,
                          width: 76, height: 24), pullsDown: false)
        lineStylePopup.font = NSFont.systemFont(ofSize: 11)
        lineStylePopup.addItems(withTitles: LineStyle.allCases.map(\.displayName))
        lineStylePopup.selectItem(at: LineStyle.allCases
            .firstIndex(of: annotationView.currentLineStyle) ?? 0)
        lineStylePopup.toolTip = "新建矩形/椭圆使用的线型（箭头请用「箭头样式」）"
        lineStylePopup.target = self
        lineStylePopup.action = #selector(lineStyleSelected(_:))
        toolbar.addSubview(lineStylePopup)

        // ── 7. 贴纸 ──
        baseY = openGroup(.sticker, "贴纸", labelWidth: 56)
        let stampPopup = NSPopUpButton(
            frame: NSRect(x: layouts[.sticker]!.xs[0], y: baseY + 12,
                          width: 56, height: 24), pullsDown: true)
        stampPopup.font = NSFont.systemFont(ofSize: 11)
        stampPopup.addItem(withTitle: "选择")
        for (_, display) in defaultStamps {
            stampPopup.addItem(withTitle: display)
        }
        stampPopup.toolTip = "选择表情贴纸，然后在画布上点击放置"
        stampPopup.target = self
        stampPopup.action = #selector(stampSelected(_:))
        toolbar.addSubview(stampPopup)

        // ── 8. 水印 ──
        baseY = openGroup(.watermark, "水印", labelWidth: 140)
        let wmToggle = NSButton(checkboxWithTitle: "启用", target: self,
                                action: #selector(watermarkToggled(_:)))
        wmToggle.frame = NSRect(x: layouts[.watermark]!.xs[0], y: baseY + 14,
                                width: 48, height: 20)
        wmToggle.state = annotationView.watermarkConfig.enabled ? .on : .off
        wmToggle.font = NSFont.systemFont(ofSize: 11)
        wmToggle.toolTip = "导出图片时叠加水印"
        toolbar.addSubview(wmToggle)

        watermarkField = NSTextField(frame: NSRect(x: layouts[.watermark]!.xs[1],
                                                   y: baseY + 14, width: 72, height: 20))
        watermarkField.stringValue = annotationView.watermarkConfig.text
        watermarkField.font = NSFont.systemFont(ofSize: 11)
        watermarkField.placeholderString = "水印文本"
        watermarkField.toolTip = "输入水印文本内容"
        watermarkField.delegate = self      // 实时同步，见 controlTextDidChange
        watermarkField.target = self
        watermarkField.action = #selector(watermarkTextChanged(_:))
        toolbar.addSubview(watermarkField)

        // ── 9. 导出 ──
        baseY = openGroup(.export, "导出", labelWidth: 110)
        let saveBtn = makeToolbarButton(
            title: "保存", tooltip: "保存为 PNG / JPEG / HEIC 文件",
            at: layouts[.export]!.xs[0],
            y: baseY + 12, tag: 300, action: #selector(saveImage))
        toolbar.addSubview(saveBtn)

        let copyBtn = makeToolbarButton(
            title: "复制", tooltip: "复制到剪贴板",
            at: layouts[.export]!.xs[1],
            y: baseY + 12, tag: 301, action: #selector(copyImage))
        toolbar.addSubview(copyBtn)

        let pinBtn = makeToolbarButton(
            title: "贴图", tooltip: "钉在屏幕上 (F3)",
            at: layouts[.export]!.xs[2],
            y: baseY + 12, tag: 302, action: #selector(pinImage))
        toolbar.addSubview(pinBtn)

        // ── 10. 文字识别 ──
        // 单独成组而不塞进「导出」：它是"从图上取信息"（进剪贴板的是一段文字），
        // 不是"把图送出去"，放在一起会让人以为点了就等于导出图片。
        baseY = openGroup(.ocr, "识别", labelWidth: 76)
        let ocrBtn = makeToolbarButton(
            title: "OCR", tooltip: "识别截图里的文字（本地离线），结果先显示在面板里，选好再复制",
            at: layouts[.ocr]!.xs[0],
            y: baseY + 12, tag: 500, action: #selector(runOCR))
        ocrButton = ocrBtn
        toolbar.addSubview(ocrBtn)

        // ── 11. 帮助 ──
        baseY = openGroup(.help, "", labelWidth: 0)
        let helpBtn = makeToolbarButton(
            title: "帮助", tooltip: "查看使用帮助",
            at: layouts[.help]!.xs[0],
            y: baseY + 12, tag: 400, action: #selector(showHelp))
        toolbar.addSubview(helpBtn)

        // ── 12. 放弃 ──
        // 单独成组放在最后：它是"离开"而不是"编辑"，混在左边的工具里容易被误点。
        // 标题用红色 —— 这是本工具栏上唯一会丢东西的按钮。
        baseY = openGroup(.discard, "", labelWidth: 0)
        let discardBtn = makeToolbarButton(
            title: "放弃", tooltip: "放弃这张截图并关闭窗口（Esc；有未送出的标注时确认。⌘Esc 不确认直接退出）",
            at: layouts[.discard]!.xs[0],
            y: baseY + 12, tag: 600, action: #selector(discardAndClose))
        discardBtn.attributedTitle = NSAttributedString(
            string: "放弃",
            attributes: [.foregroundColor: NSColor.systemRed,
                         .font: NSFont.systemFont(ofSize: 12)])
        toolbar.addSubview(discardBtn)

        // 工具栏真正需要的宽度 = 各行最右端的最大值（由游标逐个控件累加得出）。
        //
        // 刻意不用「容器里最靠右的子视图」来量：colorButtonContainer 的框架宽度
        // 与色块数量无关时会量出虚数，而窗口宽度直接由这个数决定。
        toolbarContentWidth = cursor.contentWidth

        return toolbar
    }

    /// 创建工具栏按钮（统一样式，带文字）。
    /// 宽度从 `ToolbarMetrics` 取 —— 与预计算折行用的是同一个公式。
    private func makeToolbarButton(title: String, tooltip: String,
                                   at x: CGFloat, y: CGFloat,
                                   tag: Int, action: Selector) -> NSButton {
        let btn = NSButton(frame: NSRect(x: x, y: y,
                                         width: ToolbarMetrics.buttonWidth(title), height: 24))
        btn.title = title
        btn.font = NSFont.systemFont(ofSize: 12)
        btn.bezelStyle = .texturedSquare
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        btn.tag = tag
        btn.wantsLayer = true
        return btn
    }

    /// 在工具栏控件上方添加分组标签。`baseY` 是该组所在行的基线 y。
    private func addGroupLabel(_ text: String, to view: NSView, at x: CGFloat,
                               baseY: CGFloat, width: CGFloat) {
        guard !text.isEmpty else { return }
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 9, weight: .medium)
        label.textColor = .tertiaryLabelColor
        label.frame = NSRect(x: x, y: baseY + 38, width: width, height: 10)
        view.addSubview(label)
    }

    /// 组与组之间的竖线。高度只占当前这一行 —— 折行后各画各的，
    /// 不是一条贯穿整个工具栏的长线。
    private func addSeparator(to view: NSView, x: CGFloat, baseY: CGFloat) {
        let sep = NSBox(frame: NSRect(x: x, y: baseY + 6, width: 1,
                                      height: ToolbarMetrics.rowHeight - 12))
        sep.boxType = .separator
        view.addSubview(sep)
    }

    /// 重建色点。
    ///
    /// - Parameter adoptFirstColor: 用户**显式切换调色板**时传 true，表示
    ///   "我换了调色板，就用它的第一个颜色"；开窗 / 重建工具栏时**必须**传 false。
    private func rebuildColorButtons(adoptFirstColor: Bool = false) {
        colorButtons.forEach { $0.removeFromSuperview() }
        colorButtons.removeAll()

        let palette = ColorPalette.allPalettes[paletteIndex]
        for (i, color) in palette.colors.enumerated() {
            let btn = NSButton(frame: NSRect(x: CGFloat(i) * 30, y: 12, width: 24, height: 24))
            btn.bezelStyle = .circular
            btn.title = ""
            btn.wantsLayer = true
            btn.layer?.backgroundColor = color.cgColor
            btn.layer?.cornerRadius = 12
            btn.layer?.borderWidth = 2
            btn.layer?.borderColor = NSColor.clear.cgColor
            btn.toolTip = palette.name + " - 颜色 \(i + 1)"
            btn.target = self
            btn.action = #selector(colorButtonClicked(_:))
            btn.tag = i
            colorButtonContainer.addSubview(btn)
            colorButtons.append(btn)
        }

        if adoptFirstColor, let first = palette.colors.first {
            annotationView.currentColor = first
        }

        // 高亮"当前正在用的颜色"对应的那个色点；调色板里没有就一个都不高亮。
        //
        // 这里**不能**再写成"无条件把 currentColor 设成 palette.colors.first"：
        // 那会覆盖 AnnotationView 刚从偏好恢复出来的颜色，而且 currentColor 的
        // didSet 会立刻把这个重置值写回 Preferences —— 于是每次打开标注窗口
        // 都把用户存下来的颜色销毁掉，"记住上次用的颜色"等于完全失效。
        if let index = palette.colors.firstIndex(where: {
            AnnotationWindow.colorsMatch($0, annotationView.currentColor)
        }) {
            colorButtons[index].layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    /// 两个颜色在设备 RGB 下是否算同一个。
    /// 调色板里可能有动态系统色，直接 `==` 会因为色彩空间与动态性而误判。
    private static func colorsMatch(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.deviceRGB),
              let y = b.usingColorSpace(.deviceRGB) else { return a == b }
        return abs(x.redComponent - y.redComponent) < 0.002
            && abs(x.greenComponent - y.greenComponent) < 0.002
            && abs(x.blueComponent - y.blueComponent) < 0.002
            && abs(x.alphaComponent - y.alphaComponent) < 0.002
    }

    private func updateToolButtonStates(selectedIndex: Int) {
        for (i, btn) in toolButtons.enumerated() {
            if i == selectedIndex {
                btn.state = .on
                btn.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
            } else {
                btn.state = .off
                btn.layer?.backgroundColor = nil
            }
        }
    }

    // MARK: - Actions

    @objc private func lineWidthChanged(_ sender: NSSlider) {
        let value = CGFloat(sender.doubleValue)
        annotationView.currentLineWidth = value           // 影响之后新画的对象
        if lineWidthSliderDragging {
            // 拖拽中：实时改选中对象，撤销留到松手时合成一条
            annotationView.updateContinuousRestyle(lineWidth: value)
        } else {
            // 键盘方向键 / 点击轨道跳档：一次就是一档，各记一条撤销正好
            annotationView.restyleSelection(lineWidth: value)
        }
        lineWidthLabel.stringValue = "\(Int(value))px"
    }

    /// 工具栏上的绘图工具。
    ///
    /// **单一来源**：按钮顺序即 `tag`，`toolButtonClicked` 也从这里取工具。
    /// 此前「标题数组」和「tag → 工具映射数组」是两份独立列表，加一个工具要改两处，
    /// 顺序一旦不同步就会点 A 出 B（且不会有任何编译错误）。
    private static let toolbarTools: [(title: String, tip: String, tool: DrawingTool)] = [
        ("箭头", "绘制箭头标注", .arrow),
        ("矩形", "拖拽绘制矩形框", .rectangle),
        ("圆角", "拖拽绘制圆角矩形", .roundedRectangle),
        ("圆形", "拖拽绘制正圆", .circle),
        ("椭圆", "拖拽绘制椭圆", .ellipse),
        ("聚光", "聚光灯高亮区域", .spotlight),
        ("序号", "单击放置序号标注（编号自动递增）", .step),
        ("文字", "单击放置文字并直接输入（双击已有文字可再次编辑）", .text),
        ("马赛克", "拖拽框选一块区域打马赛克（隐私打码）", .mosaic),
        ("模糊", "拖拽框选一块区域做高斯模糊（隐私打码）", .blur),
        ("橡皮", "拖拽抹掉经过的标注对象（整笔合并为一步撤销）", .eraser),
        ("取色", "从截图上取色：移到目标处单击，HEX 自动进剪贴板", .picker),
        ("画笔", "自由绘制（快捷键 P）：拖拽逐点采样，整条笔画可选中/移动/旋转", .pen),
        ("马克", "马克笔（快捷键 M）：半透明宽笔触，来回涂抹颜色均匀不变深", .marker),
        ("放大", "放大镜（快捷键 G）：单击放置，圆形区域放大 2.5×，拖动可换取样位置", .magnifier),
    ]

    @objc private func toolButtonClicked(_ sender: NSButton) {
        selectTool(atIndex: sender.tag)
    }

    @objc private func stampSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        if index >= 0 && index < defaultStamps.count {
            let (stampType, _) = defaultStamps[index]
            annotationView.currentTool = .stamp(stampType)
            updateToolButtonStates(selectedIndex: -1)
        }
    }

    @objc private func arrowStyleSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index >= 0 && index < ArrowStyle.allPresets.count else { return }
        annotationView.currentArrowStyle = ArrowStyle.allPresets[index]
    }

    @objc private func lineStyleSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        let styles = LineStyle.allCases
        guard index >= 0 && index < styles.count else { return }
        annotationView.currentLineStyle = styles[index]
    }

    @objc private func colorButtonClicked(_ sender: NSButton) {
        let palette = ColorPalette.allPalettes[paletteIndex]
        if sender.tag >= 0 && sender.tag < palette.colors.count {
            let color = palette.colors[sender.tag]
            annotationView.currentColor = color        // 影响之后新画的对象
            // 选中了已有对象时，直接把这一个改成新颜色（可撤销）。
            // 少了这一句，用户选中一个箭头再点色点会以为"改了"，其实只改了下一个新对象。
            annotationView.restyleSelection(color: color)
            for btn in colorButtons {
                btn.layer?.borderColor = NSColor.clear.cgColor
            }
            sender.layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    @objc private func cyclePalette() {
        paletteIndex = (paletteIndex + 1) % ColorPalette.allPalettes.count
        // 用户**显式**换了调色板 → 采用新调色板的第一个颜色。
        // 这与"开窗时保持恢复出来的颜色"是两件事，靠参数区分开。
        //
        // 换板**不需要**重算工具栏：折行预算与色块容器都按色块数上限
        // （`ColorPalette.maxSwatchCount`）算，任何调色板都装得进同一份布局。
        // 旧实现按当前调色板算，4 色切 5 色时第 5 个色块会画出容器、
        // 压到线宽组（2026-11-12 评审 P1-4，`toolbar_budget_probe` §5 有回归断言）。
        rebuildColorButtons(adoptFirstColor: true)
    }

    @objc private func undoAction() {
        annotationView.performUndo()
    }

    @objc private func redoAction() {
        annotationView.performRedo()
    }

    @objc private func deleteSelectedAction() {
        annotationView.deleteSelectedObject()
    }

    // MARK: - 由 AnnotationView 的键盘处理调用

    /// Enter：复制到剪贴板并关闭标注窗口（Snipaste 的一步到位行为）。
    ///
    /// **复制成功才关窗**：写剪贴板失败时关掉窗口等于把图丢了，用户只能重新截。
    @objc func copyAndClose() {
        guard copyImage() else { return }
        close()
    }

    /// 把当前画布钉在屏幕上，并关闭标注窗口。
    ///
    /// 关窗的理由和 Enter 一样：贴图是「留在屏幕上继续看」的产物，
    /// 标注窗口再开着就重复占地方了。
    @objc func pinImage() {
        PinManager.shared.pin(annotationView.compositeImage())
        // 贴图已经显示在屏幕上：内容是送出去了，关窗不必再确认
        annotationView.markContentExported()
        close()
    }

    /// 识别截图里的文字（本地离线），按阅读顺序列在结果面板里供用户挑选复制。
    ///
    /// 之所以要把结果框出来：OCR 如果只往剪贴板里塞文字，用户没法判断是"没识别到"
    /// 还是"识别错了"——只能粘贴到别处再对比。框出来就能一眼看出它读到了哪几块。
    ///
    /// 识别用的是**当前合成后的对外图像**（含打码效果），与保存/复制的画面一致。
    ///
    /// 非 private：`export_trust_probe` 要在真实 run loop 下发起一次识别，
    /// 断言「识别途中画布再改动 → 这个任务的结果整条作废、不出面板」。
    @objc func runOCR() {
        guard !ocrInFlight else { return }   // 识别中再点：不并发第二个任务
        guard let (image, canvasSize) = makeOCROutputImage() else {
            flashHUD("没有可识别的图像")
            return
        }
        ocrInFlight = true
        ocrButton?.isEnabled = false
        ocrGeneration += 1
        let generation = ocrGeneration
        ocrSourceFingerprint = annotationView.contentFingerprint
        flashHUD("正在识别文字…")

        TextRecognizer.recognize(in: image, canvasSize: canvasSize) { [weak self] result in
            guard let self = self else { return }
            // 过期任务（换了图、关了窗、或又发起了一次识别）：整条丢弃 —— 既不出面板，
            // 也不动上一次的识别框。没有这一步，慢任务后返回会把新结果盖掉。
            guard generation == self.ocrGeneration else { return }
            // 识别期间画布又变了（例如补打了一块码）：结果已不代表当前画面，直接丢弃
            guard self.annotationView.contentFingerprint == self.ocrSourceFingerprint else {
                self.invalidateOCRTasks()
                return
            }
            self.ocrInFlight = false
            self.ocrButton?.isEnabled = true
            // 「引擎失败」与「图里没有文字」必须给出不同的提示：
            // 前者用户该重试或查环境，后者用户该换一张图 —— 混在一起就成了误导。
            if case .failure(let error) = result {
                self.annotationView.showOCRHighlights([])
                self.flashHUD("文字识别失败：\(error.localizedDescription)")
                return
            }
            let items = (try? result.get()) ?? []
            guard !items.isEmpty else {
                self.annotationView.showOCRHighlights([])
                self.flashHUD("未识别到文字")
                return
            }
            // 识别完**不再**把整段文字直接塞进剪贴板：用户往往只想要其中一段
            // （一个订单号、一个手机号），全量覆盖剪贴板反而把原本的内容冲掉了。
            // 改为弹出结果面板，在那儿自由选、或者一键复制全部。
            self.presentOCRResults(items)
        }
    }

    /// OCR 的输入图像：当前合成后的对外图像（含打码效果，不含编辑器选中框/识别框）。
    /// 非 private：探针据此断言打码区域在 OCR 输入里已经被糊平，而不是透传原图。
    func makeOCROutputImage() -> (image: CGImage, pointSize: CGSize)? {
        let composited = annotationView.compositeImage()
        guard let cg = composited.representations
            .compactMap({ $0 as? NSBitmapImageRep }).first?.cgImage
            ?? composited.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (cg, composited.size)
    }

    /// 弹出 OCR 结果面板（已有旧的就换掉）。
    ///
    /// 非 private：`export_trust_probe` 要直接摆出一个「已展示结果」的状态，
    /// 才能断言内容变化后它被作废 —— 光看空状态是测不出这条链路的。
    func presentOCRResults(_ items: [RecognizedText]) {
        ocrSourceFingerprint = annotationView.contentFingerprint
        ocrResultWindow?.close()          // 关闭旧面板时它的 onClose 会清掉画布上的框

        let panel = OCRResultWindow(items: items)
        panel.onHighlightChanged = { [weak self] boxes in
            self?.annotationView.showOCRHighlights(boxes)
        }
        panel.onCopied = { [weak self] message in
            self?.flashHUD(message)
        }
        panel.onClose = { [weak self] in
            self?.annotationView.showOCRHighlights([])
            self?.ocrResultWindow = nil
        }
        ocrResultWindow = panel

        // 先摆好面板再铺识别框：旧面板关闭时会清空一次，顺序反了会把新框一起清掉
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        annotationView.showOCRHighlights(items.map(\.box))
        flashHUD("已识别 \(items.count) 段文字　可在结果面板里选择")
    }

    /// 作废正在跑和已展示的 OCR 任务：关窗、换图之后旧结果不许再冒出来。
    ///
    /// 只增代号 + 复位忙态：后台的 `VNRecognizeTextRequest` 不中断（Vision 没给取消入口），
    /// 但它的回调会因为代号对不上而整条丢弃。
    private func invalidateOCRTasks() {
        ocrGeneration += 1
        ocrInFlight = false
        ocrSourceFingerprint = nil
        ocrButton?.isEnabled = true
    }

    /// 画布内容变化后，只要指纹确实偏离了 OCR 取样时的版本，就作废在跑任务与已展示面板。
    /// 仅移动选中框、悬停指示等不改变导出指纹的操作不会误关面板。
    private func invalidateOCRIfContentChanged() {
        guard ocrInFlight || ocrResultWindow != nil else { return }
        guard annotationView.contentFingerprint != ocrSourceFingerprint else { return }
        invalidateOCRTasks()
        ocrResultWindow?.close()
        ocrResultWindow = nil
        annotationView.showOCRHighlights([])
    }

    /// 当前 OCR 状态快照。
    ///
    /// 非 private：`export_trust_probe` 据此断言「识别后画布再改动 → 在跑任务与已展示面板
    /// 都已作废」。这条链路是 12-22 那批修复里的 P0（否则用户能复制到打码前的过期文字），
    /// 却没有别的可观测出口 —— 面板是私有引用、识别框在画布上，都不该为了测试被放开。
    var ocrSnapshot: (panelOpen: Bool, inFlight: Bool, generation: Int) {
        (ocrResultWindow != nil, ocrInFlight, ocrGeneration)
    }

    /// Tab / ⇧Tab：按工具栏顺序循环切换绘图工具。
    ///
    /// 放在窗口而不是画布上，是因为切换工具还要同步工具栏按钮的选中态 ——
    /// 而按钮归窗口管。画布只管 `currentTool` 这一个值。
    func cycleTool(reverse: Bool) {
        let current = Self.toolbarTools.firstIndex { $0.tool == annotationView.currentTool }
        // 环绕算术走 CyclicIndex.step（纯函数，已离屏测试过边界）
        selectTool(atIndex: CyclicIndex.step(current,
                                             count: Self.toolbarTools.count,
                                             reverse: reverse))
    }

    /// 按工具栏下标选中工具（数字键直选、Tab 循环、按钮点击都走这里）。
    /// 按工具类型选中（键盘助记键 P/M 走这里，不依赖工具栏顺序 ——
    /// 顺序会随加工具漂移，类型不会）。
    func selectTool(_ tool: DrawingTool) {
        guard let index = Self.toolbarTools.firstIndex(where: { $0.tool == tool }) else { return }
        selectTool(atIndex: index)
    }

    func selectTool(atIndex index: Int) {
        guard index >= 0 && index < Self.toolbarTools.count else { return }
        let tool = Self.toolbarTools[index].tool
        if annotationView.currentTool != tool {
            // 切工具 = 换一种工作模式，顺手清掉选中：否则"画完序号（自动选中）
            // → 切箭头 → 按序号圆心"会被当成移动刚选中的序号，而用户的意图
            // 显然是从它引一根箭头。显式点选的选中不受此影响（没切工具就还在）。
            annotationView.selectedKey = nil
        }
        annotationView.currentTool = tool
        updateToolButtonStates(selectedIndex: index)
        Preferences.shared.lastToolTag = index
    }

    @objc private func watermarkToggled(_ sender: NSButton) {
        annotationView.watermarkConfig.enabled = (sender.state == .on)
    }

    @objc private func watermarkTextChanged(_ sender: NSTextField) {
        annotationView.watermarkConfig.text = sender.stringValue
    }

    /// 水印文本**边打字边同步**。
    ///
    /// 只挂 `action` 是不够的：`NSTextField` 默认 `sendsActionOnEndEditing` 相关行为下，
    /// action 只在回车/失焦时才发 —— 用户输完自定义文本直接点「保存」，
    /// `watermarkConfig.text` 还是旧值，导出的水印和输入框里看到的根本不是一回事。
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === watermarkField else { return }
        annotationView.watermarkConfig.text = field.stringValue
    }

    /// 水印输入框里按 Enter / Esc：结束输入并把焦点交回画布，不让 field editor 继续吞快捷键。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === watermarkField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:))
            || commandSelector == #selector(NSResponder.insertNewline(_:)) {
            focusCanvas()
            return true
        }
        return false
    }

    @objc func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = ImageEncode.supportedTypes
        panel.nameFieldStringValue = "screenshot.png"

        panel.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK, let url = panel.url,
                  let self = self else { return }

            // 合成必须在主线程（AppKit 绘制）；**编码与写盘挪后台**（P2-8）：
            // PNG deflate 是导出路径的大头（export_perf_probe 实测 3200×2000：
            // 编码 49ms vs 合成 2.5ms；Intel 老机上是数百毫秒），放主线程就是 ⌘S 冻 UI。
            let image = self.annotationView.compositeImage()
            // 快照「这一版」的指纹：后台完成时按它标记，而不是按当时的画布 ——
            // 用户在编码期间又画了一笔的话，那一笔不冒充已保存（见 markContentExported(matching:)）。
            let fingerprint = self.annotationView.contentFingerprint
            // 编码输入在主线程固化成 CGImage：**后台线程绝不触碰 NSImage**（线程契约
            // 见 ImageEncode 文件头 —— P2-8 挪后台时连 NSImage 一起扔过去，与主线程
            // 并发触碰同一对象，引发过度释放崩溃）。取 rep 逻辑与 ImageEncode.png 的
            // NSImage 入口一致，两条路的编码输入同源。
            let cgImage = image.representations
                .compactMap({ $0 as? NSBitmapImageRep }).first?.cgImage

            DispatchQueue.global(qos: .userInitiated).async {
                // `image` 仅作生命周期锚：rep.cgImage() 可能直接引用 rep 的位图缓冲，
                // NSImage（连同 rep）必须活到编码完成 —— 显式捕获，后台不触碰它。
                _ = image
                // 编码失败与写盘失败是两件事，提示也要分开。
                // 这条以前是静默 return：用户点了「保存」什么都没发生，也不知道没存上。
                guard let cgImage, let data = ImageEncode.data(from: cgImage, url: url) else {
                    DispatchQueue.main.async { self.presentEncodeFailure(url: url) }
                    return
                }
                do {
                    try data.write(to: url, options: .atomic)
                    // 写成功了才算送出：失败时保留未保存状态，关窗仍会确认。
                    // 标记的是合成那一刻的版本（见上）。
                    DispatchQueue.main.async {
                        self.annotationView.markContentExported(matching: fingerprint)
                        self.flashHUD("已保存")
                    }
                } catch {
                    // 以前是 try? 静默吞掉 —— 磁盘满 / 无权限时用户完全不知道没存上
                    DispatchQueue.main.async { self.presentWriteFailure(error, url: url) }
                }
            }
        }
    }

    /// 把图片写进剪贴板。返回是否**真的**写成功 —— Enter 的"复制并关闭"靠它决定能不能关窗。
    ///
    /// **两段式**（P2-8）：旧版在主线程同步走「合成 → PNG 编码 → 写临时文件 →
    /// writeObjects」，PNG deflate 是大头（export_perf_probe 实测 49ms/3200×2000，
    /// Intel 老机数百毫秒），⌘C 冻 UI。现在：
    ///   · 第一段（主线程，即刻）：写**图片内容**——主目标，粘贴到聊天/文档立即可用，
    ///     写失败如实报错，返回值语义不变；
    ///   · 第二段（后台 → 主线程）：PNG 编码 + 写临时文件就绪后，若剪贴板**仍是
    ///     本次复制的内容**（changeCount 守卫），重写并补上文件 URL。
    /// 降级路径与旧版一致：临时文件失败 → 只有图片内容（旧版同样如此）。
    @discardableResult
    @objc func copyImage() -> Bool {
        // ⌘C 挂在本窗口的主菜单上（应用级 key equivalent），所以焦点在 OCR 结果面板里
        // 按 ⌘C 也会走到这里。那时用户的意图显然是"复制选中的文字"而不是"复制整张图"，
        // 这里按 key window 分流 —— 否则在面板里选了一段字按 ⌘C，剪贴板里进的是图片。
        if let ocr = ocrResultWindow, ocr.isKeyWindow {
            guard let text = ocr.copySelectionOrAllToPasteboard() else {
                NSSound.beep()
                return false
            }
            let selected = ocr.selectedText != nil
            flashHUD(selected ? "已复制选中文字（\(text.count) 字）"
                              : "已复制全部识别结果（\(text.count) 字）")
            return true
        }

        let image = annotationView.compositeImage()

        // 第一段：只写图片内容。先清剪贴板再写（清空不可逆，但 writeObjects 失败时
        // 我们会如实报错而不是闪「已复制」—— 返回值以前被丢掉过，就是这类假成功）。
        let pb = NSPasteboard.general
        let changeCountBefore = pb.changeCount
        pb.clearContents()
        guard pb.writeObjects([image]) else {
            NSSound.beep()
            flashHUD("未能写入剪贴板，截图和标注仍在")
            return false
        }
        annotationView.markContentExported()
        flashHUD("已复制")

        // 第二段：临时 PNG 就绪后补上「图片文件」目标（访达 ⌘V 存 .png 用）。
        enqueueTemporaryPNG(image, changeCountAtCopy: changeCountBefore)
        return true
    }

    /// 第二段的后台管道。changeCount 守卫的含义：本窗口本次复制会把计数推到
    /// `changeCountAtCopy + 1`，后台完成时若计数**正好**是这个值，说明期间没有
    /// 任何人（包括我们自己）再写过剪贴板，可以安全重写补上文件 URL；若不是，
    /// 用户已经复制了别的内容 —— 绝不覆盖，本轮就没有文件目标（与旧版
    /// 「临时 PNG 写失败则只有图片内容」的降级等价）。
    ///
    /// 降级路径（任一步不成就只保留图片内容，不打扰用户）：取不到位图 rep、
    /// 编码失败、写盘失败。
    ///
    /// **线程契约**（2026-11-20 崩溃修复）：P2-8 曾把 `image`（NSImage）整个扔进
    /// 后台队列编码 —— NSImage 内部是可变状态（representations 数组、rep 缓存），
    /// 而且同一份 image 已被第一段 `writeObjects` 注册成剪贴板懒数据提供者，
    /// 接收方粘贴时主线程会回调进同一对象；两个线程并发触碰，引用计数/内部缓存
    /// 被写坏，SIGSEGV（2026-11-16/11-19 五份崩溃报告全部落在本闭包）。
    /// 现在主线程把编码输入固化成不可变的 CGImage、文件名也在主线程生成
    /// （共享 DateFormatter 非线程安全），后台全程只碰 CGImage / Data / URL；
    /// NSImage 留给回主线程的第二段写剪贴板用 —— 闭包链持有它，活到编码完成。
    private func enqueueTemporaryPNG(_ image: NSImage, changeCountAtCopy: Int) {
        // 取 rep 的逻辑与 `ImageEncode.png(from: NSImage)` 的主路径一致，保证
        // 后台编码与主线程路径是同一份位图输入（两条入口字节逐位一致由
        // export_encode_probe §5 守住）。
        let cgImage = image.representations
            .compactMap({ $0 as? NSBitmapImageRep }).first?.cgImage
        guard let cgImage else { return }
        let url = Self.temporaryPNGURL()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = ImageEncode.png(from: cgImage) else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                return
            }
            // 刻意不捕获窗口 self：Enter「复制并关闭」会立即关窗并释放窗口引用，
            // 补写文件 URL 仍应完成；只操作剪贴板本身，并校验期间无人改过剪贴板。
            DispatchQueue.main.async {
                let pb = NSPasteboard.general
                guard pb.changeCount == changeCountAtCopy + 1 else { return }
                pb.clearContents()
                if !pb.writeObjects([image, url as NSURL]) {
                    // 补写失败时退回第一段已成功的纯图片内容，不能把剪贴板清空留在失败态
                    pb.clearContents()
                    _ = pb.writeObjects([image])
                }
            }
        }
    }

    // MARK: - 视觉反馈

    private var hudLabel: NSTextField?

    /// 在画布中央短暂显示一条提示。
    ///
    /// 快捷键必须有反馈：⌘C 之后界面上什么都不变的话，用户不确定到底生效没有，
    /// 会重复按很多次。Enter 虽然会关窗口（本身就是反馈），但用它统一处理也无害。
    /// 非 private：AppDelegate 在历史写盘失败时要借它提示一句
    func flashHUD(_ text: String) {
        hudLabel?.removeFromSuperview()

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        label.layer?.cornerRadius = 6
        label.sizeToFit()
        label.frame.size.width += 28
        label.frame.size.height += 14
        label.frame.origin = NSPoint(
            x: annotationView.frame.midX - label.frame.width / 2,
            y: annotationView.frame.midY - label.frame.height / 2
        )
        label.alphaValue = 0
        contentView?.addSubview(label)
        hudLabel = label

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            label.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    label.animator().alphaValue = 0
                } completionHandler: { [weak self] in
                    label.removeFromSuperview()
                    if self?.hudLabel === label { self?.hudLabel = nil }
                }
            }
        }
    }

    /// 编码阶段失败（写盘还没开始）。与 `presentWriteFailure` 分开，
    /// 因为两者的原因与用户能采取的行动不同：编码失败多半是内存，写盘失败多半是磁盘/权限。
    private func presentEncodeFailure(url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let ext = url.pathExtension.uppercased()
        let format = ext.isEmpty ? "PNG" : ext
        let alert = NSAlert()
        alert.messageText = "导出失败"
        alert.informativeText = "图片编码失败（\(format)）。这通常意味着内存不足，关掉一些窗口后重试即可；"
            + "若保存的是 HEIC，也可能是这台机器没有 HEIC 编码器，可改存 PNG。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        presentAlertOnTop(alert)
    }

    private func presentWriteFailure(_ error: Error, url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "保存失败"
        alert.informativeText = "无法写入 \(url.path)\n\n\(error.localizedDescription)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        presentAlertOnTop(alert)
    }

    // MARK: - 导出辅助

    /// 临时 PNG 的目标 URL。**只在主线程调**：文件名来自共享的 `timestampFormatter`
    /// （DateFormatter 非线程安全 —— P2-8 曾让它跟着编码一起下后台）。目录顺手在
    /// 这里建（纳秒级），后台只管编码 + 写盘。
    ///
    /// 文件名带毫秒时间戳，避免连续复制时互相覆盖（文件引用会失效）。
    private static func temporaryPNGURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AISnap", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "AISnap-\(timestampFormatter.string(from: Date())).png"
        return dir.appendingPathComponent(name)
    }

    /// 清掉历史遗留的临时 PNG。
    ///
    /// 复制图片时会往 `tmp/AISnap/` 写一份 PNG（给只认文件 URL 的接收方用），
    /// 但**从来没有清理过** —— 复制几百次就是几百个 1-5MB 的文件躺在临时目录里，
    /// 直到系统自己想起来回收。启动时删掉超过 24 小时的：剪贴板里那份文件 URL 引用
    /// 基本都产生于本次会话，留一天足够安全，又能把占用封顶。
    static func cleanUpTemporaryPNGs(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AISnap", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }

        let cutoff = Date().addingTimeInterval(-age)
        for url in entries where url.pathExtension.lowercased() == "png" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()

    @objc private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "AISnap"
        alert.informativeText = "macOS 截图标注工具\n\n支持箭头、矩形、圆形、椭圆、聚光灯、表情贴纸、水印等标注功能。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好的")
        presentAlertOnTop(alert)
    }

    @objc private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "AISnap 使用帮助"
        alert.informativeText = """
        【绘图工具】
        - 箭头：在画布上拖拽绘制箭头标注
        - 矩形：拖拽绘制矩形边框
        - 圆角：拖拽绘制圆角矩形（圆角随线宽放大，线宽越大圆角越明显）
        - 圆形：拖拽绘制正圆（取宽高较大值为直径）
        - 椭圆：拖拽绘制椭圆（宽高独立）
        - 聚光：拖拽框选高亮区域，其余区域变暗
        - 序号：单击放置带数字的圆形标记，编号自动递增（1、2、3…）
        - 文字：单击放置后直接打字，回车确认、Esc 取消（见下）
        - 马赛克：拖拽框选一块区域，替换为像素化色块
        - 模糊：拖拽框选一块区域，替换为高斯模糊
        - 橡皮：拖拽抹掉经过的标注对象（可撤销，整笔算一步）
        - 取色：移到目标处单击，颜色成为当前颜色，HEX 自动复制到剪贴板
        - 画笔（P）/ 马克笔（M）：自由手绘，整笔可选中、移动、旋转、撤销
        - 放大镜（G）：单击放置 2.5× 放大区，拖动换取样位置（不会穿透打码露出原图）

        【区域选区】
        - 拖拽框选，松手进入可调整态：拖内部移动、拖 8 个手柄缩放、框外拖拽重选
        - 方向键微调 ±1pt（按住 Shift ±10pt）；双击/Enter 或点「确认」按钮进标注
        - 点选区旁「取消」按钮、按 Esc 或点右键都会退出截图；切到其他应用也会自动退出选区

        【取色器】
        - 移动鼠标即显示 11×11 放大镜与色值，长按拖拽可以边移边比色
        - 取到的是**原始截图**的颜色，不包含你已经画上去的标注
          （否则"这个位置是什么颜色"会随你画过什么而变）
        - 松手时把当前颜色切换成取到的颜色，并复制 #RRGGBB 到剪贴板
        - 取色后仍停在取色工具，方便连续比几个色；按数字键或 Tab 即可换回绘图工具

        【隐私打码】
        - 马赛克与模糊都直接读原始截图的像素，与画布上的其它标注无关，
          因此"先打码、再画箭头"和"先画箭头、再打码"结果一样
        - 选中后按 Option 拖拽可以旋转，理论上模糊区会略微错位，
          打码区域仍完整覆盖，不会漏出原文
        - 打码强度可在「偏好设置 → 通用」调节（0.5–3.0 倍，作用于之后新画的打码）

        【文字标注】
        - 单击画布即可输入，放完就能打字，不用再点第二次
        - 回车确认，Esc 取消；点到别处也会自动确认
        - 双击已有文字可以重新编辑（改错字不用删了重画）
        - 字号默认 20；选中后用缩放手柄拖拽即可调大小（缩放作用在字号上）
        - 颜色跟随工具栏当前颜色

        【箭头样式】
        选中"箭头"工具后，用工具栏的「箭头样式」下拉切换：
        实心 / 开放 / 虚线 / 菱形 / 圆端 / 点菱 / 双向 / 双开放。
        其中「双向」「双开放」两端都有箭头。

        【线型】
        矩形与椭圆（含正圆）支持实线 / 虚线 / 点线，用工具栏的「线型」下拉切换，
        选取后新建的形状即采用该线型。箭头的线型请用上面的「箭头样式」——
        它的虚线、点菱等预设已包含线型。
        注：虚线形状的空隙不影响点选 —— 命中检测始终按实线判定，
        因此点到空隙上同样能选中该形状。

        【端点捕捉】
        鼠标悬停在已有对象的中心、边角、象限点附近时
        会显示青色十字捕捉指示器，便于精确对齐（如同心圆）

        【贴纸】
        从下拉菜单选择表情，然后在画布上单击放置

        【编辑操作】
        - 点击对象可选中，拖拽可移动
        - 选中后右上角出现红色 X 可删除
        - Delete 键也可删除选中对象
        - Cmd+Z 撤销，Cmd+Shift+Z 重做

        【变换操作】
        - Option + 拖拽 = 旋转选中对象
        - Shift + 拖拽 = 缩放选中对象

        【颜色】
        点击颜色圆点切换颜色，"换色"按钮切换调色板

        【水印】
        勾选"启用"并输入文本，导出时自动叠加平铺水印

        【键盘】
        标注阶段可以全程不碰鼠标：
        - Enter        复制到剪贴板并关闭窗口（最常用，一步到位）
        - F3           把这张图钉在屏幕上，然后关闭窗口
        - ⌘C           复制到剪贴板（不关窗口）
        - ⌘S           保存为文件（PNG / JPEG / HEIC）
        - P / M / G    切换画笔 / 马克笔 / 放大镜
        - Tab / ⇧Tab   循环切换绘图工具
        - 1 ~ 9        直接选中前 9 个绘图工具（按工具栏从左到右的顺序）
        - 0 / - / =    直接选中第 10 / 11 / 12 个（模糊 / 橡皮 / 取色）
        - Esc          优先中断手势 / 取消选中 / 清除识别框；没有可取消的项时直接关闭标注
        - ⌘W           关闭标注（有未送出内容先确认）
        - ⌘Esc         不弹确认直接丢弃并关闭标注（不想保存时一键退出）
        - 右键         画布上弹出快捷菜单：复制并关闭 / 保存 / 贴图 / 关闭 / 直接丢弃退出
        - Delete       删除选中的对象（连同挂在它上面的箭头）
        - ⌘Z / ⇧⌘Z     撤销 / 重做
        - ⌘D           显示 / 隐藏右侧的 Layer B 调试面板（开发用，默认隐藏）

        【贴图（Pin）】
        点工具栏「贴图」或按 F3，图就钉在屏幕上，可以一边看着一边做别的事。
        - 拖动：直接拖
        - 缩放：滚轮，或右键菜单的放大/缩小/实际大小
        - 双击：关闭这张贴图
        - 右键：复制 / 保存 / 不透明度 / 关闭这张 / 关闭全部
        - Esc：关闭当前贴图（点过它之后生效）
        贴图会跟随你切换桌面和全屏应用，并且不会被后续截图拍进去。
        
        【导出】
        - 保存：导出为 PNG / JPEG / HEIC（写盘失败会保留画布并提示原因）
        - 复制：复制到系统剪贴板（写入图片内容，并尽快补上图片文件 URL，
          因此既可粘贴到聊天窗口，也可在访达里 ⌘V 存成 .png；若期间又复制了别的内容则不再改写）
        - 贴图：把当前画面钉在屏幕上（F3），可拖动、滚轮缩放、双击关闭

        【文字识别（OCR）】
        - 点「OCR」识别截图里的文字：结果先按阅读顺序列在面板里，选好片段再复制
          （识别期间按钮会变灰，重复点击不会开第二个任务）
        - 识别到的地方会在画布上框出来，按 Esc 清除
        - 完全本地离线（系统自带 Vision），不需要联网、不需要账号
        - 识别的是当前对外合成画面（包含打码效果）；识别后若再改打码或标注，
          旧识别结果会自动失效，避免复制过期文字

        【截图历史】
        - 每次截图都会在原图留一份（不含后续标注与打码），最多最近 \(CaptureHistory.maximumEntries) 张
        - 状态栏菜单 →「截图历史…」可浏览、用原图重新标注、复制、删除或清空
        - 截图常含敏感内容：不需要就清空，或到「偏好设置 → 通用 → 保留截图历史」关掉
          （关掉后连写盘都不发生；已有文件不会被自动删除）

        【设置会自动记住】
        线宽、颜色、线型、箭头样式、调色板、水印与上次使用的工具都会保存下来，
        下次启动沿用，不需要每次重新调。
        要恢复到出厂值：点状态栏图标 →「偏好设置…」。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.beginSheetModal(for: self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 会报告"一次拖拽从哪开始、到哪结束"的滑杆

/// `NSSlider` 是**连续**发 action 的：一次拖拽会发出几十次 action。
/// 若每次 action 都记一条撤销，用户按一次 ⌘Z 只退回 0.24px 的一小步 ——
/// 从 30 拖到 15 得按几十次才退得回去（实测 37 次 action → 37 条撤销记录）。
///
/// 重写 `mouseDown` 是最可靠的切分点：`super.mouseDown` 内部会一直跑到鼠标松开
/// （NSSlider 自己的拖拽跟踪循环），所以"调用前"与"返回后"正好是这次拖拽的两端。
/// `NSSlider` 本身没有 begin/end 回调，`isContinuous = false` 又会牺牲拖拽时的实时预览。
final class GestureReportingSlider: NSSlider {
    var onGestureBegin: (() -> Void)?
    var onGestureEnd: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onGestureBegin?()
        super.mouseDown(with: event)   // 内部跑到鼠标松开
        onGestureEnd?()
    }
}
