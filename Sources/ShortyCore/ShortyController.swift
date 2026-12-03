import Foundation

public enum ShortyPermissionPane: Hashable, Sendable {
    case accessibility
}

public final class ShortyController {
    public typealias StatusHandler = (String) -> Void

    public let options: LaunchOptions
    public var statusHandler: StatusHandler?
    public var clipboardMenuHandler: ((ClipboardMenuKind) -> Void)?
    public var textCommandHandler: (() -> Void)?
    public var scratchPadHandler: (() -> Void)?
    public var commandBoxSettingsHandler: ((CommandBoxSettings) -> Void)?
    public var windowSwitcherHandler: ((WindowSwitcherUpdate) -> Void)?
    public var permissionRequestHandler: ((ShortyPermissionPane) -> Void)?
    /// Every copy as it lands, for work that is better started early.
    public var clipboardCaptureHandler: ((ClipboardItem) -> Void)? {
        get { clipboardMonitor.didCapture }
        set { clipboardMonitor.didCapture = newValue }
    }

    public private(set) var loadedShortcuts: [LoadedShortcut] = []
    public private(set) var loadedSnippetGroups: [SnippetGroup] = []
    public private(set) var loadedBindings: HotKeyBindings = .default
    public private(set) var loadedCommandBox: CommandBoxSettings = .default
    public private(set) var loadedClipboardSettings: ClipboardSettings = .default
    /// Why the config last failed to load, cleared by the next good load.
    /// Whatever loaded before keeps running in the meantime.
    public private(set) var configIssue: String?
    private var numpadAliases = NumpadAliasResolver(claimedHotKeys: [])

    private let console: Console
    private let hotKeyCenter: HotKeyCenter
    private let windowActivator: WindowActivator
    private let windowMover: WindowMover
    private let clipboardHistoryStore: ClipboardHistoryStore
    private let clipboardMonitor: ClipboardMonitor
    private let clipboardPaster: ClipboardPaster
    private let windowSwitchingIndex: WindowSwitchingIndex
    private let keepAwake = KeepAwake()
    private lazy var windowSwitcherEventTap = WindowSwitcherEventTap { [weak self] event in
        self?.handleWindowSwitcherEvent(event)
    }
    private var configWatcher: ConfigWatcher?
    private var pendingWindowSwitcherDirections: [WindowSwitcherDirection] = []
    private var activeWindowSwitcherMode: WindowSwitcherMode?
    private var activeWindowSwitcherWindows: [SwitchableWindow] = []
    private var activeWindowSwitcherSelection: WindowSwitcherSessionState?
    private var requestedPermissionPanes: Set<ShortyPermissionPane> = []
    private var didCompleteStart = false

    public init(
        options: LaunchOptions,
        console: Console = Console(),
        clipboardHistoryStore: ClipboardHistoryStore = ClipboardHistoryStore()
    ) throws {
        self.options = options
        self.console = console
        self.windowActivator = WindowActivator(console: console)
        self.windowMover = WindowMover(console: console)
        self.clipboardHistoryStore = clipboardHistoryStore
        let clipboardMonitor = ClipboardMonitor(store: clipboardHistoryStore)
        self.clipboardMonitor = clipboardMonitor
        self.clipboardPaster = ClipboardPaster(monitor: clipboardMonitor)
        self.windowSwitchingIndex = WindowSwitchingIndex()
        self.hotKeyCenter = try HotKeyCenter { [windowActivator] shortcut in
            let result = windowActivator.activate(shortcut)
            if !result.succeeded {
                console.error(result.message)
            }
        }
    }

    public func start() {
        console.info("Starting Shorty with config \(options.configURL.path).")

        if !WindowActivator.requestAccessibilityIfNeeded() {
            publishStatus("Accessibility permission required")
            requestPermissionPane(.accessibility)
        }

        reloadConfig(reason: "startup")
        startClipboardCapture()
        startWindowSwitching()
        registerBuiltInHotKeys()
        didCompleteStart = true
        startWatchingConfig()
    }

    public func stop() {
        keepAwake.stop()
        configWatcher?.stop()
        clipboardMonitor.stop()
        windowSwitchingIndex.stop()
        windowSwitcherEventTap.stop()
        hotKeyCenter.unregisterAll()
    }

    public func reloadConfig(reason: String) {
        do {
            let configuration = try ConfigurationLoader.load(from: options.configURL)
            try hotKeyCenter.replace(with: configuration.shortcuts)
            windowActivator.resetCache()
            windowSwitchingIndex.replaceShortcuts(configuration.shortcuts)
            loadedShortcuts = configuration.shortcuts
            loadedSnippetGroups = configuration.snippetGroups

            let previousBindings = loadedBindings
            loadedBindings = configuration.bindings
            numpadAliases = configuration.numpadAliases
            loadedCommandBox = configuration.commandBox
            loadedClipboardSettings = configuration.clipboard
            clipboardHistoryStore.setRetention(
                maxDays: configuration.clipboard.historyDays,
                maxBytes: configuration.clipboard.historyMaxBytes,
                maxItems: configuration.clipboard.historyLimit
            )
            clipboardHistoryStore.setReadsPictures(configuration.clipboard.readsPictures)
            clipboardHistoryStore.readPicturesAlreadyStored()
            commandBoxSettingsHandler?(loadedCommandBox)
            if didCompleteStart, loadedBindings != previousBindings {
                applyBindings(changedFrom: previousBindings)
            }

            let snippetCount = configuration.snippetGroups.reduce(0) { $0 + $1.snippets.count }
            let summary = "Loaded \(configuration.shortcuts.count) shortcut(s) and \(snippetCount) snippet(s)."
            console.info("\(summary) From \(options.configURL.path). Reason: \(reason).")
            configIssue = nil
            publishStatus(summary)
        } catch {
            let snippetCount = loadedSnippetGroups.reduce(0) { $0 + $1.snippets.count }
            let fallback = loadedShortcuts.isEmpty && snippetCount == 0
                ? "No shortcuts or snippets active."
                : "Keeping \(loadedShortcuts.count) previous shortcut(s) and \(snippetCount) previous snippet(s)."
            console.error("Config reload failed: \(error). \(fallback)")
            // The error is published on its own; the status says what is
            // still running, so the two are not shown twice over.
            configIssue = "\(error)"
            publishStatus(fallback)
        }
    }

    public func shortcutSummaries() -> [String] {
        loadedShortcuts.map { shortcut in
            "\(shortcut.hotKey.normalizedValue) -> \(shortcut.id)"
        }
    }

    public func currentWindows() -> [WindowDescriptor] {
        windowActivator.listWindows()
    }

    public func clipboardItemCount() -> Int {
        clipboardHistoryStore.count()
    }

    public func searchClipboardHistory(
        query: String,
        cursor: ClipboardHistoryCursor? = nil,
        limit: Int = ClipboardConstants.pageSize
    ) -> ClipboardHistoryPage {
        clipboardHistoryStore.search(query: query, cursor: cursor, limit: limit)
    }

    public func makeClipboardSearchHandler() -> @Sendable (String, ClipboardHistoryCursor?, Int) -> ClipboardHistoryPage {
        clipboardHistoryStore.makeSearchHandler()
    }

    public func currentSnippetGroups() -> [SnippetGroup] {
        loadedSnippetGroups
    }

    public func pasteClipboardItem(_ item: ClipboardItem) {
        console.info("Pasting clipboard history item with rich representations.")
        let hydrated = clipboardHistoryStore.item(id: item.id) ?? item
        clipboardHistoryStore.add(hydrated)
        clipboardPaster.paste(hydrated)
    }

    /// A picture goes down as the text read out of it, recorded as a new
    /// text entry since that is what ends up on the pasteboard.
    public func pasteClipboardItemAsPlainText(_ item: ClipboardItem) {
        let hydrated = clipboardHistoryStore.item(id: item.id) ?? item
        if hydrated.plainText.isEmpty, let ocrText = hydrated.ocrText, !ocrText.isEmpty {
            console.info("Pasting the text recognised in a clipboard image.")
            clipboardHistoryStore.addPlainText(ocrText)
            clipboardPaster.pasteText(ocrText)
            return
        }

        console.info("Pasting clipboard history item as plain text.")
        clipboardHistoryStore.add(hydrated)
        clipboardPaster.pasteText(hydrated.plainText)
    }

    public func pasteClipboardItemByJoiningTrimmedNonEmptyLines(_ item: ClipboardItem) {
        console.info("Pasting clipboard history item with trimmed lines joined.")
        let text = clipboardHistoryStore.addJoinedTrimmedNonEmptyLines(from: item)
        clipboardPaster.pasteText(text)
    }

    @discardableResult
    public func deleteClipboardItem(_ item: ClipboardItem) -> Bool {
        console.info("Removing clipboard history item.")
        return clipboardHistoryStore.remove(id: item.id)
    }

    @discardableResult
    public func setClipboardItemPinned(_ pinned: Bool, item: ClipboardItem) -> Date? {
        console.info(pinned ? "Pinning clipboard history item." : "Unpinning clipboard history item.")
        return clipboardHistoryStore.setPinned(pinned, id: item.id)
    }

    public var isKeepAwakeActive: Bool {
        keepAwake.isActive
    }

    public func setKeepAwake(_ active: Bool) {
        keepAwake.set(active)
        let message = active ? "Keeping the Mac awake." : "Letting the Mac sleep again."
        console.info(message)
        publishStatus(message)
    }

    public func copyClipboardItem(_ item: ClipboardItem) {
        console.info("Copying clipboard history item without pasting.")
        let hydrated = clipboardHistoryStore.item(id: item.id) ?? item
        clipboardHistoryStore.add(hydrated)
        clipboardPaster.copyToPasteboard(hydrated)
    }

    public func copySnippet(_ snippet: Snippet) {
        console.info("Copying snippet without pasting.")
        clipboardHistoryStore.addPlainText(snippet.content)
        clipboardPaster.copyTextToPasteboard(snippet.content)
    }

    public func pasteSnippet(_ snippet: Snippet) {
        clipboardHistoryStore.addPlainText(snippet.content)
        clipboardPaster.pasteText(snippet.content)
    }

    private func registerBuiltInHotKeys() {
        var actions: [HotKeyAction] = []

        func append(_ hotKey: KeyCombo?, handler: @escaping () -> Void) {
            guard let hotKey else {
                return
            }

            actions.append(HotKeyAction(hotKey: hotKey, handler: handler))

            if let alias = numpadAliases.alias(for: hotKey) {
                actions.append(HotKeyAction(hotKey: alias, isOptional: true, handler: handler))
            }
        }

        append(loadedBindings.clipboardMenu) { [weak self] in
            self?.console.info("Hotkey for clipboard menu triggered.")
            self?.clipboardMenuHandler?(.combined)
        }

        append(loadedBindings.snippetsMenu) { [weak self] in
            self?.console.info("Hotkey for snippets menu triggered.")
            self?.clipboardMenuHandler?(.snippets)
        }

        append(loadedBindings.commandBox) { [weak self] in
            self?.console.info("Hotkey for command box triggered.")
            self?.textCommandHandler?()
        }

        append(loadedBindings.scratchPad) { [weak self] in
            self?.console.info("Hotkey for scratch pad triggered.")
            self?.scratchPadHandler?()
        }

        let moveBindings: [(KeyCombo?, WindowMoveCommand)] = [
            (loadedBindings.moveWindowLeftHalf, .cycleHalf(.left)),
            (loadedBindings.moveWindowRightHalf, .cycleHalf(.right)),
            (loadedBindings.maximizeWindow, .maximize),
            (loadedBindings.almostMaximizeWindow, .almostMaximize),
            (loadedBindings.moveWindowToLeftMonitor, .moveToMonitor(.left)),
            (loadedBindings.moveWindowToRightMonitor, .moveToMonitor(.right)),
        ]

        for (hotKey, command) in moveBindings {
            guard let hotKey else {
                continue
            }

            append(hotKey) { [weak self] in
                self?.moveFocusedWindow(command, hotKey: hotKey.normalizedValue)
            }
        }

        do {
            try hotKeyCenter.replaceActions(with: actions)
            console.info("Registered built-in hotkeys: \(builtInHotKeySummary()).")
        } catch {
            let message = "Built-in hotkey registration failed: \(error)"
            console.error(message)
            publishStatus(message)
        }
    }

    private func startClipboardCapture() {
        guard loadedBindings.clipboardCaptureEnabled else {
            console.info("No clipboard hotkey bound. Clipboard history stays off.")
            return
        }

        clipboardMonitor.start()
    }

    private func startWindowSwitching() {
        guard loadedBindings.windowSwitcherEnabled else {
            console.info("No window switcher hotkey bound. Its keys stay with macOS.")
            return
        }

        cancelWindowSwitcher()
        windowSwitchingIndex.didRefresh = { [weak self] in
            guard let self, let mode = self.activeWindowSwitcherMode,
                  let direction = self.pendingWindowSwitcherDirections.first else {
                return
            }
            self.startWindowSwitcher(mode: mode, initialDirection: direction, refresh: false)
        }
        windowSwitchingIndex.start()
        startWindowSwitcherEventTap()
    }

    private func stopWindowSwitching() {
        cancelWindowSwitcher()
        windowSwitcherEventTap.stop()
        windowSwitchingIndex.stop()
    }

    private func applyBindings(changedFrom previous: HotKeyBindings) {
        registerBuiltInHotKeys()

        if previous.clipboardCaptureEnabled != loadedBindings.clipboardCaptureEnabled {
            if loadedBindings.clipboardCaptureEnabled {
                startClipboardCapture()
            } else {
                clipboardMonitor.stop()
                console.info("No clipboard hotkey bound. Clipboard history stays off.")
            }
        }

        if loadedBindings.windowSwitcherEnabled {
            startWindowSwitching()
        } else if previous.windowSwitcherEnabled {
            stopWindowSwitching()
            console.info("No window switcher hotkey bound. Its keys stay with macOS.")
        }
    }

    private func startWindowSwitcherEventTap() {
        windowSwitcherEventTap.allWindowsHotKey = loadedBindings.switcherAllWindows
        windowSwitcherEventTap.currentApplicationHotKey = loadedBindings.switcherCurrentApp

        guard windowSwitcherEventTap.start() else {
            let message = "Window switcher unavailable. Allow Accessibility for Shorty, then restart."
            console.error(message)
            publishStatus(message)
            requestPermissionPane(.accessibility)
            return
        }

        console.info("Window switcher event tap installed.")
    }

    private func handleWindowSwitcherEvent(_ event: WindowSwitcherEvent) {
        switch event {
        case .advanceAllWindows:
            advanceWindowSwitcher(mode: .allWindows, direction: .forward)
        case .advanceCurrentApplication:
            advanceWindowSwitcher(mode: .currentApplication, direction: .forward)
        case .reverseActiveWindowSwitcher:
            advanceWindowSwitcher(mode: activeWindowSwitcherMode ?? .allWindows, direction: .reverse)
        case .reverseCurrentApplication:
            advanceWindowSwitcher(mode: .currentApplication, direction: .reverse)
        case .commandReleased:
            commitWindowSwitcher()
        case .cancel:
            cancelWindowSwitcher()
        }
    }

    /// Window moves from somewhere other than a hotkey, such as the command box.
    /// Logged so a command that appears to do nothing can be told apart from
    /// one that never ran.
    public func noteCommandBoxAction(_ description: String) {
        console.info("Command box ran \(description).")
    }

    public func performWindowMove(_ command: WindowMoveCommand) {
        moveFocusedWindow(command, hotKey: "command box")
    }

    private func moveFocusedWindow(_ command: WindowMoveCommand, hotKey: String) {
        console.info("Hotkey `\(hotKey)` triggered window move action.")
        let result = windowMover.moveFocusedWindow(command)
        publishStatus(result.message)
    }

    private func advanceWindowSwitcher(mode: WindowSwitcherMode, direction: WindowSwitcherDirection) {
        if activeWindowSwitcherMode != mode {
            pendingWindowSwitcherDirections = [direction]
            startWindowSwitcher(mode: mode, initialDirection: direction)
            return
        }

        guard let selection = activeWindowSwitcherSelection else {
            pendingWindowSwitcherDirections.append(direction)
            return
        }

        selection.advance(direction)
        publishWindowSwitcherUpdate(.update)
    }

    private func startWindowSwitcher(
        mode: WindowSwitcherMode,
        initialDirection: WindowSwitcherDirection,
        refresh: Bool = true
    ) {
        let windows: [SwitchableWindow]
        activeWindowSwitcherMode = mode

        switch mode {
        case .allWindows:
            windows = windowSwitchingIndex.allWindowsInMRUOrder(refresh: refresh)
        case .currentApplication:
            windows = windowSwitchingIndex.windowsForFrontmostApplicationInMRUOrder(refresh: refresh)
        }

        guard !windows.isEmpty else {
            activeWindowSwitcherWindows = []
            activeWindowSwitcherSelection = nil
            windowSwitcherHandler?(.hide)
            return
        }

        activeWindowSwitcherWindows = windows
        activeWindowSwitcherSelection = WindowSwitcherSessionState(
            candidateCount: windows.count,
            initialDirection: initialDirection
        )
        for direction in pendingWindowSwitcherDirections.dropFirst() {
            activeWindowSwitcherSelection?.advance(direction)
        }
        pendingWindowSwitcherDirections.removeAll()
        publishWindowSwitcherUpdate(.show)
    }

    private func commitWindowSwitcher() {
        let start = DispatchTime.now().uptimeNanoseconds
        let selectedWindow = currentWindowSwitcherSnapshot()?.selectedWindow
        cancelWindowSwitcher()
        WindowSwitcherMetrics.record("modifier release to panel hide", since: start)
        guard let selectedWindow else {
            return
        }

        windowSwitchingIndex.markFocused(selectedWindow)
        windowActivator.activateFromSwitcher(selectedWindow)
    }

    private func cancelWindowSwitcher() {
        resetWindowSwitcher()
        windowSwitcherHandler?(.hide)
    }

    private enum WindowSwitcherPublishKind {
        case show
        case update
    }

    private func publishWindowSwitcherUpdate(_ kind: WindowSwitcherPublishKind) {
        guard let snapshot = currentWindowSwitcherSnapshot() else {
            return
        }

        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            WindowSwitcherMetrics.record("panel \(kind)", since: start, details: "windows=\(snapshot.windows.count)")
        }
        switch kind {
        case .show:
            windowSwitcherHandler?(.show(snapshot))
        case .update:
            windowSwitcherHandler?(.update(snapshot))
        }
    }

    private func currentWindowSwitcherSnapshot() -> WindowSwitcherSnapshot? {
        guard let mode = activeWindowSwitcherMode, let selection = activeWindowSwitcherSelection else {
            return nil
        }

        return WindowSwitcherSnapshot(
            windows: activeWindowSwitcherWindows,
            selectedIndex: selection.selectedIndex,
            mode: mode
        )
    }

    private func resetWindowSwitcher() {
        pendingWindowSwitcherDirections.removeAll()
        activeWindowSwitcherMode = nil
        activeWindowSwitcherWindows = []
        activeWindowSwitcherSelection = nil
    }

    private func startWatchingConfig() {
        configWatcher?.stop()
        configWatcher = ConfigWatcher(url: options.configURL) { [weak self] in
            self?.reloadConfig(reason: "config file changed")
        }
        configWatcher?.start()
    }

    private func publishStatus(_ message: String) {
        statusHandler?(message)
    }

    private func requestPermissionPane(_ pane: ShortyPermissionPane) {
        guard requestedPermissionPanes.insert(pane).inserted else {
            return
        }

        permissionRequestHandler?(pane)
    }

    private func builtInHotKeySummary() -> String {
        let bound = loadedBindings.boundActions
        guard !bound.isEmpty else {
            return "none"
        }

        return bound
            .map { action in
                guard let alias = numpadAliases.alias(for: action.hotKey) else {
                    return "\(action.hotKey.normalizedValue) (\(action.name))"
                }

                return "\(action.hotKey.normalizedValue) or \(alias.normalizedValue) (\(action.name))"
            }
            .joined(separator: ", ")
    }
}
