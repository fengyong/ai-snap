import Cocoa
import ScreenCaptureKit

/// 只弱引用覆盖层的辅助盒：回调闭包强持有盒子，盒子弱持有覆盖层，避免闭包循环引用
private final class WeakRegionSelectionBox {
    weak var value: RegionSelectionWindow?
}

/// 保证 continuation 最多被 resume 一次（用于「真超时」赛跑，不阻塞等待挂起的 SCK 子任务）。
private final class OnceBoolContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Bool) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var statusItem: NSStatusItem!
    /// 状态栏菜单。不再直接挂到 `statusItem.menu`（那样左键/右键都只会弹菜单、无法绑动作），
    /// 而是在按键动作解析为 `.menu` 时由我们自己弹出（见 `statusBarClicked(_:)`）。
    private var statusMenu: NSMenu!
    private var regionSelectionWindow: RegionSelectionWindow?

    /// 每次发起截图都 +1 的代号。
    ///
    /// 用来作废"迟到的异步任务"：`presentRegionSelection` 里的 Task 强持有那个 window，
    /// 并在 `await freezeScreens()` 之后**无条件** `beginSelection()`（它会
    /// `makeKeyAndOrderFront` + 把每个覆盖层 `orderFront`）。用户在冻结完成前再按一次
    /// 快捷键时，第一次的 Task 醒来后仍会把一个**已经无主**的覆盖层推上屏 —— 屏幕上
    /// 多出一个没人管的僵尸覆盖层。有代号就能让迟到的那次直接放弃并自己收干净。
    private var captureGeneration = 0

    /// 窗口截图是否正在"权限预检 / 丢弃确认"当中。防重入用。
    ///
    /// 防重入必须在**同步段**占坑：权限预检是 await，两次快速按键都会在挂起处
    /// 溜过守卫，于是调度出两次捕获、第二次覆盖 `annotationWindow` 引用。
    /// 进入选择模式之后模态由 `windowPickOverlay != nil` 表达，这个旗子只护前置段。
    private var windowCaptureInFlight = false
    /// 区域截图在权限预检 await 期间的同步段占坑标记
    private var regionPermissionCheckInFlight = false
    /// 占坑序号：每发起一次区域截图 +1，用于「只放自己那一次」的释放守卫
    private var regionPermissionClaim = 0
    /// 权限占坑的兜底释放时限。远大于正常探测耗时（`CGPreflightScreenCaptureAccess`
    /// 命中时是同步的），只为「探测永久挂住」这一种故障兜底。
    private static let regionPermissionClaimTimeout: TimeInterval = 15
    /// 窗口选择模式覆盖层。非 nil 即处于模态选择中（热键/菜单入口据此拒绝重入）。
    private var windowPickOverlay: WindowPickOverlay?
    /// 窗口截图权限预检占坑序号：看门狗只释放自己那一次，不误清新请求的占坑。
    private var windowCaptureClaim = 0
    /// 延迟截图的倒计时。非 nil 即倒计时中（此时不再接受第二次延迟请求）。
    private var countdownHUD: CountdownHUD?
    private var annotationWindow: AnnotationWindow?
    private var settingsWindowController: SettingsWindowController?
    private var historyWindow: HistoryWindow?

    /// ⌘Q / 菜单里的「退出 AISnap」也要走一遍"放弃标注"的确认。
    ///
    /// 用 `.terminateLater` + sheet 确认而不是同步 `runModal()`：
    /// 标注窗层级 27，模态弹窗会被压到层级 8 藏进画布背后。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let window = annotationWindow else { return .terminateNow }
        guard window.hasUnsavedContent else { return .terminateNow }
        window.confirmDiscardIfNeededAsync { confirmed in
            NSApp.reply(toApplicationShouldTerminate: confirmed)
        }
        return .terminateLater
    }

    /// 切到别的应用：选区阶段直接取消覆盖层；标注阶段把冻结背景撤下、标注窗降回普通层级。
    /// 这样无论 ⌘Tab 还是点 Dock，用户都能正常在其它应用里工作，不再被冻屏层盖住。
    func applicationDidResignActive(_ notification: Notification) {
        if annotationWindow == nil, regionSelectionWindow?.isAwaitingSelection == true {
            regionSelectionWindow?.cancelSelection()
            regionSelectionWindow = nil
        }
        regionSelectionWindow?.suspendBackground()
        annotationWindow?.suspendAboveOtherApps()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        annotationWindow?.restoreAboveOtherApps()
        regionSelectionWindow?.resumeBackground()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusBar()
        setupHotkeys()
        // 首次启动时请求屏幕录制权限
        requestScreenCapturePermission()
        // 清掉历史遗留的临时 PNG（复制图片会写一份，但以前从不清理）
        AnnotationWindow.cleanUpTemporaryPNGs()
        // 自动检查更新默认关闭；开着但没配地址时也直接跳过（不打扰）
        if Preferences.shared.automaticallyChecksForUpdates {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.runUpdateCheck(triggeredByUser: false)
            }
        }
    }

    // MARK: - Hotkeys

    /// 注册全局快捷键。改动后（设置窗口）也走这里。
    private func setupHotkeys() {
        let problems = HotkeyRegistration.applyAll(
            regionHandler: { [weak self] in self?.performHotkeyAction { self?.startRegionCapture() } },
            windowHandler: { [weak self] in self?.performHotkeyAction { self?.startWindowCapture() } }
        )

        guard !problems.isEmpty else { return }

        // 注册失败要主动说 —— 否则用户按快捷键没反应，会以为是应用坏了。
        // 快捷键被占用通常会持续存在，所以每次启动都提醒，直到改掉。
        DispatchQueue.main.async { [weak self] in
            self?.presentHotkeyProblemAlert(problems)
        }
    }

    private func presentHotkeyProblemAlert(_ problems: [String]) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "全局快捷键未能全部生效"
        alert.informativeText = problems.joined(separator: "\n") + "\n\n可在「偏好设置」里改键。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "打开偏好设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            showPreferences()
        }
    }

    /// 全局热键动作的统一入口：前台应用命中忽略列表时直接跳过。
    ///
    /// **只能包热键回调**，不能加进 `startRegionCapture`/`startWindowCapture` 本身 ——
    /// 那两个方法也被状态栏菜单调用，用户主动点菜单时不应受忽略列表影响。
    /// 判定必须在一切开窗/激活动作之前同步完成：Carbon 热键不会激活本应用，
    /// 此刻 frontmostApplication 仍是用户所在的 app，判定才准确。
    private func performHotkeyAction(_ action: () -> Void) {
        guard !isFrontmostAppIgnored() else { return }
        action()
    }

    private func isFrontmostAppIgnored() -> Bool {
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return HotkeyIgnorePolicy.isIgnored(bundleID: bundleID,
                                            rules: Preferences.shared.ignoredBundleIdentifiers)
    }

    /// 截图历史窗口。没有记录时也照常打开 —— 窗口里会说明"还没有记录"，
    /// 比点了菜单什么都不发生要好。
    @objc private func showHistory() {
        if historyWindow == nil {
            let window = HistoryWindow()
            window.onOpen = { [weak self] capture in
                self?.openAnnotationWindow(with: capture)
            }
            historyWindow = window
        }
        historyWindow?.reload()
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showPreferences() {
        if settingsWindowController == nil {
            let controller = SettingsWindowController()
            // 改键后重新注册，并把问题回传给设置窗口显示
            controller.onHotkeysChanged = { [weak self] in
                HotkeyRegistration.applyAll(
                    regionHandler: { [weak self] in self?.performHotkeyAction { self?.startRegionCapture() } },
                    windowHandler: { [weak self] in self?.performHotkeyAction { self?.startWindowCapture() } }
                )
            }
            controller.onCheckForUpdates = { [weak self] in
                self?.runUpdateCheck(triggeredByUser: true)
            }
            settingsWindowController = controller
        }
        settingsWindowController?.present()
    }

    // MARK: - 更新

    @objc private func checkForUpdatesManually() {
        runUpdateCheck(triggeredByUser: true)
    }

    /// 检查更新。
    ///
    /// `triggeredByUser` 决定"没配置 / 失败"要不要出声：手动点的时候必须说明原因，
    /// 而启动时自动检查失败应该**完全静默** —— 一个截图工具因为后台联网失败弹窗，
    /// 是纯粹的打扰。
    private func runUpdateCheck(triggeredByUser: Bool) {
        // 偏好在**外壳**读一次传进去：`UpdateChecker` 保持纯逻辑，
        // 于是「给定一段地址测它的解析」可以离屏做，不必碰真实的 UserDefaults。
        guard let feedURL = UpdateChecker.feedURL(from: Preferences.shared.updateFeedURL) else {
            guard triggeredByUser else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "尚未配置有效的更新地址"
            alert.informativeText = "请在「偏好设置 → 高级 → 清单地址」里填入 https:// 开头的更新清单地址（http 会被系统拦截，不被支持；本地测试可用 file://）。\n\n"
                + "清单是一个 JSON 文件，例如：\n"
                + "{\"version\": \"1.2.0\", \"downloadURL\": \"https://…\", \"notes\": \"修复了…\"}"
            alert.addButton(withTitle: "打开偏好设置")
            alert.addButton(withTitle: "好")
            if alert.runModal() == .alertFirstButtonReturn { showPreferences() }
            return
        }

        UpdateChecker.check(currentVersion: AppInfo.currentVersion,
                            feedURL: feedURL) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .upToDate(let current):
                guard triggeredByUser else { return }
                self.presentUpdateAlert(
                    title: "已是最新版本",
                    text: "当前版本 \(current)。",
                    downloadURL: nil)

            case .updateAvailable(let current, let version, let downloadURL, let notes):
                self.presentUpdateAlert(
                    title: "有新版本 \(version)",
                    text: "当前版本 \(current)。" + (notes.map { "\n\n\($0)" } ?? ""),
                    downloadURL: URL(string: downloadURL))

            case .failed(let reason):
                guard triggeredByUser else { return }
                self.presentUpdateAlert(title: "检查更新失败", text: reason,
                                        downloadURL: nil)
            }
        }
    }

    private func presentUpdateAlert(title: String, text: String, downloadURL: URL?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .informational
        if let downloadURL = downloadURL {
            alert.addButton(withTitle: "前往下载")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(downloadURL)
            }
        } else {
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    // MARK: - Screen Recording Permission

    private func requestScreenCapturePermission() {
        if #available(macOS 10.15, *) {
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
            }
        }
    }

    /// 权限判定。
    ///
    /// `CGPreflightScreenCaptureAccess()` 有一个众所周知的假阴性：用户到系统设置里
    /// 授权之后，**同一个进程生命周期内它仍可能返回 false**（系统要求重启应用才更新
    /// 这个标志）。只信它的话，用户明明已经授权，却被反复引导去授权 —— 怎么点都没用。
    ///
    /// 所以 preflight 返回 false 时再探一次。**但兜底判据不能用像素**：
    /// 没有权限时 `CGWindowListCreateImage` 依然会返回一张**非 nil、完全不透明**的
    /// 桌面图 —— 按"有没有非透明像素"判定会**恒为真**，等于把权限门整个删掉。
    /// 实测对照（同一个二进制，只换运行身份）：
    ///
    /// | 运行方式 | preflight | 像素探测 |
    /// |---|---|---|
    /// | 直接跑（已授权） | `true` | `true` |
    /// | 经 `launchctl` 跑（无授权） | `false` | **`true`** ← 误判 |
    ///
    /// 无权限那次的探测像素是 `(45,45,50,255)`，四个像素一模一样 —— 那是壁纸，不是屏幕内容。
    ///
    /// 改用 ScreenCaptureKit 的**权限专属信号**：没有权限时 `SCShareableContent`
    /// 抛 `SCStreamErrorDomain -3801`（「用户拒绝了…TCC」），有权限时正常返回。
    /// 这也正是抓图本身用的框架，顺带把已经迁走的 deprecated API 从本文件清掉。
    ///
    /// 非 private：探针要直接验证"已授权时不得被判成无权限"。
    func checkScreenCapturePermission() async -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return await canQueryShareableContent()
    }

    /// 用 `SCShareableContent` 探测权限（权限专属信号，见上）。
    ///
    /// **fail-closed**：任何失败都按无权限处理 —— 报错、拿不到答案一律 false，
    /// 宁可多弹一次授权引导，也不能让用户在没有权限的情况下截出一张黑图还不知道为什么。
    /// 反方向不可能出错：只有 SCK **成功**才判 true，而成功本身就等于实时 TCC 说"允许"。
    ///
    /// 曾经是"信号量 + 1 秒超时"的同步版本，为的是迁就两个同步调用点。代价是
    /// SCK 偶发慢时**主线程整整卡 1 秒**（截图入口，用户直接能感觉到）。
    /// 现在两个调用点都改成 `Task { @MainActor in ... }` + `await`，主线程照常跑 runloop。
    ///
    /// **超时是真的超时**：旧实现用 `withTaskGroup` 让探测与计时赛跑，但
    /// `cancelAll()` 取消不了 `SCShareableContent`，group 退出前必须等所有子任务返回 ——
    /// 子任务真挂住时外层 `await` 一样永久挂住，热键随之永久失效。
    /// 现在改用非结构化子任务 + 一次性 continuation 赛跑：先完成者唤醒调用方，
    /// 外层立刻返回（超时 fail-closed 为 false），挂起的探测自己留在后台自生自灭。
    func canQueryShareableContent(timeout: TimeInterval = 3) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = OnceBoolContinuation(continuation)
            Task { [weak self] in
                _ = self
                do {
                    _ = try await SCShareableContent.excludingDesktopWindows(
                        false, onScreenWindowsOnly: true)
                    once.resume(true)
                } catch {
                    once.resume(false)
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
                once.resume(false)
            }
        }
    }

    /// 展示屏幕录制权限引导。
    ///
    /// 文案以 `ScreenCaptureError.userMessage` 为单一来源 —— 错误类型本身就携带了
    /// 「该怎么解决」的说明，避免这里再抄一份、日后两处漂移。
    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = ScreenCaptureError.permissionDenied.userMessage ?? ""
        alert.alertStyle = .warning
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    // MARK: - Status Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "camera.viewfinder",
                               accessibilityDescription: "AISnap")

        statusMenu = makeStatusMenu()

        // 关键：**不要**设 `statusItem.menu`。一旦设置，AppKit 会在点击时自动弹菜单，
        // 收不到按键动作，也就无法为左/右/中键分别绑动作。
        // 改为订阅三种鼠标抬起事件，在 action 里按当前偏好路由。
        button.target = self
        button.action = #selector(statusBarClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp, .otherMouseUp])
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "区域截图", action: #selector(startRegionCapture), keyEquivalent: "1"))
        menu.addItem(NSMenuItem(title: "窗口截图", action: #selector(startWindowCapture), keyEquivalent: "2"))
        menu.addItem(NSMenuItem(title: "取消当前截图 / 关闭标注", action: #selector(cancelActiveCapture), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(makeDelayedCaptureSubmenu())
        menu.addItem(NSMenuItem(title: "截图历史…", action: #selector(showHistory), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "检查更新…", action: #selector(checkForUpdatesManually), keyEquivalent: ""))
        // 不给 keyEquivalent：状态栏菜单只在菜单展开时响应按键，
        // 标上 ⌘, 会让人以为随时可用，不如不标。
        menu.addItem(NSMenuItem(title: "偏好设置…", action: #selector(showPreferences), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        // 没有贴图时置灰（见 validateMenuItem）
        menu.addItem(NSMenuItem(title: "关闭全部贴图", action: #selector(closeAllPins), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q"))

        for item in menu.items {
            item.target = self
        }
        return menu
    }

    /// 状态栏图标点击：按「哪个键 + 当前偏好」路由到对应动作。
    ///
    /// 事件类型与 buttonNumber 的对应：
    /// - 左键 `.leftMouseUp`，buttonNumber 0
    /// - 右键 `.rightMouseUp`，buttonNumber 1（control-click 也会被系统合成成右键）
    /// - 中键 `.otherMouseUp`，buttonNumber 2
    @objc private func statusBarClicked(_ sender: NSStatusBarButton?) {
        guard let button = sender ?? statusItem.button else { return }
        let event = NSApp.currentEvent

        let action: TrayClickAction
        switch event?.buttonNumber {
        case 1:  action = Preferences.shared.trayRightAction
        case 2:  action = Preferences.shared.trayMiddleAction
        default: action = Preferences.shared.trayLeftAction
        }

        switch action {
        case .menu:
            popUpStatusMenu(button)
        case .regionCapture:
            startRegionCapture()
        case .windowCapture:
            startWindowCapture()
        case .history:
            showHistory()
        case .noAction:
            break
        }
    }

    /// 手动弹出状态栏菜单（自动弹菜单的前提 `statusItem.menu` 已被我们弃用）。
    private func popUpStatusMenu(_ button: NSStatusBarButton) {
        button.isHighlighted = true
        // 锚点取按钮左下角、y 抬到按钮上方 2pt，菜单即贴在图标下沿展开，
        // 与系统自动弹菜单的默认位置一致。
        statusMenu.popUp(positioning: nil,
                         at: NSPoint(x: 0, y: button.bounds.height + 2),
                         in: button)
        button.isHighlighted = false
    }

    // MARK: - Actions

    /// 「延迟截图」子菜单：3 秒 / 5 秒后进入区域选区。
    /// 给用户时间去排画面（收起通知、切到目标窗口）—— 这与窗口选择模式消灭的
    /// 0.5 秒赛跑不同：延迟是**用户主动要的**等待，有可见的倒计时与取消入口。
    private func makeDelayedCaptureSubmenu() -> NSMenuItem {
        let item = NSMenuItem(title: "延迟截图", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for seconds in [3, 5] {
            let entry = NSMenuItem(title: "\(seconds) 秒后区域截图",
                                   action: #selector(startDelayedRegionCapture(_:)),
                                   keyEquivalent: "")
            entry.representedObject = seconds
            entry.target = self
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    /// 倒计时结束后走 `startRegionCapture`（权限预检 + 丢弃确认都在同一条路上）。
    @objc private func startDelayedRegionCapture(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? Int else { return }
        guard countdownHUD == nil, windowPickOverlay == nil else { return }
        countdownHUD = CountdownHUD(
            seconds: seconds,
            onEnd: { [weak self] in
                self?.countdownHUD = nil
                self?.startRegionCapture()
            },
            onCancel: { [weak self] in
                self?.countdownHUD = nil
            })
        countdownHUD?.begin()
    }

    @objc private func startRegionCapture() {
        // 权限预检是 await；同步段先占坑，防两次快速热键都穿过检查。
        guard !regionPermissionCheckInFlight, !windowCaptureInFlight else { return }
        regionPermissionCheckInFlight = true
        regionPermissionClaim += 1
        let claim = regionPermissionClaim
        Task { @MainActor in
            defer { self.releaseRegionPermissionClaim(claim) }
            guard await self.checkScreenCapturePermission() else {
                self.showPermissionAlert()
                return
            }
            self.beginRegionCapture()
        }
        // 看门狗：`canQueryShareableContent` 的 3 秒超时是**假**的 —— withTaskGroup 会等
        // 那个不响应取消的子任务（见该函数注释），探测真挂住时上面的 defer 永远不会跑，
        // 占坑标志就永久停在 true，区域截图热键从此彻底失效、直到重启。
        // 这里给一条与探测结果无关的兜底释放：只放占坑，不碰任何进行中的流程。
        // 期间若真有第二次请求溜进来，`beginRegionCapture` 的 captureGeneration
        // 会把先发起的那次整条作废，不会叠出两个覆盖层。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionPermissionClaimTimeout) {
            [weak self] in
            self?.releaseRegionPermissionClaim(claim)
        }
    }

    /// 释放某一次区域截图权限占坑。**只放自己那一次** —— 序号对不上说明占坑早已
    /// 被更晚的一次请求接管，放了会连新请求的防重入一起放掉。
    private func releaseRegionPermissionClaim(_ claim: Int) {
        guard regionPermissionClaim == claim else { return }
        regionPermissionCheckInFlight = false
    }

    /// 权限通过之后的实际流程（从 `startRegionCapture` 拆出来，便于 async 化）
    private func beginRegionCapture() {
        // 倒计时还挂着就先收（onEnd 路径上它自己已经清了，这里是「立即截图」路径的防御）
        countdownHUD?.cancel()
        countdownHUD = nil
        // 窗口选择覆盖层还开着时先收掉：macOS 15.2+ 的 display-agnostic 捕获
        // 不排除自家窗口，开着冻结会把覆盖层拍进冻结帧
        // （14.x 的 filter 路径反而排除了自家窗口 —— 两条路径行为不同，一并规避）。
        windowPickOverlay?.cancel()

        // 开新截图会把当前标注窗收掉 —— 有未送出的标注时先用 sheet 问一句（不弹 level 8 模态框）。
        // close() 会触发 onClose 顺带收掉该窗拥有的冻结覆盖层；无标注窗时也要补收残留覆盖层。
        let proceed = { [weak self] in
            guard let self else { return }
            self.regionSelectionWindow?.hideOverlays()
            self.regionSelectionWindow = nil

            // 等窗口服务器完成合成，再去冻结屏幕（一次性等待，选区确认后只需纯裁剪）。
            self.captureGeneration += 1
            let generation = self.captureGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                self?.presentRegionSelection(generation: generation)
            }
        }

        if let window = annotationWindow {
            window.confirmDiscardIfNeededAsync { [weak self, weak window] confirmed in
                guard confirmed, let self, let window else { return }
                window.close()
                if self.annotationWindow === window { self.annotationWindow = nil }
                proceed()
            }
            return
        }
        proceed()
    }

    private func presentRegionSelection(generation: Int) {
        // 等待这 0.06 秒期间又发起了一次截图 → 这次已经过时，直接不做
        guard generation == captureGeneration else { return }

        // 弱引用盒：完成回调只收自己那一次覆盖层，既不循环持有覆盖层，也不清新会话覆盖层
        let box = WeakRegionSelectionBox()
        let window = RegionSelectionWindow { [weak self, box] capture in
            guard let self = self else { return }
            let owner = box.value
            // 只允许当前仍持有引用的那一次覆盖层改自己的所有权
            guard self.regionSelectionWindow === owner else {
                owner?.hideOverlays()
                return
            }

            guard let capture = capture, capture.anchorRect != nil else {
                // 取消或失败：收掉覆盖层
                self.regionSelectionWindow?.hideOverlays()
                self.regionSelectionWindow = nil
                return
            }
            // 就地编辑：覆盖层先留着当背景（选区四周维持变暗），
            // 等标注窗口关闭时再由 onClose 收掉
            // 记一笔历史。存的是**刚截下来的原图**，不含此后画上去的标注 ——
            // 这样"重新编辑"能从干净的一张图开始（在后台写盘，不挡开窗）
            self.recordHistory(capture)
            self.openAnnotationWindow(with: capture)
        }
        box.value = window
        regionSelectionWindow = window

        Task { @MainActor in
            // 先冻结、再显示：覆盖层画的是冻结帧，所以它自己不会被拍进去
            guard await window.freezeScreens() else {
                // 只有"还是当前这一次"才能清引用/报错 —— 否则会把新一次刚建好的覆盖层清掉
                guard generation == self.captureGeneration else { return }
                self.regionSelectionWindow = nil
                self.showCaptureFailureAlert()
                return
            }
            // 冻结期间又发起了一次截图 → 这一份已经无主，自己收干净，不强推上屏
            guard generation == self.captureGeneration else {
                window.hideOverlays()
                return
            }
            // 冻结期间用户已经切到了别的应用 → 不抢焦点、不弹全屏覆盖层锁回去，直接静默取消
            guard NSApp.isActive else {
                window.cancelSelection()
                return
            }
            window.beginSelection()
        }
    }

    private func showCaptureFailureAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "屏幕捕获失败"
        alert.informativeText = """
            没能读取屏幕内容，本次截图中止。

            若反复出现，请到 系统设置 → 隐私与安全性 → 屏幕录制 里确认 AISnap 已启用。
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func startWindowCapture() {
        // 防重入必须在**同步段**占坑：权限预检是 await，两次快速按键都会在挂起处
        // 溜过守卫，于是调度出两次捕获、第二次覆盖 annotationWindow。
        guard windowPickOverlay == nil, !windowCaptureInFlight else { return }
        windowCaptureInFlight = true
        windowCaptureClaim += 1
        let claim = windowCaptureClaim

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.checkScreenCapturePermission() else {
                if self.windowCaptureClaim == claim { self.windowCaptureInFlight = false }
                self.showPermissionAlert()
                return
            }
            guard self.windowCaptureClaim == claim else { return }

            // 开新截图会把当前标注窗关掉 —— 有未送出内容先用 sheet 确认；占坑一直保持到确认完成，
            // 防止确认 sheet 开着期间又连按热键。用户取消就释放占坑、整件事不做。
            if let window = self.annotationWindow {
                window.confirmDiscardIfNeededAsync { [weak self, weak window] confirmed in
                    guard let self else { return }
                    guard confirmed, let window, self.windowCaptureClaim == claim else {
                        if self.windowCaptureClaim == claim, self.windowPickOverlay == nil {
                            self.windowCaptureInFlight = false
                        }
                        return
                    }
                    window.close()
                    if self.annotationWindow === window { self.annotationWindow = nil }
                    self.beginWindowPick()
                }
                return
            }

            self.beginWindowPick()
        }

        // 与区域截图一致的兜底看门狗：只在权限预检/确认阶段（覆盖层尚未建立）释放占坑
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.regionPermissionClaimTimeout) {
            [weak self] in
            guard let self, self.windowCaptureClaim == claim, self.windowPickOverlay == nil else { return }
            self.windowCaptureInFlight = false
        }
    }

    /// 状态栏菜单「取消当前截图 / 关闭标注」：无论焦点在哪都能从鼠标一键退出当前流程。
    @objc private func cancelActiveCapture() {
        if countdownHUD != nil {
            countdownHUD?.cancel()
            countdownHUD = nil
            return
        }
        if let pick = windowPickOverlay {
            pick.cancel()   // 经 completionHandler(nil) 清理引用与 windowCaptureInFlight
            return
        }
        if regionSelectionWindow?.isAwaitingSelection == true {
            regionSelectionWindow?.cancelSelection()   // 经回调清 regionSelectionWindow
            return
        }
        annotationWindow?.discardAndClose()
    }

    /// 进入窗口选择模式：覆盖层实时高亮光标下的窗口，单击确认。
    ///
    /// 旧实现是「点菜单 → 等 0.5 秒 → 截当前鼠标下的窗口」—— 用户要在 0.5 秒里
    /// 切到目标窗口，与定时器赛跑；热键路径更别扭：得先悬停好再按键。选择模式
    /// 先**看到**要哪个（高亮跟随 + 滚轮换选），再单击确认，时序 hack 不复存在。
    /// 不需要冻结屏幕：SCK 的 desktopIndependentWindow 抓的是窗口自身内容，
    /// 自家覆盖层进不了图（详见 WindowPickOverlay 文档）。
    private func beginWindowPick() {
        // 若区域选区覆盖层还开着（例如选区途中按了窗口截图热键），先收干净再开窗口选择，
        // 避免两个同 level 的全屏模态覆盖层叠在一起、按一次 Esc 只退一层。
        regionSelectionWindow?.hideOverlays()
        regionSelectionWindow = nil

        let overlay = WindowPickOverlay { [weak self] windowID in
            guard let self else { return }
            self.windowPickOverlay = nil
            // 抓图是异步的：在抓图完成前保持 inFlight，防止抓图途中再次发起截图
            guard let windowID else {
                self.windowCaptureInFlight = false
                return
            }

            Task { @MainActor in
                defer { self.windowCaptureInFlight = false }
                do {
                    let capture = try await ScreenCapture.captureWindow(windowID: windowID)
                    self.recordHistory(capture)
                    self.openAnnotationWindow(with: capture)
                } catch ScreenCaptureError.permissionDenied {
                    // 与旧实现一致：权限被拒要给正确引导，而不是静默没反应
                    self.showPermissionAlert()
                } catch {
                    // 窗口截不动（个别窗口在权限/状态下会抛错）：提示音让用户知道
                    // 操作被响应了，而不是"点了没反应"。
                    NSSound.beep()
                }
            }
        }
        windowPickOverlay = overlay
        overlay.begin()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - 贴图

    @objc private func closeAllPins() {
        PinManager.shared.closeAll()
    }

    /// 「关闭全部贴图」在没有贴图时置灰；「取消当前截图」在没有任何活动流程时置灰。
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeAllPins) {
            return PinManager.shared.hasPins
        }
        if menuItem.action == #selector(cancelActiveCapture) {
            return countdownHUD != nil || windowPickOverlay != nil
                || regionSelectionWindow?.isAwaitingSelection == true || annotationWindow != nil
        }
        return true
    }

    // MARK: - Annotation

    /// 记一笔截图历史。受偏好开关控制（默认开）。
    ///
    /// 开关关掉时**连写盘都不发生** —— 截图常含敏感内容，用户对"我没保存的东西
    /// 却躺在磁盘上"的接受度因人而异，所以开关必须是真的开关，而不是"少显示几条"。
    private func recordHistory(_ capture: CapturedImage) {
        guard Preferences.shared.recordHistory else { return }
        CaptureHistory.shared.record(capture.image, pixelScale: capture.pixelScale,
                                       onFailure: { [weak self] in
            // 写盘失败以前完全静默 —— 用户以为历史都存着，其实一张都没落盘。
            // 提示优先落在标注窗的 HUD 上（那时它通常已经开出来了），拿不到就只剩提示音。
            self?.annotationWindow?.flashHUD("历史记录写入失败")
            NSSound.beep()
        })
    }

    /// 打开标注窗口。
    ///
    /// 逻辑尺寸取捕获方**实测反推**的倍率（`CapturedImage.logicalSize`），
    /// 不再自己读 `backingScaleFactor`：那是"显示侧用屏幕倍率、裁剪侧用反推"的双轨制，
    /// 两者一旦不符（跨屏 / 降级 1x），画布会与选区错位，而这个错位只在真机上才看得见。
    private func openAnnotationWindow(with capture: CapturedImage) {
        // 所有入口统一守住旧会话所有权：有未送出内容先弹 sheet 确认（不会被 level 27 画布盖住），
        // 确认后先关旧窗再开新窗，不直接覆盖引用留下孤儿窗。
        if let existing = annotationWindow {
            existing.confirmDiscardIfNeededAsync { [weak self, weak existing] confirmed in
                guard let self else { return }
                guard confirmed else {
                    // 区域截图若因用户取消而放弃开新窗，也要收掉刚冻结的新覆盖层
                    if capture.anchorRect != nil {
                        self.regionSelectionWindow?.hideOverlays()
                        self.regionSelectionWindow = nil
                    }
                    return
                }
                if let existing, self.annotationWindow === existing {
                    existing.close()
                    self.annotationWindow = nil
                } else if let current = self.annotationWindow, current !== existing {
                    // 确认期间又出现了更新的标注窗 → 本次结果已过时，不抢新会话
                    if capture.anchorRect != nil {
                        self.regionSelectionWindow?.hideOverlays()
                        self.regionSelectionWindow = nil
                    }
                    return
                }
                self.presentNewAnnotationWindow(with: capture)
            }
            return
        }
        presentNewAnnotationWindow(with: capture)
    }

    private func presentNewAnnotationWindow(with capture: CapturedImage) {
        // 本标注窗只拥有「创建它这一刻」的那组区域覆盖层；之后即使引用被新会话替换，
        // 旧窗关闭时也不会误收新会话的冻结背景。
        let owningSelection = capture.anchorRect != nil ? regionSelectionWindow : nil
        let nsImage = NSImage(cgImage: capture.image, size: capture.logicalSize)

        // 把**像素**尺寸显式传下去：导出分辨率必须锚在源截图上，
        // 而不是让 NSImage.lockFocus() 按"当前显示器"猜（1x 屏上会掉一半像素）
        let window = AnnotationWindow(image: nsImage, anchor: capture.anchorRect,
                                      pixelSize: CGSize(width: capture.image.width,
                                                        height: capture.image.height))
        // 标注窗关闭时：AppDelegate 不该再留着它。
        //
        // 少了 `annotationWindow = nil` 这一句，用 X / 「放弃」关掉窗口之后引用还挂着，
        // 于是 ⌘Q 会对着一个**已经消失的窗口**再问一次「放弃这张截图？」——
        // 而那份内容早被用户明确丢弃了，只会让人莫名其妙。
        //
        // 覆盖层的所有权在 regionSelectionWindow 手上，标注窗口只负责通知 ——
        // 这一句只对"区域截图"那条路有意义（窗口截图没有覆盖层）。
        window.onClose = { [weak self, weak window] in
            guard let self else { return }
            if let window, self.annotationWindow === window {
                self.annotationWindow = nil
            }
            if let owningSelection, self.regionSelectionWindow === owningSelection {
                owningSelection.hideOverlays()
                self.regionSelectionWindow = nil
            }
        }

        annotationWindow = window
        window.makeKeyAndOrderFront(nil)
        window.focusCanvas()   // 双保险：确保焦点不在水印输入框，Enter/Esc/P/数字键立即生效
        NSApp.activate(ignoringOtherApps: true)
    }
}
