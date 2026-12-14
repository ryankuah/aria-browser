import SwiftUI

/// The kinds of prop a component can declare. The editor turns each into a control.
enum PropKind: Equatable, Sendable {
    case number(min: Double, max: Double, step: Double)
    case choice([String])
    case toggle
    case text
}

struct PropSpec: Equatable, Identifiable, Sendable {
    let name: String
    let label: String
    let kind: PropKind
    let defaultValue: JSONValue
    var id: String { name }
    var isComponentSetting: Bool {
        switch name {
        case "background", "cornerRadius", "corners", "border", "paddingX", "paddingY": false
        default: true
        }
    }
}

/// Where a component appears.
enum OpensAs: String, Sendable {
    /// Where it is placed in the editor: in the window, or inside a panel.
    case placed
    /// In the middle of the window, over everything else, while something has it open.
    case overlay
    /// As a webpage in a browser tab, at `browser://<route>`.
    case page
    /// Nowhere: the component only adds key bindings or takes over commands.
    case nowhere = "none"
}

/// How an action was triggered, used to prevent automatic hooks from invoking sensitive host actions.
enum ActionOrigin: Equatable, Sendable {
    /// Direct pointer click, tap, context menu item, switch toggle, drag-drop, or menu bar command.
    case userAction
    /// Keyboard shortcut or text field submit / key handler.
    case userKey
    /// Text field value change while typing.
    case inputChange
    /// Automatic lifecycle hook (`onOpen` / `onClose`).
    case lifecycle
    /// Event emitted from a component's injected page script via `aria.emit(...)`.
    case pageEvent
}

/// Browser events a component can answer in its file's `on`.
enum ComponentEvent {
    /// The active tab committed a navigation to another page. The event is `{ url, tabId }`.
    static let pageChanged = "pageChanged"
    /// Another tab became the active one. The event is `{ pageId }`.
    static let pageFocused = "pageFocused"
    static let allNames: Set<String> = [pageChanged, pageFocused, "pageCreated", "pageClosed", "pagesReordered", "workspaceChanged", "paneMoved",
        "serviceChanged", "bookmarksChanged", "downloadsChanged", "historyChanged", "sessionChanged", "credentialsChanged", "profileChanged", "visibilityChanged", "metadataChanged"]
}

/// How a component appears and disappears.
enum ComponentTransition: String, Sendable {
    case fade, slide, scale, none
}

/// A key binding a component file declares in `keys`.
struct KeyBinding: Equatable, Sendable {
    var keys: String
    var shortcut: KeyShortcut
    var action: PieceAction
}

/// The parts of the browser state a component can ask for in `uses`. The rest is always given.
enum StateSection {
    static let all: Set<String> = ["pages", "bookmarks", "session", "platform", "downloads", "history", "page", "settings", "profiles", "db", "passwords",
                                   "console", "notices", "address", "inputs"]
}

/// What a list provider declares in `provides`: a component whose `items` a list shows. The provider decides
/// which rows show and what picking one does; the layout says how each kind of row looks.
struct ProviderSpec: Equatable, Sendable {
    enum FieldKind: String, CaseIterable, Sendable {
        /// Titles, details and labels.
        case text
        /// An SF Symbol name.
        case symbol
        /// A favicon token from the browser state, or a data: URL.
        case image
    }

    struct Field: Equatable, Sendable {
        var name: String
        var kind: FieldKind
    }

    struct Kind: Equatable, Sendable {
        var id: String
        var title: String
    }

    /// The list's name in the library.
    var title: String
    var summary: String
    /// Rows with bolder titles and symbols on a soft square, like cards.
    var card = false
    /// Whether rows arrive over time so the editor offers newest-first / newest-last ordering.
    var timeline = false
    /// Optional extra parts a provider opts into (e.g. `ItemActions`, `ItemDismiss`, `ItemProgress`).
    var extraParts: [String] = []
    /// The inputs it reads, by its own name, with the input each reads unless a list binds it to another.
    var inputs: [(name: String, input: String)] = []
    /// Its kinds of row, in the order it declares them.
    var kinds: [Kind] = []
    var fields: [Field] = []
    /// An example row of each kind, by kind, which the editor shows.
    var samples: [String: AnyJSON] = [:]

    static let allowedExtraParts: Set<String> = ["ItemActions", "ItemDismiss", "ItemProgress"]

    static func == (lhs: ProviderSpec, rhs: ProviderSpec) -> Bool {
        lhs.title == rhs.title && lhs.summary == rhs.summary && lhs.card == rhs.card && lhs.timeline == rhs.timeline
            && lhs.extraParts == rhs.extraParts
            && lhs.inputs.map(\.name) == rhs.inputs.map(\.name) && lhs.inputs.map(\.input) == rhs.inputs.map(\.input)
            && lhs.kinds == rhs.kinds && lhs.fields == rhs.fields && lhs.samples == rhs.samples
    }

    var allParts: [String] {
        var result = ItemPartField.providerParts
        for part in extraParts where !result.contains(part) { result.append(part) }
        return result
    }

    func title(of kind: String) -> String { kinds.first { $0.id == kind }?.title ?? kind }

    /// The input `name` reads in `list`: the list's choice, else the provider's.
    func input(_ name: String, in list: ListSettings) -> String {
        list.inputs[name] ?? inputs.first { $0.name == name }?.input ?? name
    }

    /// The example row the editor shows for `kind`: the provider's, or one made from its fields.
    func sample(kind: String) -> AnyJSON {
        var row = samples[kind]?.object ?? Dictionary(uniqueKeysWithValues: fields.map { field -> (String, AnyJSON) in
            switch field.kind {
            case .text: (field.name, AnyJSON(field.name.prefix(1).uppercased() + field.name.dropFirst()))
            case .symbol: (field.name, "circle.fill")
            case .image: (field.name, "")
            }
        })
        row["id"] = AnyJSON("preview-\(kind)")
        row["kind"] = AnyJSON(kind)
        return .object(row)
    }
}

/// Something that opens a component, declared in its file.
struct Activator: Equatable, Sendable {
    enum Kind: String, Sendable {
        /// An invisible area placed in the editor. Open while the pointer is over it or the component.
        case hover
        /// A keyboard shortcut. Opens and closes the component.
        case shortcut
        /// A function of the browser's state. Open while it returns true.
        case when
    }

    var kind: Kind
    var edge: PanelEdge?
    var size: Double?
    var icon: String?
    var label: String?
    var help: String?
    var keys: String?
    /// How long a hover-opened component stays open after the pointer leaves, in seconds.
    var closeDelay: Double?
}

/// A ready-made way to place an instanced component, listed in the library under its own name:
/// "Back" is a Button that goes back.
struct ComponentPreset: Equatable, Hashable, Identifiable, Sendable {
    /// The component it places.
    var type: String
    var title: String
    var icon: String
    var summary: String
    /// The library tab it's listed under, like "Navigation".
    var group: String
    var props: [String: JSONValue]
    var width: CGFloat?
    var height: CGFloat?
    var id: String { "\(type)/\(title)" }
    /// What a list preset shows.
    var source: ListSource? {
        guard type == LayoutDocument.listType, case .string(let raw)? = props["source"] else { return nil }
        return ListSource(rawValue: raw)
    }
}

/// A declarative role rule declared in `defineComponent({ roles: ... })`, so Swift can locate address,
/// find, downloads or custom input components without hardcoding `Field` or `props.content`.
struct ComponentRoleRule: Equatable, Sendable {
    var role: String
    var prop: String?
    var equals: String?

    func matches(props: [String: JSONValue]) -> Bool {
        guard let prop else { return true }
        guard let equals else { return props[prop] != nil }
        return props[prop]?.string == equals
    }
}

/// A declarative preview rule for the layout editor, declared in `defineComponent({ preview: ... })`.
struct ComponentPreviewRule: Equatable, Sendable {
    var prop: String?
    var equals: String?
    var kind: String?
    var state: [String: AnyJSON]?

    func matches(props: [String: JSONValue]) -> Bool {
        guard let prop else { return true }
        guard let equals else { return props[prop] != nil }
        return props[prop]?.string == equals
    }
}

struct ComponentDefinition: Identifiable, Sendable {
    var type: String
    var title: String
    var icon: String
    var summary: String
    /// The layout editor tab it's listed under, like "Navigation". Nil lists it under Other.
    var group: String?
    var props: [PropSpec]
    var activators: [Activator] = []
    var opensAs: OpensAs = .placed
    /// The `browser://<route>` slug when `opensAs == .page`. Defaults to the lowercased name.
    var pageRoute: String = ""
    /// Its size when placed freely in the window, or as an overlay. Nil fits the content.
    var width: CGFloat?
    var height: CGFloat?
    /// The component's file. Nil for what Aria draws itself: the WebView, the traffic lights and panels.
    var source: URL?
    var package: String?
    /// Set by the file's `alwaysOpen`. Without it, a component with no activators is always open.
    var alwaysOpenOverride: Bool?
    /// The parts of the browser state it reads, beyond the basics.
    var uses: Set<String> = []
    var services: [String: String] = [:]
    /// Its own state when it opens, before anything sets it.
    var local: [String: AnyJSON] = [:]
    var keys: [KeyBinding] = []
    /// Commands it takes over, like newPage or find, and what it does instead.
    var handles: [String: PieceAction] = [:]
    /// Scripts injected into matching web pages across active engines.
    var pageScripts: [ComponentPageScript] = []
    /// Handlers for events emitted from this component's `pageScripts` via `aria.emit(name, data)`.
    var onPageEvent: [String: PieceAction] = [:]
    var onOpen: PieceAction?
    var onClose: PieceAction?
    var transition: ComponentTransition = .fade
    /// The edge it slides in from. Defaults to its hover edge, or the window edge it sits nearest.
    var slideFrom: PanelEdge?
    /// What an overlay puts behind itself: "dim", "accent" or "none".
    var scrim = "dim"
    /// Where an overlay sits: "center" or "top".
    var overlayAlign = "center"
    /// Where an overlay is bounded: "window" (default) or "webview".
    var overlayScope = "window"
    /// Clicks go through it to whatever is below.
    var clickThrough = false
    /// Each placement has settings of its own and renders on its own, like a Button.
    var instanced = false
    /// Ready-made settings the library lists by name.
    var presets: [ComponentPreset] = []
    /// For one placement of an instanced component, the component it renders.
    var baseType: String?
    /// What it provides lists: set for a component with `provides` and `items`.
    var accepts: String?
    var contributes: String?
    var isWorkspace = false
    var isLayoutProvider = false
    var blueprint: LayoutNode?
    var shell: ShellDefinition?
    var placements: [SlotPlacement] = []
    var templates: [String: LayoutNode] = [:]
    var hooks: [BehaviorRule] = []
    var priority = 0
    var publishes: String?
    var linkRules: [String: LinkDestination] = [:]
    var provider: ProviderSpec?
    /// A provider's `select` and `key`: a row picked, and a key the list passes on.
    var onSelect: PieceAction?
    var onListDrop: PieceAction?
    var merge: ContributionPolicy?
    var onKey: PieceAction?
    /// Declarative roles this component fills (e.g. "address", "find", "input", "downloads").
    var roles: [ComponentRoleRule] = []
    /// Declarative editor preview state rules.
    var previews: [ComponentPreviewRule] = []
    /// Handlers for browser events, like `pageChanged` or `pageFocused`, declared in the file's `on`.
    var on: [String: PieceAction] = [:]
    /// A provider's `highlight`: the arrow keys moved to a row, or off every row.
    var onHighlight: PieceAction?
    /// A basic control Aria draws itself (see `NativeControls`), unless a component file replaces it.
    var isNative = false
    var id: String { type }

    /// Whether a placement with `props` fulfills `role`, using declared `roles` (with legacy fallback for
    /// older user-edited `Field.js` files that predate `roles`).
    func hasRole(_ role: String, props: [String: JSONValue]) -> Bool {
        let resolved = resolved(props)
        if !roles.isEmpty {
            return roles.contains { $0.role == role && $0.matches(props: resolved) }
        }
        // Backwards compatibility for user-edited Field.js files that predate declarative `roles`.
        if (baseType ?? type) == "Field" && (role == "address" || role == "find" || role == "input") {
            return resolved["content"]?.string == role
        }
        return false
    }

    /// Preview rules matching a placement's `props` (with legacy fallback for older `Field.js`/`Text.js`).
    func matchingPreviews(props: [String: JSONValue]) -> [ComponentPreviewRule] {
        let resolved = resolved(props)
        if !previews.isEmpty {
            return previews.filter { $0.matches(props: resolved) }
        }
        let base = baseType ?? type
        if base == "Text", resolved["content"]?.string == "zoom" {
            return [ComponentPreviewRule(prop: "content", equals: "zoom", kind: "zoom", state: nil)]
        }
        if base == "Field", resolved["content"]?.string == "find" {
            return [ComponentPreviewRule(prop: "content", equals: "find", kind: "find",
                                         state: ["page": ["find": ["query": "", "matched": nil, "focus": 0]]])]
        }
        return []
    }

    /// Drawn directly by the layout renderer rather than through a render, so it never waits for one.
    /// Native controls render pieces like component files do, so they aren't built in in this sense.
    var isBuiltIn: Bool { source == nil && !isNative }
    var naturalSize: CGSize { CGSize(width: width ?? 260, height: height ?? 420) }
    /// A component with nothing to open it is always open, unless its file says otherwise.
    /// Webpage components open as tabs, so they aren't always open on launch.
    var alwaysOpen: Bool { opensAs == .page ? false : (alwaysOpenOverride ?? activators.isEmpty) }

    func prop(_ name: String) -> PropSpec? { props.first { $0.name == name } }

    func value(_ name: String, in props: [String: JSONValue]) -> JSONValue? {
        props[name] ?? prop(name)?.defaultValue
    }

    /// Every prop with its value, defaults filled in.
    func resolved(_ props: [String: JSONValue]) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: self.props.map { ($0.name, props[$0.name] ?? $0.defaultValue) })
    }

    func activator(_ kind: Activator.Kind) -> Activator? { activators.first { $0.kind == kind } }

    /// The things the editor can place for this component.
    var placeableRoles: [LayoutNode.Role] {
        var roles: [LayoutNode.Role] = []
        if opensAs == .placed { roles.append(.view) }
        if activator(.hover) != nil { roles.append(.hover) }
        return roles
    }

    func natural(_ role: LayoutNode.Role) -> CGSize {
        switch role {
        case .button: return CGSize(width: 28, height: 28)
        case .view:
            return naturalSize
        case .hover:
            let hover = activator(.hover)
            let thickness = CGFloat(hover?.size ?? 6)
            return hover?.edge.map { $0.vertical } ?? true
                ? CGSize(width: thickness, height: 320) : CGSize(width: 320, height: thickness)
        }
    }
}

// MARK: Rendered pieces

/// What a button does. Commands are built in; functions run in the component's file.
struct PieceAction: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case command, open, close, toggle, openAddress, navigate
        /// Sets a key of the component's own state to `arg`.
        case set
        /// A function in the component's file: by its position in the rendered tree (`index`),
        /// or by where the spec keeps it (`target`), like "keys/cmd+l" or "onOpen".
        case fn
    }

    var kind: Kind
    var target: String = ""
    var index: Int?
    /// A command's argument, or the value `set` stores.
    var arg: AnyJSON?

    init(kind: Kind, target: String = "", index: Int? = nil, arg: AnyJSON? = nil) {
        self.kind = kind
        self.target = target
        self.index = index
        self.arg = arg
    }

    private enum CodingKeys: String, CodingKey { case kind, target, index, arg }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        target = try container.decodeIfPresent(String.self, forKey: .target) ?? ""
        index = try container.decodeIfPresent(Int.self, forKey: .index)
        arg = try container.decodeIfPresent(AnyJSON.self, forKey: .arg)
    }
}

/// One piece of a component's rendered tree.
struct Piece: Decodable, Equatable, Sendable {
    var kind: String
    var children: [Piece] = []
    var text: String?
    var icon: String?
    var label: String?
    var help: String?
    var style: String?
    var align: String?
    var spacing: Double?
    var size: Double?
    var width: Double?
    var height: Double?
    /// Horizontal and vertical padding.
    var padding: [Double]?
    var grow = false
    var enabled = true
    var active = false
    var badge: Double?
    var action: PieceAction?
    /// A scroll area's direction: "row" or "column".
    var direction: String?
    /// What a button shows in a popover when clicked. Empty, or one piece.
    var popover: [Piece] = []
    /// A floating panel drawn under this piece, above the page and other components. Empty, or one piece.
    var dropdown: [Piece] = []

    // Options any piece takes.
    var minWidth: Double?
    var maxWidth: Double?
    var minHeight: Double?
    var maxHeight: Double?
    var color: String?
    var background: String?
    var hoverBackground: String?
    var border: String?
    var cornerRadius: Double?
    var opacity: Double?
    /// Tracks the pointer, for pieces inside it that show only on hover.
    var hoverGroup = false
    var showOnHover = false
    var menu: [MenuItem] = []
    /// What dragging the piece carries: a string the drop target's function receives.
    var drag: String?
    var onDrop: PieceAction?

    // Text.
    var weight: String?
    var lineLimit: Double?
    var truncate: String?
    var monospaced = false

    // Text fields.
    var bind: String?
    var placeholder: String?
    var autofocus = false
    var selectAll = false
    var secure = false
    var onSubmit: PieceAction?
    var onChange: PieceAction?
    var onFocus: PieceAction?
    var onBlur: PieceAction?
    var onKey: [String: PieceAction] = [:]
    /// A text field takes the keyboard whenever this changes.
    var focusKey: Double?

    // Favicons, progress bars, switches, scroll areas and embedded WebViews.
    var src: String?
    var tab: String?
    var url: String?
    var value: Double?
    var on = false
    var followEnd: String?
    var indicators = false

    private enum CodingKeys: String, CodingKey {
        case kind, children, text, icon, label, help, style, align, spacing, size, width, height, padding
        case grow, enabled, active, badge, action, direction, popover, dropdown
        case minWidth, maxWidth, minHeight, maxHeight, color, background, hoverBackground, border, cornerRadius, opacity
        case hoverGroup, showOnHover, menu, drag, onDrop, weight, lineLimit, truncate, monospaced
        case bind, placeholder, autofocus, selectAll, secure, onSubmit, onChange, onFocus, onBlur, onKey, focusKey, src, tab, url, value, on, indicators, followEnd
    }

    init(kind: String, children: [Piece] = []) {
        self.kind = kind
        self.children = children
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        children = try c.decodeIfPresent([Piece].self, forKey: .children) ?? []
        text = try c.decodeIfPresent(String.self, forKey: .text)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        help = try c.decodeIfPresent(String.self, forKey: .help)
        style = try c.decodeIfPresent(String.self, forKey: .style)
        align = try c.decodeIfPresent(String.self, forKey: .align)
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing)
        size = try c.decodeIfPresent(Double.self, forKey: .size)
        width = try c.decodeIfPresent(Double.self, forKey: .width)
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        padding = try c.decodeIfPresent([Double].self, forKey: .padding)
        grow = try c.decodeIfPresent(Bool.self, forKey: .grow) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        badge = try c.decodeIfPresent(Double.self, forKey: .badge)
        action = try c.decodeIfPresent(PieceAction.self, forKey: .action)
        direction = try c.decodeIfPresent(String.self, forKey: .direction)
        popover = try c.decodeIfPresent([Piece].self, forKey: .popover) ?? []
        dropdown = try c.decodeIfPresent([Piece].self, forKey: .dropdown) ?? []
        minWidth = try c.decodeIfPresent(Double.self, forKey: .minWidth)
        maxWidth = try c.decodeIfPresent(Double.self, forKey: .maxWidth)
        minHeight = try c.decodeIfPresent(Double.self, forKey: .minHeight)
        maxHeight = try c.decodeIfPresent(Double.self, forKey: .maxHeight)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        background = try c.decodeIfPresent(String.self, forKey: .background)
        hoverBackground = try c.decodeIfPresent(String.self, forKey: .hoverBackground)
        border = try c.decodeIfPresent(String.self, forKey: .border)
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius)
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity)
        hoverGroup = try c.decodeIfPresent(Bool.self, forKey: .hoverGroup) ?? false
        showOnHover = try c.decodeIfPresent(Bool.self, forKey: .showOnHover) ?? false
        menu = try c.decodeIfPresent([MenuItem].self, forKey: .menu) ?? []
        drag = try c.decodeIfPresent(String.self, forKey: .drag)
        onDrop = try c.decodeIfPresent(PieceAction.self, forKey: .onDrop)
        weight = try c.decodeIfPresent(String.self, forKey: .weight)
        lineLimit = try c.decodeIfPresent(Double.self, forKey: .lineLimit)
        truncate = try c.decodeIfPresent(String.self, forKey: .truncate)
        monospaced = try c.decodeIfPresent(Bool.self, forKey: .monospaced) ?? false
        bind = try c.decodeIfPresent(String.self, forKey: .bind)
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder)
        autofocus = try c.decodeIfPresent(Bool.self, forKey: .autofocus) ?? false
        selectAll = try c.decodeIfPresent(Bool.self, forKey: .selectAll) ?? false
        secure = try c.decodeIfPresent(Bool.self, forKey: .secure) ?? false
        onSubmit = try c.decodeIfPresent(PieceAction.self, forKey: .onSubmit)
        onChange = try c.decodeIfPresent(PieceAction.self, forKey: .onChange)
        onFocus = try c.decodeIfPresent(PieceAction.self, forKey: .onFocus)
        onBlur = try c.decodeIfPresent(PieceAction.self, forKey: .onBlur)
        onKey = try c.decodeIfPresent([String: PieceAction].self, forKey: .onKey) ?? [:]
        focusKey = try c.decodeIfPresent(Double.self, forKey: .focusKey)
        src = try c.decodeIfPresent(String.self, forKey: .src)
        tab = try c.decodeIfPresent(String.self, forKey: .tab)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        followEnd = try c.decodeIfPresent(String.self, forKey: .followEnd)
        indicators = try c.decodeIfPresent(Bool.self, forKey: .indicators) ?? false
    }
}

/// One item of a piece's right-click menu, or a divider.
struct MenuItem: Decodable, Equatable, Sendable {
    var label: String?
    var icon: String?
    var action: PieceAction?
    var destructive = false
    var enabled = true
    var divider = false

    private enum CodingKeys: String, CodingKey { case label, icon, action, destructive, enabled, divider }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        action = try c.decodeIfPresent(PieceAction.self, forKey: .action)
        destructive = try c.decodeIfPresent(Bool.self, forKey: .destructive) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        divider = try c.decodeIfPresent(Bool.self, forKey: .divider) ?? false
    }
}

/// Library tabs the editor shows only inside a list or an item.
enum ComponentCatalogGroups {
    static let list = "List"
    static let parts = "Parts"
}

enum ComponentCatalog {
    /// Style props every component gets. A file can change their defaults.
    static func containerStyle(background: String, cornerRadius: Double, paddingX: Double, paddingY: Double,
                               corners: String = "all", border: String = "none") -> [PropSpec] {
        [
            PropSpec(name: "background", label: "Background", kind: .choice(["glass", "solid", "none"]), defaultValue: .string(background)),
            PropSpec(name: "cornerRadius", label: "Corner radius", kind: .number(min: 0, max: 40, step: 1), defaultValue: .number(cornerRadius)),
            PropSpec(name: "corners", label: "Rounded corners", kind: .choice(edgeChoices(first: "all")), defaultValue: .string(corners)),
            PropSpec(name: "border", label: "Border", kind: .choice(edgeChoices(first: "none") + ["outline"]), defaultValue: .string(border)),
            PropSpec(name: "paddingX", label: "Horizontal padding", kind: .number(min: 0, max: 60, step: 1), defaultValue: .number(paddingX)),
            PropSpec(name: "paddingY", label: "Vertical padding", kind: .number(min: 0, max: 60, step: 1), defaultValue: .number(paddingY)),
        ]
    }

    private static func edgeChoices(first: String) -> [String] { [first, "left", "right", "top", "bottom"] }

    static let webView = ComponentDefinition(
        type: LayoutDocument.webViewType, title: "WebView", icon: "globe",
        summary: "The page. Drag its edges to make room for components.",
        props: [
            PropSpec(name: "fillWhenNeighbourHidden", label: "Fill gaps of closed components", kind: .toggle, defaultValue: .bool(true)),
            PropSpec(name: "cornerRadius", label: "Corner radius", kind: .number(min: 0, max: 40, step: 1), defaultValue: .number(14)),
        ],
        width: 800, height: 600)

    static let trafficLights = ComponentDefinition(
        type: LayoutDocument.trafficLightsType, title: "Traffic lights", icon: "macwindow",
        summary: "The window’s close, minimize and zoom buttons. When they aren’t placed, macOS shows its own in the top-left corner.",
        props: [], width: 54, height: 14)

    /// What the editor shows for a new panel, before it is placed.
    static let panelTemplate = ComponentDefinition(
        type: LayoutDocument.panelType, title: "Panel", icon: "rectangle.dashed",
        summary: "A box that holds components. Double-click it in the preview to place things inside it.",
        props: [], width: 260, height: 420)

    /// What the editor shows for a list before its source is known.
    static let listTemplate = ComponentDefinition(
        type: LayoutDocument.listType, title: "List", icon: "list.bullet.rectangle",
        summary: "Stacks what Aria fills it with. Double-click it to edit each kind of item.",
        props: [], width: 320, height: 360)

    /// A placed list of one source. Its items sit in its stack, so it's always showing where it's placed;
    /// opening it opens the panels around it.
    static func list(_ source: ListSource) -> ComponentDefinition {
        let size: CGSize = switch source {
        case .notices: CGSize(width: 320, height: 360)
        case .component: CGSize(width: 500, height: 320)
        case .autofill: CGSize(width: 280, height: 180)
        case .video: CGSize(width: 142, height: 30)
        }
        let group = switch source {
        case .notices: "Notifications"
        case .component: "Other"
        case .autofill, .video: "Page content"
        }
        var definition = ComponentDefinition(type: source.name, title: source.title, icon: source.icon, summary: source.summary,
                                             group: group, props: [], width: size.width, height: size.height)
        definition.transition = .none
        return definition
    }

    /// A placed list a component provides, named "list:<Provider>".
    static func list(provider definition: ComponentDefinition) -> ComponentDefinition {
        var list = list(.component)
        list.type = LayoutDocument.listPrefix + definition.type
        list.title = definition.provider?.title ?? "\(definition.title) list"
        list.icon = definition.icon
        list.summary = definition.provider?.summary ?? definition.summary
        list.group = definition.group ?? "Other"
        return list
    }

    /// What the editor places for each list a component provides.
    static func providerPresets(_ components: [ComponentDefinition]) -> [ComponentPreset] {
        components.compactMap { definition in
            guard definition.provider != nil else { return nil }
            let list = list(provider: definition)
            return ComponentPreset(type: LayoutDocument.listType, title: list.title, icon: list.icon, summary: list.summary,
                                   group: list.group ?? "Other",
                                   props: ["source": .string(ListSource.component.rawValue), "provider": .string(definition.type)],
                                   width: list.width, height: list.height)
        }
    }

    /// What the editor places for each kind of list Aria fills itself.
    static let listPresets: [ComponentPreset] = ListSource.allCases.filter { $0 != .component }.map { source in
        let definition = list(source)
        return ComponentPreset(type: LayoutDocument.listType, title: source.title, icon: source.icon, summary: source.summary,
                               group: definition.group ?? "Other", props: ["source": .string(source.rawValue)],
                               width: definition.width, height: definition.height)
    }

    static let item = ComponentDefinition(
        type: LayoutDocument.itemType, title: "Item", icon: "rectangle.portrait.on.rectangle.portrait",
        summary: "How one kind of item looks. Double-click it to move its parts.",
        props: [], width: 320, height: 72)

    static let section = ComponentDefinition(
        type: LayoutDocument.sectionType, title: "Section", icon: "rectangle.topthird.inset.filled",
        summary: "A header, a footer, or what the list shows when it's empty. It holds components, like a title or a button.",
        group: ComponentCatalogGroups.list, props: [], width: 320, height: 40)

    /// The parts an item is made of, by type. Which go in which kind of item is up to `ListSource.parts`.
    static let itemParts: [String: ComponentDefinition] = Dictionary(uniqueKeysWithValues: [
        ("ItemIcon", "Icon", "app.badge", "A symbol for the item, like a download’s status, a tab playing sound, or what picking a suggestion does.", 22.0, 22.0),
        ("ItemFavicon", "Site icon", "globe", "The icon of the site it’s for.", 30, 30),
        ("ItemSource", "Source", "building.2", "Who it’s from: a site, or the component that showed it.", 160, 12),
        ("ItemTitle", "Title", "textformat", "Its name or headline.", 200, 16),
        ("ItemMessage", "Detail", "text.alignleft", "The line under the title, like a download’s size or a page’s address.", 200, 14),
        ("ItemBadge", "Label", "tag", "A short word about it, like Switch to Tab, or when a page was visited.", 80, 16),
        ("ItemProgress", "Progress", "chart.bar.fill", "A download’s progress bar, while it’s downloading.", 200, 6),
        ("ItemActions", "Buttons", "rectangle.and.hand.point.up.left", "Its buttons, like Allow, or Open once a download finishes.", 200, 24),
        ("ItemDismiss", "Close button", "xmark", "Dismisses a card, or closes a tab. A tab’s shows on hover and on the active tab.", 18, 18),
        ("ItemField", "Fields", "character.cursor.ibeam", "What a dialog asks for: a prompt’s text, or a site’s username and password.", 200, 24),
        ("ItemSlower", "Slower", "minus", "Slows the video down by a quarter. S does the same.", 26, 26),
        ("ItemSpeed", "Speed", "gauge.with.dots.needle.50percent", "The video’s speed. Clicking it switches between 1× and your last speed, like R.", 54, 26),
        ("ItemFaster", "Faster", "plus", "Speeds the video up by a quarter. D does the same.", 26, 26),
        ("ItemPictureInPicture", "Picture in Picture", "pip.enter", "Pops the video out into its own window, when the video allows it.", 26, 26),
        ("ItemSkipBack", "Back 10 seconds", "gobackward.10", "Skips back 10 seconds. Z does the same.", 26, 26),
        ("ItemSkipForward", "Forward 10 seconds", "goforward.10", "Skips forward 10 seconds. X does the same.", 26, 26),
    ].map { type, title, icon, summary, width, height in
        (type, ComponentDefinition(type: type, title: title, icon: icon, summary: summary, group: ComponentCatalogGroups.parts,
                                   props: [], width: CGFloat(width), height: CGFloat(height)))
    })

    /// A placed panel, as something that opens and closes like a component.
    static func panel(_ node: LayoutNode) -> ComponentDefinition {
        let settings = node.settings
        var activators: [Activator] = []
        if settings.opens(by: .hover) {
            activators.append(Activator(kind: .hover, edge: settings.slideFrom, size: 6, closeDelay: settings.closeDelay))
        }
        if settings.opens(by: .keybind) {
            for keys in settings.keybinds where KeyShortcut(keys) != nil {
                activators.append(Activator(kind: .shortcut, keys: keys))
            }
        }
        var definition = ComponentDefinition(
            type: node.panelKey, title: settings.title.isEmpty ? "Panel" : settings.title,
            icon: settings.icon ?? PanelSettings.defaultIcon,
            summary: panelTemplate.summary, props: [], activators: activators,
            width: panelTemplate.width, height: panelTemplate.height)
        definition.alwaysOpenOverride = settings.alwaysShowing
        definition.transition = settings.animation == .slide ? .slide : .none
        definition.slideFrom = settings.slideFrom
        definition.clickThrough = settings.clickThrough
        return definition
    }

    // MARK: Component files

    /// The shape `defineComponent` describes, after the sandbox normalises it.
    struct UserSpec: Decodable {
        struct Prop: Decodable {
            var name: String
            var kind: String
            var label: String?
            var `default`: JSONValue?
            var min: Double?
            var max: Double?
            var step: Double?
            var options: [String]?
        }
        struct Activate: Decodable {
            var kind: String
            var edge: String?
            var size: Double?
            var icon: String?
            var label: String?
            var help: String?
            var keys: String?
            var closeDelay: Double?
        }
        struct PageScript: Decodable {
            var id: String?
            var matches: [String]?
            var runAt: String?
            var frames: String?
            var code: String
        }
        var name: String
        var title: String?
        var icon: String?
        var summary: String?
        var group: String?
        var opensAs: String?
        var route: String?
        var width: Double?
        var height: Double?
        var background: String?
        var cornerRadius: Double?
        var paddingX: Double?
        var paddingY: Double?
        var activate: [Activate]
        var props: [Prop]
        var hasRender: Bool
        var accepts: String?
        var contributes: String?
        var hasWorkspace: Bool?
        var hasArrangement: Bool?
        var blueprint: LayoutNode?
        var shell: ShellDefinition?
        var placements: [SlotPlacement]?
        var templates: [String: LayoutNode]?
        var priority: Int?
        var hooks: [BehaviorRule]?
        var publishes: String?
        var linkRules: [String: LinkDestination]?
        var corners: String?
        var border: String?
        var alwaysOpen: Bool?
        var uses: [String]?
        var services: [String: String]?
        var local: [String: AnyJSON]?
        var keys: [String: PieceAction]?
        var handles: [String: PieceAction]?
        var pageScripts: [PageScript]?
        var onPageEvent: [String: PieceAction]?
        var onOpen: PieceAction?
        var onClose: PieceAction?
        var transition: String?
        var slideFrom: String?
        var scrim: String?
        var align: String?
        var scope: String?
        var clickThrough: Bool?
        var instanced: Bool?
        var presets: [Preset]?
        var provides: Provides?
        var roles: [RoleSpec]?
        var preview: [PreviewSpec]?
        var hasItems: Bool?
        var select: PieceAction?
        var drop: PieceAction?
        var merge: ContributionPolicy?
        var key: PieceAction?
        var highlight: PieceAction?
        var on: [String: PieceAction]?

        struct RoleSpec: Decodable {
            var role: String
            var prop: String?
            var equals: String?
        }

        struct PreviewSpec: Decodable {
            var prop: String?
            var equals: String?
            var kind: String?
            var state: [String: AnyJSON]?
        }

        struct Provides: Decodable {
            struct Named: Decodable { var name: String; var value: String }
            var title: String?
            var summary: String?
            var style: String?
            var timeline: Bool?
            var parts: [String]?
            var inputs: [Named]?
            var kinds: [Named]
            var fields: [Named]
            var samples: [String: AnyJSON]?
        }

        struct Preset: Decodable {
            var title: String
            var icon: String?
            var summary: String?
            var group: String?
            var props: [String: JSONValue]?
            var width: Double?
            var height: Double?
        }
    }

    static func definition(from spec: UserSpec, source: URL) throws -> ComponentDefinition {
        func fail(_ message: String) -> Error {
            NSError(domain: "Aria.Components", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard spec.name.range(of: "^[A-Z][A-Za-z0-9]*$", options: .regularExpression) != nil else {
            throw fail("name must start with a capital letter and use only letters and digits.")
        }
        guard !LayoutDocument.builtInTypes.contains(spec.name) else { throw fail("\(spec.name) is built in.") }
        guard let opensAs = OpensAs(rawValue: spec.opensAs ?? "placed") else {
            throw fail("opensAs must be \"placed\", \"overlay\", \"page\" or \"none\". For a popover, give a button a popover.")
        }
        let hasBehaviorOnly = opensAs == .nowhere
            && (!(spec.pageScripts ?? []).isEmpty || !(spec.onPageEvent ?? [:]).isEmpty
                || !(spec.keys ?? [:]).isEmpty || !(spec.handles ?? [:]).isEmpty || spec.provides != nil
                || spec.hasWorkspace == true || spec.hasArrangement == true || spec.blueprint != nil || spec.shell != nil || spec.placements != nil || spec.linkRules != nil || spec.hooks != nil || spec.publishes != nil || !(spec.on ?? [:]).isEmpty)
        guard spec.hasRender || hasBehaviorOnly else {
            throw fail("give render, a function that returns pieces.")
        }
        if spec.route != nil && opensAs != .page {
            throw fail("route only applies when opensAs is \"page\".")
        }
        var pageRoute = ""
        if opensAs == .page {
            let candidate = (spec.route ?? spec.name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard BrowserInternalPage.isValidRouteSlug(candidate) else {
                throw fail("route \"\(candidate)\" must use lowercase letters, digits and hyphens.")
            }
            guard !BrowserInternalPage.reservedRoutes.contains(candidate) else {
                throw fail("route \"\(candidate)\" is reserved for a built-in page.")
            }
            pageRoute = candidate
        }
        let activators: [Activator] = try spec.activate.map { item in
            if item.kind == "button" {
                throw fail("button() is a piece: render one, and give it an action or a popover.")
            }
            guard let kind = Activator.Kind(rawValue: item.kind) else { throw fail("unknown activator \"\(item.kind)\".") }
            var activator = Activator(kind: kind, size: item.size, icon: item.icon, label: item.label, help: item.help,
                                      keys: item.keys, closeDelay: item.closeDelay)
            if let edge = item.edge {
                guard let parsed = PanelEdge(rawValue: edge) else { throw fail("hover edge must be left, right, top or bottom.") }
                activator.edge = parsed
            }
            if opensAs == .page && (kind == .hover || kind == .when) {
                throw fail("page components open as browser tabs and only support shortcut() activators.")
            }
            if kind == .shortcut, KeyShortcut(item.keys ?? "") == nil {
                throw fail("shortcut \"\(item.keys ?? "")\" needs modifiers and one key, like \"cmd+shift+d\".")
            }
            return activator
        }
        guard activators.filter({ $0.kind == .hover }).count <= 1 else {
            throw fail("declare at most one hover; place its area as often as you like in the editor.")
        }
        var props: [PropSpec] = try spec.props.map { prop in
            let label = prop.label ?? prop.name
            switch prop.kind {
            case "number":
                let low = prop.min ?? 0, high = prop.max ?? max(low + 1, 1000)
                return PropSpec(name: prop.name, label: label, kind: .number(min: low, max: high, step: prop.step ?? 1),
                                defaultValue: prop.default ?? .number(low))
            case "choice":
                guard let options = prop.options, !options.isEmpty else { throw fail("\(prop.name) needs options.") }
                return PropSpec(name: prop.name, label: label, kind: .choice(options),
                                defaultValue: prop.default ?? .string(options[0]))
            case "toggle":
                return PropSpec(name: prop.name, label: label, kind: .toggle, defaultValue: prop.default ?? .bool(false))
            case "text":
                return PropSpec(name: prop.name, label: label, kind: .text, defaultValue: prop.default ?? .string(""))
            default:
                throw fail("\(prop.name) has unknown kind \"\(prop.kind)\".")
            }
        }
        guard Set(props.map(\.name)).count == props.count else { throw fail("prop names must be unique.") }
        let declared = Set(props.map(\.name))
        // Components draw only what they render, unless the file asks for a background.
        props += containerStyle(background: spec.background ?? "none",
                                cornerRadius: spec.cornerRadius ?? 14,
                                paddingX: spec.paddingX ?? 0, paddingY: spec.paddingY ?? 0,
                                corners: spec.corners ?? "all", border: spec.border ?? "none")
            .filter { !declared.contains($0.name) }
        let uses = Set(spec.uses ?? [])
        if let unknown = uses.subtracting(StateSection.all).sorted().first {
            throw fail("uses lists \"\(unknown)\"; it can list \(StateSection.all.sorted().joined(separator: ", ")).")
        }
        let keys: [KeyBinding] = try (spec.keys ?? [:]).sorted { $0.key < $1.key }.map { keys, action in
            guard let shortcut = KeyShortcut(keys) else {
                throw fail("keys \"\(keys)\" needs modifiers and one key, like \"cmd+shift+d\".")
            }
            return KeyBinding(keys: keys, shortcut: shortcut, action: action)
        }.filter { $0.action.kind != .command || !KeybindCommandOption.isRetired($0.action.target) }
        let pageScripts: [ComponentPageScript] = try (spec.pageScripts ?? []).enumerated().map { index, item in
            let code = item.code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty else {
                throw fail("pageScripts[\(index)] must provide non-empty code.")
            }
            let rawMatches = (item.matches ?? ComponentPageScript.defaultMatches)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let matches = rawMatches.isEmpty ? ComponentPageScript.defaultMatches : rawMatches
            let runAt: ComponentPageScriptRunAt
            if let rawRunAt = item.runAt {
                guard let parsed = ComponentPageScriptRunAt(raw: rawRunAt) else {
                    throw fail("pageScripts[\(index)].runAt must be \"document-start\" or \"document-end\".")
                }
                runAt = parsed
            } else {
                runAt = .documentEnd
            }
            let frames = (item.frames ?? "main").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard frames == "main" || frames == "all" else {
                throw fail("pageScripts[\(index)].frames must be \"main\" or \"all\".")
            }
            let scriptID = item.id?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "\(spec.name)#\(index)"
            return ComponentPageScript(
                id: scriptID,
                component: spec.name,
                matches: matches,
                runAt: runAt,
                allFrames: frames == "all",
                code: code
            )
        }
        guard let transition = ComponentTransition(rawValue: spec.transition ?? "fade") else {
            throw fail("transition must be \"fade\", \"slide\", \"scale\" or \"none\".")
        }
        var slideFrom: PanelEdge?
        if let edge = spec.slideFrom {
            guard let parsed = PanelEdge(rawValue: edge) else { throw fail("slideFrom must be left, right, top or bottom.") }
            slideFrom = parsed
        }
        var definition = ComponentDefinition(
            type: spec.name, title: spec.title ?? spec.name, icon: spec.icon ?? "square.on.square",
            summary: spec.summary ?? source.lastPathComponent, props: props, activators: activators,
            opensAs: opensAs, pageRoute: pageRoute, width: spec.width.map { CGFloat($0) }, height: spec.height.map { CGFloat($0) },
            source: source)
        definition.alwaysOpenOverride = spec.alwaysOpen
        definition.group = spec.group
        definition.uses = uses
        for (contract, range) in spec.services ?? [:] {
            guard ServiceContract.validName(contract), !range.isEmpty else { throw fail("Declare a service name and version range.") }
            definition.services[contract] = range
        }
        if spec.accepts != nil || spec.contributes != nil {
            guard spec.provides != nil, spec.accepts == nil || spec.contributes == nil,
                  !(spec.accepts ?? spec.contributes ?? "").isEmpty else {
                throw fail("A list provider can host or contribute to one named area.")
            }
        }
        if spec.hasArrangement == true {
            guard opensAs == .nowhere else { throw fail("Layout providers need opensAs none.") }
            definition.isLayoutProvider = true
        }
        if spec.hasWorkspace == true {
            guard opensAs == .nowhere, uses.contains("pages") else {
                throw fail("A workspace needs opensAs none and uses pages.")
            }
            definition.isWorkspace = true
        }
        if let node = spec.blueprint {
            guard node.isPanel, opensAs == .nowhere else { throw fail("A blueprint needs a panel root and opensAs none.") }
            try LayoutDocument(root: [node]).validate()
            definition.blueprint = node
        }
        if let shell = spec.shell {
            guard opensAs == .nowhere, !shell.id.isEmpty, shell.id != LayoutStyle.recovery.id,
                  !shell.root.isEmpty else { throw fail("A shell needs an id, opensAs none and at least one node.") }
            try shell.document.validate()
            let slots = shell.document.allNodes.compactMap(\.slot)
            guard Set(slots).count == slots.count, !slots.contains("window") else { throw fail("Shell slots must be unique.") }
            definition.shell = shell
        }
        definition.placements = spec.placements ?? []
        for (kind, template) in spec.templates ?? [:] {
            guard template.isItem, template.itemSettings.kind == kind,
                  spec.provides?.kinds.contains(where: { $0.name == kind }) == true,
                  Set(template.flattened.map(\.id)).count == template.flattened.count else {
                throw fail("Each template must be an Item of its declared kind with unique IDs.")
            }
            let wrapper = LayoutNode(id: LayoutNode.newID(), type: LayoutDocument.listType,
                                     list: ListSettings(source: .component, provider: spec.name), children: [template])
            try LayoutDocument(root: [wrapper]).validate()
            definition.templates[kind] = template
        }
        definition.accepts = spec.accepts
        definition.contributes = spec.contributes
        if spec.linkRules?["click"] != nil { throw fail("Only the active workspace can route plain clicks.") }
        if spec.linkRules != nil && !uses.contains("pages") {
            throw fail("Link rules require uses pages.")
        }
        if spec.accepts != nil, spec.provides?.kinds.contains(where: { $0.name.contains("__") }) == true {
            throw fail("A list host reserves double underscores for its contributors.")
        }
        if let channel = spec.publishes {
            guard uses.contains("pages"), channel.range(of: #"^[a-zA-Z][a-zA-Z0-9._-]*@[0-9]+$"#, options: .regularExpression) != nil else {
                throw fail("Publishing page metadata requires pages and a versioned channel.")
            }
            definition.publishes = channel
        }
        for rule in spec.hooks ?? [] {
            let domain = rule.hook.split(separator: ".").first.map(String.init)
            let required = domain == "page" || domain == "link" ? "pages" : domain ?? ""
            guard uses.contains(required), BehaviorRule.options[rule.hook]?.contains(rule.value) == true else {
                throw fail("Unknown or undeclared hook \(rule.hook) = \(rule.value).")
            }
        }
        definition.hooks = spec.hooks ?? []
        definition.priority = min(100, max(-100, spec.priority ?? 0))
        definition.linkRules = spec.linkRules ?? [:]
        definition.local = spec.local ?? [:]
        definition.keys = keys
        definition.handles = spec.handles ?? [:]
        definition.pageScripts = pageScripts
        definition.onPageEvent = spec.onPageEvent ?? [:]
        let unknownEvents = Set((spec.on ?? [:]).keys).subtracting(ComponentEvent.allNames)
        if let unknown = unknownEvents.sorted().first {
            throw fail("on lists \"\(unknown)\"; it can list \(ComponentEvent.allNames.sorted().joined(separator: ", ")).")
        }
        definition.on = spec.on ?? [:]
        definition.onOpen = spec.onOpen
        definition.onClose = spec.onClose
        definition.transition = transition
        definition.slideFrom = slideFrom
        definition.scrim = spec.scrim ?? "dim"
        definition.overlayAlign = spec.align ?? "center"
        definition.overlayScope = (spec.scope == "webview") ? "webview" : "window"
        definition.clickThrough = spec.clickThrough ?? false
        definition.roles = (spec.roles ?? []).map { ComponentRoleRule(role: $0.role, prop: $0.prop, equals: $0.equals) }
        definition.previews = (spec.preview ?? []).map { ComponentPreviewRule(prop: $0.prop, equals: $0.equals, kind: $0.kind, state: $0.state) }
        if let provides = spec.provides {
            guard spec.hasItems == true else { throw fail("provides needs items, a function that returns the rows.") }
            guard opensAs == .nowhere else { throw fail("a provider draws nothing itself, so it needs opensAs: \"none\".") }
            guard spec.instanced != true else { throw fail("a provider runs once per list, so it can't be instanced too.") }
            guard !provides.kinds.isEmpty else { throw fail("provides.kinds needs at least one kind of row.") }
            let named = "^[A-Za-z][A-Za-z0-9_-]*$"
            for (what, list) in [("kinds", provides.kinds), ("fields", provides.fields), ("inputs", provides.inputs ?? [])] {
                if let bad = list.first(where: { $0.name.range(of: named, options: .regularExpression) == nil }) {
                    throw fail("provides.\(what) has \"\(bad.name)\"; names use letters, digits, - and _.")
                }
                guard Set(list.map(\.name)).count == list.count else { throw fail("provides.\(what) names must be unique.") }
            }
            let fields = try provides.fields.map { field in
                guard let kind = ProviderSpec.FieldKind(rawValue: field.value) else {
                    throw fail("provides.fields.\(field.name) must be \"text\", \"symbol\" or \"image\".")
                }
                return ProviderSpec.Field(name: field.name, kind: kind)
            }
            let style = provides.style ?? "plain"
            guard style == "plain" || style == "card" else { throw fail("provides.style must be \"plain\" or \"card\".") }
            let extraParts = try (provides.parts ?? []).map { part -> String in
                guard ProviderSpec.allowedExtraParts.contains(part) else {
                    throw fail("provides.parts has \"\(part)\"; allowed extra parts are \(ProviderSpec.allowedExtraParts.sorted().joined(separator: ", ")).")
                }
                return part
            }
            definition.provider = ProviderSpec(
                title: provides.title ?? "\(spec.title ?? spec.name) list",
                summary: provides.summary ?? definition.summary,
                card: style == "card",
                timeline: provides.timeline ?? false,
                extraParts: extraParts,
                inputs: (provides.inputs ?? []).map { ($0.name, $0.value) },
                kinds: provides.kinds.map { ProviderSpec.Kind(id: $0.name, title: $0.value) },
                fields: fields,
                samples: provides.samples ?? [:])
            definition.onSelect = spec.select
            definition.onListDrop = spec.drop
            definition.merge = spec.merge
            definition.onKey = spec.key
            definition.onHighlight = spec.highlight
        } else if spec.hasItems == true {
            throw fail("items needs provides, which says what kinds of row and fields it gives.")
        }
        definition.instanced = spec.instanced ?? false
        if definition.instanced {
            guard opensAs == .placed else { throw fail("only placed components can be instanced.") }
            guard activators.isEmpty, keys.isEmpty, (spec.handles ?? [:]).isEmpty, pageScripts.isEmpty else {
                throw fail("an instanced component is placed many times, so it can't have activate, keys, handles or pageScripts.")
            }
        }
        definition.presets = try (spec.presets ?? []).map { preset in
            guard definition.instanced else { throw fail("presets need instanced: true.") }
            let known = Set(props.map(\.name))
            if let unknown = (preset.props ?? [:]).keys.sorted().first(where: { !known.contains($0) }) {
                throw fail("preset \"\(preset.title)\" sets \(unknown), which isn't a prop.")
            }
            return ComponentPreset(type: spec.name, title: preset.title, icon: preset.icon ?? definition.icon,
                                   summary: preset.summary ?? definition.summary, group: preset.group ?? spec.group ?? "Other",
                                   props: preset.props ?? [:], width: preset.width.map { CGFloat($0) },
                                   height: preset.height.map { CGFloat($0) })
        }
        return definition
    }

    /// One placement of an instanced component, as something with its own name: the component's
    /// definition, named "<type>#<id>" and titled after the placement.
    static func instance(_ base: ComponentDefinition, node: LayoutNode) -> ComponentDefinition {
        let props = node.props ?? [:]
        let customIcon = props["icon"]?.string?.trimmingCharacters(in: .whitespaces)
        let matchingPreset = base.presets.first { preset in
            if let title = node.title, !title.isEmpty, preset.title == title { return true }
            return !preset.props.isEmpty && preset.props.allSatisfy { key, value in
                (props[key] ?? base.props.first(where: { $0.name == key })?.defaultValue) == value
            }
        }
        let icon = (customIcon?.isEmpty == false ? customIcon : nil) ?? matchingPreset?.icon ?? base.icon
        var definition = ComponentDefinition(
            type: node.name, title: node.title ?? base.title, icon: icon, summary: matchingPreset?.summary ?? base.summary,
            group: matchingPreset?.group ?? base.group, props: base.props, activators: [], opensAs: .placed,
            width: matchingPreset?.width ?? base.width, height: matchingPreset?.height ?? base.height, source: base.source)
        definition.alwaysOpenOverride = base.alwaysOpenOverride
        definition.uses = base.uses
        definition.services = base.services
        definition.on = base.on
        definition.priority = base.priority
        definition.linkRules = base.linkRules
        definition.local = base.local
        definition.onOpen = base.onOpen
        definition.onClose = base.onClose
        definition.transition = base.transition
        definition.slideFrom = base.slideFrom
        definition.clickThrough = base.clickThrough
        definition.baseType = base.type
        definition.isNative = base.isNative
        // A native Field's close hook depends on what this placement is for.
        if base.isNative, base.type == "Field" { definition.onClose = NativeControls.fieldOnClose(base.resolved(props)) }
        return definition
    }
}

/// A shortcut written like "cmd+shift+d".
struct KeyShortcut: Hashable, Sendable {
    var command = false, shift = false, option = false, control = false
    var key: String

    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var last = parts.last else { return nil }
        // "+" can't be written after a "+", so it has a name. So does "-", for symmetry.
        last = ["plus": "+", "minus": "-", "equals": "="][last] ?? last
        guard last.count == 1 else { return nil }
        key = last
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": command = true
            case "shift": shift = true
            case "opt", "option", "alt": option = true
            case "ctrl", "control": control = true
            default: return nil
            }
        }
        guard command || control || option else { return nil }
    }

    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        return flags.contains(.command) == command && flags.contains(.shift) == shift
            && flags.contains(.option) == option && flags.contains(.control) == control
            && event.charactersIgnoringModifiers?.lowercased() == key
    }

    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key.uppercased()
    }

    /// Formats a keyDown event as a shortcut string like `"cmd+shift+d"`, or nil if unsupported.
    static func shortcutString(from event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option),
              let raw = event.charactersIgnoringModifiers?.lowercased(), raw.count == 1,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let named = ["+": "plus", "-": "minus", "=": "equals"][raw] ?? raw
        var parts: [String] = []
        if flags.contains(.control) { parts.append("ctrl") }
        if flags.contains(.option) { parts.append("opt") }
        if flags.contains(.shift) { parts.append("shift") }
        if flags.contains(.command) { parts.append("cmd") }
        parts.append(named)
        let candidate = parts.joined(separator: "+")
        return KeyShortcut(candidate) != nil ? candidate : nil
    }
}
