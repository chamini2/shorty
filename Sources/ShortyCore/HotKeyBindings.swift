import Foundation

/// Every built-in hotkey, as configured. `nil` means the action has no key and
/// its feature stays off.
public struct HotKeyBindings: Equatable, Sendable {
    public var clipboardMenu: KeyCombo?
    public var snippetsMenu: KeyCombo?
    public var commandBox: KeyCombo?
    public var scratchPad: KeyCombo?
    public var switcherAllWindows: KeyCombo?
    public var switcherCurrentApp: KeyCombo?
    /// The bound window commands. One missing from the map has no key.
    public var windowMoves: [WindowMoveBinding: KeyCombo]

    public init(
        clipboardMenu: KeyCombo? = nil,
        snippetsMenu: KeyCombo? = nil,
        commandBox: KeyCombo? = nil,
        scratchPad: KeyCombo? = nil,
        switcherAllWindows: KeyCombo? = nil,
        switcherCurrentApp: KeyCombo? = nil,
        windowMoves: [WindowMoveBinding: KeyCombo] = [:]
    ) {
        self.clipboardMenu = clipboardMenu
        self.snippetsMenu = snippetsMenu
        self.commandBox = commandBox
        self.scratchPad = scratchPad
        self.switcherAllWindows = switcherAllWindows
        self.switcherCurrentApp = switcherCurrentApp
        self.windowMoves = windowMoves
    }

    public static let `default` = HotKeyBindings(
        clipboardMenu: DefaultHotKeys.clipboardMenu,
        snippetsMenu: DefaultHotKeys.snippetsMenu,
        commandBox: DefaultHotKeys.commandBox,
        scratchPad: DefaultHotKeys.scratchPad,
        switcherAllWindows: DefaultHotKeys.switcherAllWindows,
        switcherCurrentApp: DefaultHotKeys.switcherCurrentApp,
        windowMoves: WindowMoveBinding.defaults
    )

    /// Config name and combo for every bound action, for conflict checks and logs.
    public var boundActions: [(name: String, hotKey: KeyCombo)] {
        var actions: [(name: String, hotKey: KeyCombo)] = []

        func append(_ name: String, _ hotKey: KeyCombo?) {
            guard let hotKey else {
                return
            }

            actions.append((name, hotKey))
        }

        append(HotKeyBindingName.clipboardMenu, clipboardMenu)
        append(HotKeyBindingName.scratchPad, scratchPad)
        append(HotKeyBindingName.snippetsMenu, snippetsMenu)
        append(HotKeyBindingName.commandBox, commandBox)
        append(HotKeyBindingName.switcherAllWindows, switcherAllWindows)
        append(HotKeyBindingName.switcherCurrentApp, switcherCurrentApp)

        for binding in WindowMoveBinding.allCases {
            append(binding.configName, windowMoves[binding])
        }

        return actions
    }

    /// The switcher keeps a global event tap and a window index running, so it
    /// only starts when at least one of its keys is bound.
    public var windowSwitcherEnabled: Bool {
        switcherAllWindows != nil || switcherCurrentApp != nil
    }

    /// Clipboard history is only reachable through these keys, so nothing is
    /// recorded when none of them is bound.
    public var clipboardCaptureEnabled: Bool {
        clipboardMenu != nil || snippetsMenu != nil || commandBox != nil || scratchPad != nil
    }
}

/// A window command that can take a key, by its name in the
/// `hotkeys.window-movement` block.
public enum WindowMoveBinding: String, CaseIterable, Sendable {
    case leftHalf = "left-half"
    case rightHalf = "right-half"
    case topHalf = "top-half"
    case bottomHalf = "bottom-half"
    case leftCycle = "left-cycle"
    case rightCycle = "right-cycle"
    case topCycle = "top-cycle"
    case bottomCycle = "bottom-cycle"
    case topLeft = "top-left"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomRight = "bottom-right"
    case center
    case maximize
    case almostMaximize = "almost-maximize"
    case larger
    case smaller
    case restore
    case leftMonitor = "left-monitor"
    case rightMonitor = "right-monitor"
    case upMonitor = "up-monitor"
    case downMonitor = "down-monitor"
    case cascade
    case cascadeApp = "cascade-app"

    public var configName: String {
        "\(HotKeyBindingName.windowMovement).\(rawValue)"
    }

    public var command: WindowMoveCommand {
        switch self {
        case .leftHalf: .cycleHalf(.left)
        case .rightHalf: .cycleHalf(.right)
        case .topHalf: .cycleHalf(.up)
        case .bottomHalf: .cycleHalf(.down)
        case .leftCycle: .cycleSize(.left)
        case .rightCycle: .cycleSize(.right)
        case .topCycle: .cycleSize(.up)
        case .bottomCycle: .cycleSize(.down)
        case .topLeft: .corner(.topLeft)
        case .topRight: .corner(.topRight)
        case .bottomLeft: .corner(.bottomLeft)
        case .bottomRight: .corner(.bottomRight)
        case .center: .center
        case .maximize: .maximize
        case .almostMaximize: .almostMaximize
        case .larger: .resize(WindowGeometryPlanner.resizeStep)
        case .smaller: .resize(-WindowGeometryPlanner.resizeStep)
        case .restore: .restore
        case .leftMonitor: .moveToMonitor(.left)
        case .rightMonitor: .moveToMonitor(.right)
        case .upMonitor: .moveToMonitor(.up)
        case .downMonitor: .moveToMonitor(.down)
        case .cascade: .cascade(.space)
        case .cascadeApp: .cascade(.application)
        }
    }

    /// The key a command has until the config says otherwise. Almost
    /// maximize, the vertical monitor moves and the cascades start unbound:
    /// the command box reaches them without taking a key from every app.
    public var defaultHotKey: KeyCombo? {
        Self.defaults[self]
    }

    static let defaults: [WindowMoveBinding: KeyCombo] = ([
        .leftHalf: "ctrl+option+left",
        .rightHalf: "ctrl+option+right",
        .topHalf: "ctrl+option+up",
        .bottomHalf: "ctrl+option+down",
        .leftCycle: "ctrl+option+shift+left",
        .rightCycle: "ctrl+option+shift+right",
        .topCycle: "ctrl+option+shift+up",
        .bottomCycle: "ctrl+option+shift+down",
        .topLeft: "ctrl+option+shift+u",
        .topRight: "ctrl+option+shift+i",
        .bottomLeft: "ctrl+option+shift+j",
        .bottomRight: "ctrl+option+shift+k",
        .center: "ctrl+option+c",
        .maximize: "ctrl+option+cmd+up",
        .larger: "ctrl+option+equal",
        .smaller: "ctrl+option+minus",
        .restore: "ctrl+option+delete",
        .leftMonitor: "ctrl+option+cmd+left",
        .rightMonitor: "ctrl+option+cmd+right",
    ] as [WindowMoveBinding: String]).mapValues { try! KeyCombo.parse($0) }
}

public enum HotKeyBindingName {
    public static let clipboardMenu = "clipboard-menu"
    public static let snippetsMenu = "snippets-menu"
    public static let scratchPad = "scratch-pad"
    public static let commandBox = "command-box"
    public static let windowSwitcher = "window-switcher"
    public static let switcherAllWindows = "window-switcher.all-windows"
    public static let switcherCurrentApp = "window-switcher.current-app"
    public static let windowMovement = "window-movement"
}

public enum DefaultHotKeys {
    public static let clipboardMenu = try! KeyCombo.parse("cmd+shift+v")
    public static let scratchPad = try! KeyCombo.parse("cmd+shift+e")
    public static let snippetsMenu = try! KeyCombo.parse("cmd+shift+b")
    public static let commandBox = try! KeyCombo.parse("option+space")
    public static let switcherAllWindows = try! KeyCombo.parse("cmd+tab")
    public static let switcherCurrentApp = try! KeyCombo.parse("cmd+grave")
}
