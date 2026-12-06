import AppKit
@preconcurrency import ApplicationServices
import Carbon
import Foundation

public enum WindowSwitcherMode: Sendable {
    case allWindows
    case currentApplication
}

public enum WindowSwitcherEvent: Sendable {
    case advanceAllWindows
    case advanceCurrentApplication
    case reverseActiveWindowSwitcher
    case reverseCurrentApplication
    case commandReleased
    case cancel
}

public enum WindowSwitcherDirection: Sendable {
    case forward
    case reverse
}

public enum WindowSwitcherUpdate {
    case show(WindowSwitcherSnapshot)
    case update(WindowSwitcherSnapshot)
    case hide
}

public struct WindowSwitcherSnapshot {
    public let windows: [SwitchableWindow]
    public let selectedIndex: Int
    public let mode: WindowSwitcherMode

    public var selectedWindow: SwitchableWindow? {
        guard windows.indices.contains(selectedIndex) else {
            return nil
        }

        return windows[selectedIndex]
    }
}

public final class SwitchableWindow: @unchecked Sendable {
    public let id: String
    public let pid: pid_t
    public let bundleID: String?
    public let appName: String
    public let executablePath: String?
    public let title: String
    public let document: String?
    public let url: String?
    public let identifier: String?
    public let shortcutName: String?
    public let axWindow: AXUIElement

    init(
        id: String,
        pid: pid_t,
        bundleID: String?,
        appName: String,
        executablePath: String?,
        title: String,
        document: String?,
        url: String?,
        identifier: String?,
        shortcutName: String?,
        axWindow: AXUIElement
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.executablePath = executablePath
        self.title = title
        self.document = document
        self.url = url
        self.identifier = identifier
        self.shortcutName = shortcutName
        self.axWindow = axWindow
    }
}

private struct WindowShortcutMetadata: Sendable {
    let document: String?
    let url: String?
    let identifier: String?
}

private struct WindowMetadataRefreshRequest: @unchecked Sendable {
    let id: String
    let window: AXUIElement
}

private struct IndexedApplication: Sendable {
    let pid: pid_t
    let bundleID: String?
    let name: String
    let executablePath: String?
}

private struct IndexedWindow: @unchecked Sendable {
    let element: AXUIElement
    let title: String?
}

private struct ApplicationWindows: Sendable {
    let app: IndexedApplication
    // A failed AX request leaves the last known windows usable.
    let windows: [IndexedWindow]?
}

private struct SwitchableWindowRecord {
    let id: String
    let pid: pid_t
    let bundleID: String?
    let appName: String
    let executablePath: String?
    let title: String
    let document: String?
    let url: String?
    let identifier: String?
    let axWindow: AXUIElement

    var shortcutCandidate: WindowShortcutCandidate {
        WindowShortcutCandidate(
            id: id,
            bundleID: bundleID,
            appName: appName,
            executablePath: executablePath,
            title: title,
            document: document,
            url: url,
            identifier: identifier
        )
    }
}

public final class WindowSwitchingIndex: @unchecked Sendable {
    private static let shortcutMetadataRefreshInterval: TimeInterval = 300

    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var cachedWindows: [SwitchableWindow] = []
    private var mruWindowIDs: [String] = []
    private var loadedShortcuts: [LoadedShortcut] = []
    private var exactMetadataByWindowID: [String: WindowShortcutMetadata] = [:]
    private var metadataRevision: UInt64 = 0
    private var lastShortcutMetadataRefresh = Date.distantPast
    private var isRefreshingShortcutMetadata = false
    private let refreshQueue = DispatchQueue(label: "dev.shorty.switcher.index", qos: .userInitiated)
    private var generation: UInt64 = 0
    private var focusRevision: UInt64 = 0
    private var isRefreshing = false
    private var needsRefresh = false
    private var nextWindowID: UInt64 = 1
    /// Window news arrives rather than being asked for; see `WindowObservers`.
    private var observers: WindowObservers?
    /// Coalesces a burst: opening a document can report a created window, a
    /// focus change and a destroyed element in the same breath.
    private var pendingRefresh: DispatchWorkItem?

    var didRefresh: (() -> Void)?

    public init() {}

    public func start() {
        stop()
        refreshInBackground()

        // The observers and their callbacks live on the main run loop, which
        // is where the index is driven from.
        MainActor.assumeIsolated {
            let observers = WindowObservers { [weak self] in
                self?.scheduleRefresh()
            }
            observers.start()
            self.observers = observers
        }
    }

    public func stop() {
        generation &+= 1
        needsRefresh = false
        isRefreshing = false
        pendingRefresh?.cancel()
        pendingRefresh = nil

        MainActor.assumeIsolated {
            observers?.stop()
            observers = nil
        }
        metadataRevision &+= 1
        isRefreshingShortcutMetadata = false
        lastShortcutMetadataRefresh = .distantPast
    }

    /// Accessibility reports a change the instant it happens, which is often
    /// before the app has finished making it: a window being created is
    /// announced before it has a title. A beat later everything has settled.
    private func scheduleRefresh() {
        guard pendingRefresh == nil else {
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }

            pendingRefresh = nil
            refreshInBackground()
        }

        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.refreshDelay, execute: work)
    }

    private static let refreshDelay: TimeInterval = 0.05

    public func replaceShortcuts(_ shortcuts: [LoadedShortcut]) {
        metadataRevision &+= 1
        isRefreshingShortcutMetadata = false
        loadedShortcuts = shortcuts
        lastShortcutMetadataRefresh = Date.distantPast
        relabelCachedWindows()
    }

    public func allWindowsInMRUOrder(refresh: Bool = true) -> [SwitchableWindow] {
        if refresh {
            scheduleRefresh()
        }
        var windows = ordered(cachedWindows)
        if let pid = frontmostApplicationPID(),
           let first = windows.firstIndex(where: { $0.pid == pid }), first > 0 {
            let frontmost = windows.remove(at: first)
            windows.insert(frontmost, at: 0)
        }
        return windows
    }

    public func windowsForFrontmostApplicationInMRUOrder(refresh: Bool = true) -> [SwitchableWindow] {
        if refresh {
            scheduleRefresh()
        }

        guard let pid = frontmostApplicationPID() else {
            return []
        }

        return ordered(cachedWindows.filter { $0.pid == pid })
    }

    public func frontmostApplicationPID() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        guard app.processIdentifier != ownPID, !app.isTerminated, app.activationPolicy != .prohibited else {
            return nil
        }

        return app.processIdentifier
    }

    public func markFocused(_ window: SwitchableWindow) {
        focusRevision &+= 1
        promote(windowID: window.id)
    }

    private func refreshInBackground() {
        guard !isRefreshing else {
            needsRefresh = true
            return
        }

        isRefreshing = true
        let generation = generation
        let focusRevision = focusRevision
        let frontmostPID = frontmostApplicationPID()
        let ownPID = ownPID
        refreshQueue.async { [weak self] in
            let start = DispatchTime.now().uptimeNanoseconds
            let applications = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.activationPolicy != .prohibited && $0.processIdentifier != ownPID
            }
            let focused = frontmostPID.flatMap(Self.readFocusedWindow)
            let snapshot = applications.map(Self.readWindows)
            WindowSwitcherMetrics.record("index AX refresh", since: start, details: "apps=\(applications.count)")

            DispatchQueue.main.async {
                guard let self, self.generation == generation else {
                    return
                }

                self.apply(snapshot)
                if self.focusRevision == focusRevision, frontmostPID == self.frontmostApplicationPID(),
                   let focused, let match = self.cachedWindows.first(where: { CFEqual($0.axWindow, focused.element) })
                    ?? self.cachedWindows.first(where: { $0.pid == frontmostPID && $0.title == focused.title }) {
                    self.promote(windowID: match.id)
                }

                self.isRefreshing = false
                self.didRefresh?()
                self.scheduleShortcutMetadataRefreshIfNeeded()
                if self.needsRefresh {
                    self.needsRefresh = false
                    self.scheduleRefresh()
                }
            }
        }
    }

    private static func readFocusedWindow(pid: pid_t) -> IndexedWindow? {
        let start = DispatchTime.now().uptimeNanoseconds
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.15)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value)
        defer {
            WindowSwitcherMetrics.record("focused window AX", since: start, details: "pid=\(pid) status=\(status.rawValue)")
        }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.15)
        return IndexedWindow(element: window, title: textAttribute(kAXTitleAttribute as CFString, on: window))
    }

    private static func readWindows(for app: NSRunningApplication) -> ApplicationWindows {
        let application = IndexedApplication(
            pid: app.processIdentifier,
            bundleID: app.bundleIdentifier,
            name: app.localizedName ?? "<unknown>",
            executablePath: app.executableURL?.path
        )
        let start = DispatchTime.now().uptimeNanoseconds
        let element = AXUIElementCreateApplication(application.pid)
        AXUIElementSetMessagingTimeout(element, 0.15)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
        var windows: [IndexedWindow]?
        var titleTimedOut = false
        defer {
            WindowSwitcherMetrics.record(
                "app window AX scan", since: start,
                details: "app=\(application.bundleID ?? application.name) pid=\(application.pid) windows=\(windows?.count ?? 0) status=\(status.rawValue) titleTimedOut=\(titleTimedOut)"
            )
        }
        if status == .attributeUnsupported || status == .noValue {
            windows = []
            return ApplicationWindows(app: application, windows: windows)
        }
        guard status == .success, let elements = value as? [AXUIElement] else {
            return ApplicationWindows(app: application, windows: nil)
        }

        windows = elements.map { window in
            AXUIElementSetMessagingTimeout(window, 0.15)
            var value: CFTypeRef?
            if !titleTimedOut {
                titleTimedOut = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .cannotComplete
            }
            return IndexedWindow(element: window, title: value as? String)
        }
        return ApplicationWindows(app: application, windows: windows)
    }

    private func apply(_ snapshot: [ApplicationWindows]) {
        let start = DispatchTime.now().uptimeNanoseconds
        var records: [SwitchableWindowRecord] = []
        let previousByPID = Dictionary(grouping: cachedWindows, by: \.pid)
        for entry in snapshot {
            let app = entry.app
            let previous = previousByPID[app.pid, default: []]
            let windows = entry.windows ?? previous.map { IndexedWindow(element: $0.axWindow, title: $0.title) }
            var previousByElement: [AXUIElement: SwitchableWindow] = [:]
            for window in previous {
                previousByElement[window.axWindow] = window
            }
            for window in windows {
                let previousWindow = previousByElement.removeValue(forKey: window.element)
                let title = window.title ?? previousWindow?.title ?? ""
                guard app.bundleID != "com.apple.finder" || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }

                let id: String
                if let previousWindow {
                    id = previousWindow.id
                } else {
                    id = "window:\(app.pid):\(nextWindowID)"
                    nextWindowID += 1
                }
                let metadata = exactMetadataByWindowID[id]
                records.append(SwitchableWindowRecord(
                    id: id,
                    pid: app.pid,
                    bundleID: app.bundleID,
                    appName: app.name,
                    executablePath: app.executablePath,
                    title: title,
                    document: metadata?.document,
                    url: metadata?.url,
                    identifier: metadata?.identifier,
                    axWindow: window.element
                ))
            }
        }

        let labels = WindowShortcutLabelMatcher.shortcutNames(for: records.map(\.shortcutCandidate), shortcuts: loadedShortcuts)
        cachedWindows = records.map { makeSwitchableWindow(from: $0, shortcutName: labels[$0.id]) }
        let liveIDs = Set(cachedWindows.map(\.id))
        mruWindowIDs.removeAll { !liveIDs.contains($0) }
        exactMetadataByWindowID = exactMetadataByWindowID.filter { liveIDs.contains($0.key) }
        let knownIDs = Set(mruWindowIDs)
        mruWindowIDs.append(contentsOf: cachedWindows.lazy.map(\.id).filter { !knownIDs.contains($0) })
        WindowSwitcherMetrics.record("publish window index", since: start, details: "windows=\(cachedWindows.count)")
    }

    private func promote(windowID: String) {
        mruWindowIDs.removeAll { $0 == windowID }
        mruWindowIDs.insert(windowID, at: 0)
    }

    private func ordered(_ windows: [SwitchableWindow]) -> [SwitchableWindow] {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        var orderedWindows: [SwitchableWindow] = []
        var seenIDs = Set<String>()

        for id in mruWindowIDs {
            guard let window = byID[id], seenIDs.insert(id).inserted else {
                continue
            }

            orderedWindows.append(window)
        }

        for window in windows where seenIDs.insert(window.id).inserted {
            orderedWindows.append(window)
        }

        return orderedWindows
    }

    private func relabelCachedWindows() {
        guard !cachedWindows.isEmpty else {
            return
        }

        let candidates = cachedWindows.map { window in
            WindowShortcutCandidate(
                id: window.id,
                bundleID: window.bundleID,
                appName: window.appName,
                executablePath: window.executablePath,
                title: window.title,
                document: window.document,
                url: window.url,
                identifier: window.identifier
            )
        }
        let labels = WindowShortcutLabelMatcher.shortcutNames(for: candidates, shortcuts: loadedShortcuts)

        cachedWindows = cachedWindows.map { window in
            SwitchableWindow(
                id: window.id,
                pid: window.pid,
                bundleID: window.bundleID,
                appName: window.appName,
                executablePath: window.executablePath,
                title: window.title,
                document: window.document,
                url: window.url,
                identifier: window.identifier,
                shortcutName: labels[window.id],
                axWindow: window.axWindow
            )
        }
    }

    private func makeSwitchableWindow(from record: SwitchableWindowRecord, shortcutName: String?) -> SwitchableWindow {
        SwitchableWindow(
            id: record.id,
            pid: record.pid,
            bundleID: record.bundleID,
            appName: record.appName,
            executablePath: record.executablePath,
            title: record.title,
            document: record.document,
            url: record.url,
            identifier: record.identifier,
            shortcutName: shortcutName,
            axWindow: record.axWindow
        )
    }

    private func scheduleShortcutMetadataRefreshIfNeeded() {
        guard WindowShortcutLabelMatcher.needsExactMetadata(for: loadedShortcuts) else {
            return
        }

        guard !isRefreshingShortcutMetadata else {
            return
        }

        guard Date().timeIntervalSince(lastShortcutMetadataRefresh) >= Self.shortcutMetadataRefreshInterval else {
            return
        }

        let requests = cachedWindows.map { window in
            WindowMetadataRefreshRequest(id: window.id, window: window.axWindow)
        }
        guard !requests.isEmpty else {
            return
        }

        let needsDocument = loadedShortcuts.contains { $0.matcher.documentRegex != nil }
        let needsURL = loadedShortcuts.contains { $0.matcher.urlRegex != nil }
        let needsIdentifier = loadedShortcuts.contains { $0.matcher.identifierRegex != nil }

        let revision = metadataRevision
        isRefreshingShortcutMetadata = true
        lastShortcutMetadataRefresh = Date()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let metadata = Self.fetchShortcutMetadata(
                requests: requests,
                needsDocument: needsDocument,
                needsURL: needsURL,
                needsIdentifier: needsIdentifier
            )

            DispatchQueue.main.async {
                guard let self, self.metadataRevision == revision else {
                    return
                }
                self.finishShortcutMetadataRefresh(metadata)
            }
        }
    }

    private static func fetchShortcutMetadata(
        requests: [WindowMetadataRefreshRequest],
        needsDocument: Bool,
        needsURL: Bool,
        needsIdentifier: Bool
    ) -> [String: WindowShortcutMetadata] {
        var metadataByWindowID: [String: WindowShortcutMetadata] = [:]

        for request in requests {
            metadataByWindowID[request.id] = WindowShortcutMetadata(
                document: needsDocument ? textAttribute(kAXDocumentAttribute as CFString, on: request.window) : nil,
                url: needsURL ? textAttribute(kAXURLAttribute as CFString, on: request.window) : nil,
                identifier: needsIdentifier ? textAttribute(kAXIdentifierAttribute as CFString, on: request.window) : nil
            )
        }

        return metadataByWindowID
    }

    private func finishShortcutMetadataRefresh(_ metadata: [String: WindowShortcutMetadata]) {
        isRefreshingShortcutMetadata = false

        let liveIDs = Set(cachedWindows.map(\.id))
        for (id, windowMetadata) in metadata where liveIDs.contains(id) {
            exactMetadataByWindowID[id] = windowMetadata
        }

        relabelCachedWindows()
    }

    private static func textAttribute(_ attribute: CFString, on element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)

        guard status == .success, let value else {
            return nil
        }

        if let string = value as? String {
            return string
        }

        if let url = value as? URL {
            return url.absoluteString
        }

        return nil
    }


}

public final class WindowSwitcherSessionState {
    public private(set) var selectedIndex: Int
    public let candidateCount: Int

    public init(candidateCount: Int, initialDirection: WindowSwitcherDirection = .forward) {
        self.candidateCount = candidateCount

        if candidateCount <= 1 {
            self.selectedIndex = 0
        } else {
            self.selectedIndex = initialDirection == .forward ? 1 : candidateCount - 1
        }
    }

    public func advance(_ direction: WindowSwitcherDirection = .forward) {
        guard candidateCount > 0 else {
            selectedIndex = 0
            return
        }

        switch direction {
        case .forward:
            selectedIndex = (selectedIndex + 1) % candidateCount
        case .reverse:
            selectedIndex = (selectedIndex + candidateCount - 1) % candidateCount
        }
    }
}

public final class WindowSwitcherEventTap {
    public typealias Handler = (WindowSwitcherEvent) -> Void

    /// Configured switcher keys. The tap only claims what is bound.
    public var allWindowsHotKey: KeyCombo?
    public var currentApplicationHotKey: KeyCombo?

    private let handler: Handler
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isSwitching = false
    private var generation: UInt64 = 0
    /// Modifiers of the key that opened the switcher; releasing them commits.
    private var holdFlags: CGEventFlags = []

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() -> Bool {
        stop()

        let mask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.tapDisabledByTimeout.rawValue) |
            (1 << CGEventType.tapDisabledByUserInput.rawValue)

        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: Self.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)

        self.eventTap = eventTap
        self.runLoopSource = runLoopSource
        return true
    }

    public func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }

        generation &+= 1
        runLoopSource = nil
        eventTap = nil
        isSwitching = false
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }

        let eventTap = Unmanaged<WindowSwitcherEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        return eventTap.handle(type: type, event: event)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if isSwitching {
                isSwitching = false
                enqueue(.cancel, event: event)
            }
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }

            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            if isSwitching, !holdFlags.isEmpty, !event.flags.contains(holdFlags) {
                isSwitching = false
                enqueue(.commandReleased, event: event)
                return nil
            }

            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        if isSwitching && keyCode == UInt32(kVK_Escape) {
            isSwitching = false
            enqueue(.cancel, event: event)
            return nil
        }

        if let hotKey = allWindowsHotKey, matches(hotKey, keyCode: keyCode, flags: flags) {
            startSwitching(with: hotKey)
            enqueue(reverseRequested(hotKey, flags: flags) ? .reverseActiveWindowSwitcher : .advanceAllWindows, event: event)
            return nil
        }

        if let hotKey = currentApplicationHotKey, matches(hotKey, keyCode: keyCode, flags: flags) {
            startSwitching(with: hotKey)
            enqueue(reverseRequested(hotKey, flags: flags) ? .reverseCurrentApplication : .advanceCurrentApplication, event: event)
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func enqueue(_ switcherEvent: WindowSwitcherEvent, event: CGEvent) {
        let generation = generation
        let timestamp = event.timestamp
        DispatchQueue.main.async(execute: DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation else {
                return
            }

            if timestamp > 0, timestamp <= DispatchTime.now().uptimeNanoseconds {
                WindowSwitcherMetrics.record("input delivery", since: timestamp, details: "event=\(switcherEvent)")
            }
            self.handler(switcherEvent)
        })
    }

    private func startSwitching(with hotKey: KeyCombo) {
        isSwitching = true
        holdFlags = hotKey.cgEventFlags
    }

    /// Shift reverses the cycle, unless the binding itself uses shift.
    private func reverseRequested(_ hotKey: KeyCombo, flags: CGEventFlags) -> Bool {
        !hotKey.cgEventFlags.contains(.maskShift) && flags.contains(.maskShift)
    }

    private func matches(_ hotKey: KeyCombo, keyCode: UInt32, flags: CGEventFlags) -> Bool {
        guard keyCode == hotKey.keyCode else {
            return false
        }

        let required = hotKey.cgEventFlags
        guard flags.contains(required) else {
            return false
        }

        // Shift is allowed on top as the reverse modifier; nothing else is.
        let extras = flags.subtracting(required).intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        return extras.isEmpty || extras == .maskShift
    }
}
