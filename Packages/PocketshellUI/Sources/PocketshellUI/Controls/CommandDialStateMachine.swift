import Foundation

/// Tmux / multiplexer actions emitted from the Radial CommandDial.
public enum CommandDialTmuxAction: String, CaseIterable, Equatable, Hashable, Sendable, Codable {
    case nextWindow
    case previousWindow
    case newWindow
    case listWindows
    case splitHorizontal
    case splitVertical
    case nextPane
    case detach

    /// Standard `tmux` key sequence using default `Ctrl-B` (`0x02`) prefix.
    public var terminalSequence: String {
        switch self {
        case .nextWindow:
            return "\u{02}n"
        case .previousWindow:
            return "\u{02}p"
        case .newWindow:
            return "\u{02}c"
        case .listWindows:
            return "\u{02}w"
        case .splitHorizontal:
            return "\u{02}\""
        case .splitVertical:
            return "\u{02}%"
        case .nextPane:
            return "\u{02}o"
        case .detach:
            return "\u{02}d"
        }
    }
}

/// Configurable action placed in the Radial CommandDial's customizable tile slot.
public enum CommandDialCustomSlot: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case tmux
    case snippets
    case pasteClipboard
    case arrowPad
    case clearPrompt

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = CommandDialCustomSlot(rawValue: rawValue) ?? .tmux
    }

    public var displayName: String {
        switch self {
        case .tmux:
            return "Tmux"
        case .snippets:
            return "Snippets"
        case .pasteClipboard:
            return "Paste"
        case .arrowPad:
            return "Arrow Pad"
        case .clearPrompt:
            return "Clear"
        }
    }

    /// Radial dial node inserted into the customizable tile slot.
    public var dialNode: CommandDialNode {
        switch self {
        case .tmux:
            return CommandDialNode.tmuxSubmenuNode
        case .snippets:
            return CommandDialNode(
                id: "custom.snippets",
                title: "Snippets",
                symbolName: "curlybraces",
                shortText: "{}",
                action: .openSnippets
            )
        case .pasteClipboard:
            return CommandDialNode(
                id: "custom.paste_clipboard",
                title: "Paste",
                symbolName: "doc.on.clipboard.fill",
                shortText: "Paste",
                action: .pasteClipboard
            )
        case .arrowPad:
            return CommandDialNode(
                id: "custom.arrow_pad",
                title: "Arrow Pad",
                symbolName: "arrow.up.and.down.and.arrow.left.and.right",
                shortText: "Arrows",
                children: [
                    CommandDialNode(
                        id: "custom.arrow_pad.up",
                        title: "Up",
                        symbolName: "arrow.up",
                        action: .sendKey(.arrowUp)
                    ),
                    CommandDialNode(
                        id: "custom.arrow_pad.down",
                        title: "Down",
                        symbolName: "arrow.down",
                        action: .sendKey(.arrowDown)
                    ),
                    CommandDialNode(
                        id: "custom.arrow_pad.left",
                        title: "Left",
                        symbolName: "arrow.left",
                        action: .sendKey(.arrowLeft)
                    ),
                    CommandDialNode(
                        id: "custom.arrow_pad.right",
                        title: "Right",
                        symbolName: "arrow.right",
                        action: .sendKey(.arrowRight)
                    )
                ]
            )
        case .clearPrompt:
            return CommandDialNode(
                id: "custom.clear_prompt",
                title: "Clear",
                symbolName: "arrow.counterclockwise",
                shortText: "Clr",
                action: .sendKey(.character("\u{15}"))
            )
        }
    }
}

/// Leaf action emitted when the user activates an endpoint in `CommandDialStateMachine`.
public enum CommandDialAction: Equatable, Hashable, Sendable, Codable {
    case openVoice
    case uploadImage
    case pasteClipboard
    case openSnippets
    case sendKey(QuickKey)
    case tmux(CommandDialTmuxAction)
    case toggleKeyboard

    /// Terminal byte sequence to transmit directly to the PTY, when this action maps to key input.
    public var terminalSequence: String? {
        switch self {
        case .sendKey(let key):
            return key.baseSequence
        case .tmux(let tmuxAction):
            return tmuxAction.terminalSequence
        case .openVoice, .uploadImage, .pasteClipboard, .openSnippets, .toggleKeyboard:
            return nil
        }
    }
}

/// A single node on a radial CommandDial arc — either a leaf action or a submenu container.
public struct CommandDialNode: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let symbolName: String
    public let shortText: String?
    public let action: CommandDialAction?
    public let children: [CommandDialNode]

    public init(
        id: String,
        title: String,
        symbolName: String,
        shortText: String? = nil,
        action: CommandDialAction? = nil,
        children: [CommandDialNode] = []
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.shortText = shortText
        self.action = action
        self.children = children
    }

    public var isSubmenu: Bool {
        !children.isEmpty
    }

    /// Reusable Tmux submenu node (`Windows`, `Panes`, `Detach`).
    public static let tmuxSubmenuNode = CommandDialNode(
        id: "tmux",
        title: "Tmux",
        symbolName: "rectangle.split.2x2",
        shortText: "Tmux",
        children: [
            CommandDialNode(
                id: "tmux.windows",
                title: "Windows",
                symbolName: "macwindow.on.rectangle",
                children: [
                    CommandDialNode(
                        id: "tmux.windows.list",
                        title: "List",
                        symbolName: "list.bullet.rectangle",
                        action: .tmux(.listWindows)
                    ),
                    CommandDialNode(
                        id: "tmux.windows.new",
                        title: "New",
                        symbolName: "plus",
                        action: .tmux(.newWindow)
                    ),
                    CommandDialNode(
                        id: "tmux.windows.next",
                        title: "Next",
                        symbolName: "chevron.right",
                        action: .tmux(.nextWindow)
                    ),
                    CommandDialNode(
                        id: "tmux.windows.prev",
                        title: "Prev",
                        symbolName: "chevron.left",
                        action: .tmux(.previousWindow)
                    )
                ]
            ),
            CommandDialNode(
                id: "tmux.panes",
                title: "Panes",
                symbolName: "rectangle.split.2x1",
                children: [
                    CommandDialNode(
                        id: "tmux.panes.split_h",
                        title: "Split H",
                        symbolName: "rectangle.split.1x2",
                        action: .tmux(.splitHorizontal)
                    ),
                    CommandDialNode(
                        id: "tmux.panes.split_v",
                        title: "Split V",
                        symbolName: "rectangle.split.2x1",
                        action: .tmux(.splitVertical)
                    ),
                    CommandDialNode(
                        id: "tmux.panes.focus",
                        title: "Focus",
                        symbolName: "arrow.triangle.swap",
                        action: .tmux(.nextPane)
                    )
                ]
            ),
            CommandDialNode(
                id: "tmux.detach",
                title: "Detach",
                symbolName: "rectangle.portrait.and.arrow.right",
                action: .tmux(.detach)
            )
        ]
    )

    /// Builds the root dial hierarchy with the user's chosen customizable tile in slot 2.
    public static func rootNodes(customSlot: CommandDialCustomSlot) -> [CommandDialNode] {
        [
            CommandDialNode(
                id: "voice",
                title: "Voice",
                symbolName: "mic.fill",
                action: .openVoice
            ),
            customSlot.dialNode,
            CommandDialNode(
                id: "input",
                title: "Input",
                symbolName: "doc.on.clipboard",
                children: [
                    CommandDialNode(
                        id: "input.image",
                        title: "Image",
                        symbolName: "photo.badge.plus",
                        action: .uploadImage
                    ),
                    CommandDialNode(
                        id: "input.paste",
                        title: "Paste",
                        symbolName: "doc.on.clipboard.fill",
                        action: .pasteClipboard
                    ),
                    CommandDialNode(
                        id: "input.snippets",
                        title: "Snippets",
                        symbolName: "curlybraces",
                        action: .openSnippets
                    )
                ]
            ),
            CommandDialNode(
                id: "common_keys",
                title: "Common keys",
                symbolName: "asterisk",
                children: [
                    CommandDialNode(
                        id: "common.esc",
                        title: "Esc",
                        symbolName: "escape",
                        shortText: "Esc",
                        action: .sendKey(.escape)
                    ),
                    CommandDialNode(
                        id: "common.tab",
                        title: "Tab",
                        symbolName: "arrow.right.to.line",
                        shortText: "Tab",
                        action: .sendKey(.tab)
                    ),
                    CommandDialNode(
                        id: "common.shift_tab",
                        title: "Shift+Tab",
                        symbolName: "arrow.left.to.line",
                        shortText: "⇧Tab",
                        action: .sendKey(.shiftTab)
                    ),
                    CommandDialNode(
                        id: "common.ctrl_c",
                        title: "Ctrl+C",
                        symbolName: "xmark.octagon",
                        shortText: "^C",
                        action: .sendKey(.ctrlC)
                    ),
                    CommandDialNode(
                        id: "common.ctrl_d",
                        title: "Ctrl+D",
                        symbolName: "eject",
                        shortText: "^D",
                        action: .sendKey(.ctrlD)
                    ),
                    CommandDialNode(
                        id: "common.ctrl_z",
                        title: "Ctrl+Z",
                        symbolName: "pause.circle",
                        shortText: "^Z",
                        action: .sendKey(.ctrlZ)
                    ),
                    CommandDialNode(
                        id: "common.enter",
                        title: "Enter",
                        symbolName: "return",
                        shortText: "↵",
                        action: .sendKey(.enter)
                    )
                ]
            ),
            CommandDialNode(
                id: "keyboard",
                title: "Keyboard",
                symbolName: "keyboard",
                action: .toggleKeyboard
            )
        ]
    }

    /// Canonical SSHHIP-inspired Pocketshell root dial hierarchy (with `tmux` in slot 2).
    public static let defaultRootNodes: [CommandDialNode] = rootNodes(customSlot: .tmux)
}

/// Pure-Swift hierarchical navigation state machine driving `CommandDialView`.
public struct CommandDialStateMachine: Equatable, Sendable {
    public let rootNodes: [CommandDialNode]
    public private(set) var isOpen: Bool = false
    public private(set) var navigationStack: [CommandDialNode] = []
    public private(set) var highlightedNodeID: String?

    public init(rootNodes: [CommandDialNode] = CommandDialNode.defaultRootNodes) {
        self.rootNodes = rootNodes
    }

    /// Nodes displayed on the currently active radial arc.
    public var currentNodes: [CommandDialNode] {
        navigationStack.last?.children ?? rootNodes
    }

    /// 0 when closed; 1 at root arc; 2+ inside nested submenus.
    public var depth: Int {
        isOpen ? (navigationStack.count + 1) : 0
    }

    public var canGoBack: Bool {
        !navigationStack.isEmpty
    }

    public var highlightedNode: CommandDialNode? {
        guard let highlightedNodeID else { return nil }
        return currentNodes.first { $0.id == highlightedNodeID }
    }

    /// Breadcrumb segments starting with `⌘`, followed by open submenu titles and highlighted item.
    public var breadcrumbSegments: [String] {
        var segments = ["⌘"]
        segments.append(contentsOf: navigationStack.map(\.title))
        if let highlighted = highlightedNode {
            segments.append(highlighted.title)
        }
        return segments
    }

    /// Formatted live breadcrumb pill string, e.g. `⌘ ▸ Tmux ▸ Windows ▸ Next`.
    public var breadcrumbText: String {
        breadcrumbSegments.joined(separator: " ▸ ")
    }

    public mutating func open() {
        isOpen = true
        navigationStack = []
        highlightedNodeID = nil
    }

    public mutating func close() {
        isOpen = false
        navigationStack = []
        highlightedNodeID = nil
    }

    public mutating func toggle() {
        if isOpen {
            close()
        } else {
            open()
        }
    }

    /// Highlights a node on the active arc (or clears highlight when `nil`).
    public mutating func highlight(nodeID: String?) {
        guard isOpen else { return }
        if let nodeID, currentNodes.contains(where: { $0.id == nodeID }) {
            highlightedNodeID = nodeID
        } else {
            highlightedNodeID = nil
        }
    }

    /// Navigates up one submenu level, or closes the dial if already at the root arc.
    public mutating func goBack() {
        guard isOpen else { return }
        if !navigationStack.isEmpty {
            navigationStack.removeLast()
            highlightedNodeID = nil
        } else {
            close()
        }
    }

    /// Selects a node in the active arc: pushes if it is a submenu, or closes and emits its leaf action.
    @discardableResult
    public mutating func select(nodeID: String) -> CommandDialAction? {
        guard isOpen, let node = currentNodes.first(where: { $0.id == nodeID }) else {
            return nil
        }
        if node.isSubmenu {
            navigationStack.append(node)
            highlightedNodeID = nil
            return nil
        }
        if let action = node.action {
            close()
            return action
        }
        return nil
    }

    /// Commits whichever node is currently highlighted on the active arc.
    @discardableResult
    public mutating func commitHighlighted() -> CommandDialAction? {
        guard let highlightedNodeID else { return nil }
        return select(nodeID: highlightedNodeID)
    }
}
