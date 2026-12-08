import CoreGraphics
import Foundation

/// A prop value as it appears in the layout file.
enum JSONValue: Codable, Hashable, Sendable {
    case number(Double)
    case string(String)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var number: Double? { if case .number(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }

    /// A Foundation value that WebKit can pass to JavaScript.
    var foundation: Any {
        switch self {
        case .number(let value): value
        case .string(let value): value
        case .bool(let value): value
        case .null: NSNull()
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                     ExpressibleByBooleanLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
}

/// Any JSON value: browser state, a component's own state, and the values actions carry.
enum AnyJSON: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AnyJSON])
    case object([String: AnyJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AnyJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: AnyJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var number: Double? { if case .number(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var array: [AnyJSON]? { if case .array(let value) = self { value } else { nil } }
    var object: [String: AnyJSON]? { if case .object(let value) = self { value } else { nil } }
    subscript(key: String) -> AnyJSON? { object?[key] }

    /// A Foundation value that WebKit can pass to JavaScript.
    var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        case .array(let value): value.map(\.foundation)
        case .object(let value): value.mapValues(\.foundation)
        }
    }
}

extension AnyJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral,
                   ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(arrayLiteral elements: AnyJSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, AnyJSON)...) { self = .object(Dictionary(elements) { _, last in last }) }
    init(nilLiteral: ()) { self = .null }

    init(_ value: String?) { self = value.map(AnyJSON.string) ?? .null }
    init(_ value: Double?) { self = value.map(AnyJSON.number) ?? .null }
    init(_ value: Int) { self = .number(Double(value)) }
    init(_ value: Bool) { self = .bool(value) }
}

enum PanelEdge: String, CaseIterable, Codable, Sendable {
    case left, right, top, bottom

    var vertical: Bool { self == .left || self == .right }
}

/// Where something sits in the window. Edges that have a value are pinned,
/// so it follows that edge when the window resizes, like CSS absolute positioning.
struct Placement: Codable, Equatable, Sendable {
    var left: Double?
    var top: Double?
    var right: Double?
    var bottom: Double?
    var width: Double?
    var height: Double?
    /// Fill the gap between the WebView and this window edge.
    var attach: PanelEdge?

    var isEmpty: Bool { self == Placement() }

    func pinned(_ edge: PanelEdge) -> Bool {
        switch edge {
        case .left: left != nil
        case .right: right != nil
        case .top: top != nil
        case .bottom: bottom != nil
        }
    }

    /// Resolves the placement inside `area`.
    func rect(in area: CGRect, natural: CGSize) -> CGRect {
        func axis(_ start: Double?, _ length: Double?, _ end: Double?, from low: CGFloat, to high: CGFloat,
                  natural: CGFloat) -> (CGFloat, CGFloat) {
            switch (start, end) {
            case let (start?, end?): return (low + start, max(0, high - low - start - end))
            case let (start?, nil): return (low + start, length ?? natural)
            case let (nil, end?): let size = length ?? natural; return (high - end - size, size)
            case (nil, nil): let size = length ?? natural; return ((low + high - size) / 2, size)
            }
        }
        let x = axis(left, width, right, from: area.minX, to: area.maxX, natural: natural.width)
        let y = axis(top, height, bottom, from: area.minY, to: area.maxY, natural: natural.height)
        return CGRect(x: x.0, y: y.0, width: max(0, x.1), height: max(0, y.1))
    }

    /// Places it at `rect` while keeping which edges are pinned.
    /// With no pins at all, it is pinned to the top-left corner.
    mutating func place(_ rect: CGRect, in area: CGRect, pins: Set<PanelEdge>? = nil) {
        var pins = pins ?? Set(PanelEdge.allCases.filter(pinned))
        if !pins.contains(.left) && !pins.contains(.right) { pins.insert(.left) }
        if !pins.contains(.top) && !pins.contains(.bottom) { pins.insert(.top) }
        left = pins.contains(.left) ? (rect.minX - area.minX).rounded() : nil
        right = pins.contains(.right) ? (area.maxX - rect.maxX).rounded() : nil
        top = pins.contains(.top) ? (rect.minY - area.minY).rounded() : nil
        bottom = pins.contains(.bottom) ? (area.maxY - rect.maxY).rounded() : nil
        width = pins.contains(.left) && pins.contains(.right) ? nil : rect.width.rounded()
        height = pins.contains(.top) && pins.contains(.bottom) ? nil : rect.height.rounded()
        attach = nil
    }
}

/// How a panel looks, how it appears, and what opens it. A panel is a box placed in the window
/// that holds components, each placed freely inside it.
struct PanelSettings: Codable, Equatable, Sendable {
    /// What opens a panel that isn't always showing. A panel can have several.
    enum Trigger: String, Codable, CaseIterable, Sendable {
        /// Hover zones placed inside the panel. It stays open while the pointer is over it.
        case hover
        /// Buttons placed anywhere outside the panel.
        case button
        /// The shortcuts in `keybinds`.
        case keybind
    }

    enum Animation: String, Codable, CaseIterable, Sendable {
        case none
        /// Slides in from `slideFrom` by its own width or height.
        case slide
    }

    /// How a panel inside the WebView attaches to web page content. Nil for ordinary window panels.
    /// Open value type supporting built-in anchors (`field`, `video`, `page`) plus any custom anchor
    /// dynamically registered by a detector add-on via `defineAddon({ anchors: ... })`.
    struct PageAnchor: RawRepresentable, Codable, Hashable, Sendable {
        let rawValue: String

        /// Hangs above or below the focused sign-in field.
        static let field = PageAnchor(rawValue: "field")
        /// Tracks the nearest corner of the hovered video.
        static let video = PageAnchor(rawValue: "video")
        /// Pinned over the page itself.
        static let page = PageAnchor(rawValue: "page")

        static func custom(_ id: String) -> PageAnchor { PageAnchor(rawValue: id) }

        init(rawValue: String) {
            self.rawValue = rawValue
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.rawValue = try container.decode(String.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    /// Its name in the editor.
    var title = "Panel"
    /// "glass", "solid" or "none".
    var background = "glass"
    var cornerRadius: Double = 14
    /// "all", or the edge whose two corners are rounded.
    var corners = "all"
    /// "none", "outline", or one edge for a hairline along it.
    var border = "none"

    /// Shown all the time. Otherwise it opens by its triggers, or when a component or command opens it.
    var alwaysShowing = true
    var triggers: Set<Trigger> = []
    /// Shortcuts that open and close it, like "cmd+shift+s", when `triggers` has `.keybind`. When a
    /// component inside it binds the same keys, they open it and then run the component's binding.
    var keybinds: [String] = []
    /// The SF Symbol its buttons show.
    var icon: String?
    /// How long it stays open after the pointer leaves it, in seconds, when a hover zone opened it.
    var closeDelay: Double?
    /// Closes it after it has been open this many seconds with the pointer not over it. Opening it
    /// again while it's open starts the count over.
    var closeAfter: Double?
    /// Clicks go through it to whatever is below, for a panel that only shows information.
    var clickThrough = false

    var animation: Animation = .slide
    /// The edge it slides in from. Nil uses the window edge it sits nearest.
    var slideFrom: PanelEdge?
    /// When placed inside the WebView, what page element the panel anchors to.
    var anchor: PageAnchor?

    static let defaultIcon = "rectangle.expand.vertical"

    init(title: String = "Panel") {
        self.title = title
    }

    /// Whether `trigger` opens it right now.
    func opens(by trigger: Trigger) -> Bool { !alwaysShowing && triggers.contains(trigger) }

    private enum CodingKeys: String, CodingKey {
        case title, background, cornerRadius, corners, border
        case alwaysShowing, triggers, keybinds, icon, closeDelay, closeAfter, clickThrough, animation, slideFrom, anchor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Panel"
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? "glass"
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 14
        corners = try c.decodeIfPresent(String.self, forKey: .corners) ?? "all"
        border = try c.decodeIfPresent(String.self, forKey: .border) ?? "none"
        alwaysShowing = try c.decodeIfPresent(Bool.self, forKey: .alwaysShowing) ?? true
        triggers = Set(try c.decodeIfPresent([Trigger].self, forKey: .triggers) ?? [])
        keybinds = try c.decodeIfPresent([String].self, forKey: .keybinds) ?? []
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        closeDelay = try c.decodeIfPresent(Double.self, forKey: .closeDelay)
        closeAfter = try c.decodeIfPresent(Double.self, forKey: .closeAfter)
        clickThrough = try c.decodeIfPresent(Bool.self, forKey: .clickThrough) ?? false
        animation = try c.decodeIfPresent(Animation.self, forKey: .animation) ?? .slide
        slideFrom = try c.decodeIfPresent(PanelEdge.self, forKey: .slideFrom)
        anchor = try c.decodeIfPresent(PageAnchor.self, forKey: .anchor)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(background, forKey: .background)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(corners, forKey: .corners)
        try c.encode(border, forKey: .border)
        try c.encode(alwaysShowing, forKey: .alwaysShowing)
        // In a fixed order, so saving doesn't reshuffle the file.
        let triggers = Trigger.allCases.filter(self.triggers.contains)
        if !triggers.isEmpty { try c.encode(triggers, forKey: .triggers) }
        if !keybinds.isEmpty { try c.encode(keybinds, forKey: .keybinds) }
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(closeDelay, forKey: .closeDelay)
        try c.encodeIfPresent(closeAfter, forKey: .closeAfter)
        if clickThrough { try c.encode(clickThrough, forKey: .clickThrough) }
        try c.encode(animation, forKey: .animation)
        try c.encodeIfPresent(slideFrom, forKey: .slideFrom)
        try c.encodeIfPresent(anchor, forKey: .anchor)
    }
}

/// What a list shows. Each source has its own kinds of item, and parts that only make sense inside them,
/// like a download's progress bar. A `.component` list shows what a component file provides: its
/// `ListSettings.provider` declares the list's kinds and fields (see `ProviderSpec`).
enum ListSource: String, Codable, CaseIterable, Sendable {
    /// Downloads, permission requests, page dialogs, sign-in requests and `sdk.notices.show`, as cards.
    case notices
    /// Every download, newest first.
    case downloads
    /// Rows a component file's `items` provides, like Suggestions ranking what's typed into the address.
    case component
    /// Open tabs, in order.
    case tabs
    /// Bookmarks, in order.
    case bookmarks
    /// Recently visited pages, newest first.
    case history
    /// Browser profiles.
    case profiles
    /// Saved logins and passkeys under the sign-in field being typed in, a strong password on sign-up forms,
    /// and a link to the saved passwords. Only in the page content layout.
    case autofill
    /// The video under the pointer, as one row whose parts change its speed. Only in the page content layout.
    case video

    /// Unified schema descriptor shared across built-in sources so kinds, titles, fields, parts,
    /// card styling and timeline flags come from one table rather than parallel switches.
    struct Schema: Sendable {
        var title: String
        var icon: String
        var summary: String
        var isCard: Bool = false
        var badgesIcon: Bool = false
        var isTimeline: Bool = false
        var kinds: [ProviderSpec.Kind]
        var fallbackKind: String
        var fields: [ProviderSpec.Field]
        var defaultParts: [String]
        var kindParts: [String: [String]] = [:]

        var providerSpec: ProviderSpec {
            ProviderSpec(title: title, summary: summary, card: isCard, timeline: isTimeline, kinds: kinds, fields: fields)
        }
    }

    private static let schemas: [ListSource: Schema] = {
        func text(_ names: String...) -> [ProviderSpec.Field] { names.map { .init(name: $0, kind: .text) } }
        let icon = ProviderSpec.Field(name: "icon", kind: .symbol)
        let favicon = ProviderSpec.Field(name: "favicon", kind: .image)
        func k(_ pairs: (String, String)...) -> [ProviderSpec.Kind] { pairs.map { .init(id: $0.0, title: $0.1) } }
        return [
            .notices: Schema(
                title: "Notification list", icon: "bell",
                summary: "Downloads, permission requests, page dialogs and notices from components, as cards that stack up.",
                isCard: true, isTimeline: true,
                kinds: k(("download", "Download card"), ("permission", "Permission card"), ("dialog", "Dialog card"), ("login", "Sign-in card"), ("custom", "Notice card")),
                fallbackKind: "custom",
                fields: text("title", "message", "source") + [icon],
                defaultParts: ["ItemIcon", "ItemSource", "ItemTitle", "ItemMessage", "ItemActions", "ItemDismiss"],
                kindParts: [
                    "download": ["ItemIcon", "ItemSource", "ItemTitle", "ItemMessage", "ItemProgress", "ItemActions", "ItemDismiss"],
                    "dialog": ["ItemIcon", "ItemSource", "ItemTitle", "ItemMessage", "ItemField", "ItemActions", "ItemDismiss"],
                    "login": ["ItemIcon", "ItemSource", "ItemTitle", "ItemMessage", "ItemField", "ItemActions", "ItemDismiss"],
                ]
            ),
            .downloads: Schema(
                title: "Downloads list", icon: "arrow.down.circle",
                summary: "Every download, with its progress.",
                isCard: true, isTimeline: true,
                kinds: k(("download", "Download")), fallbackKind: "download",
                fields: text("title", "message") + [icon],
                defaultParts: ["ItemIcon", "ItemTitle", "ItemMessage", "ItemProgress", "ItemActions"]
            ),
            .component: Schema(
                title: "Provided list", icon: "list.bullet.rectangle",
                summary: "Rows a component file provides.",
                kinds: [], fallbackKind: "", fields: [],
                defaultParts: ItemPartField.providerParts + ["ItemActions", "ItemDismiss", "ItemProgress"]
            ),
            .tabs: Schema(
                title: "Tab list", icon: "rectangle.stack",
                summary: "Open tabs. Drag one to move it, or onto a bookmark list to bookmark it.",
                kinds: k(("tab", "Tab")), fallbackKind: "tab",
                fields: text("title", "message") + [icon, favicon],
                defaultParts: ["ItemFavicon", "ItemTitle", "ItemMessage", "ItemIcon", "ItemDismiss"]
            ),
            .bookmarks: Schema(
                title: "Bookmark list", icon: "bookmark",
                summary: "Bookmarks. Drop a tab on it to bookmark the tab.",
                kinds: k(("bookmark", "Bookmark")), fallbackKind: "bookmark",
                fields: text("title", "message") + [favicon],
                defaultParts: ["ItemFavicon", "ItemTitle", "ItemMessage", "ItemDismiss"]
            ),
            .history: Schema(
                title: "History list", icon: "clock.arrow.circlepath",
                summary: "Recently visited pages, newest first.",
                isTimeline: true,
                kinds: k(("visit", "Visit")), fallbackKind: "visit",
                fields: text("title", "message", "badge") + [favicon],
                defaultParts: ["ItemFavicon", "ItemTitle", "ItemMessage", "ItemBadge"]
            ),
            .profiles: Schema(
                title: "Profile list", icon: "person.2",
                summary: "Browser profiles. Click one to switch to it.",
                kinds: k(("profile", "Profile")), fallbackKind: "profile",
                fields: text("title") + [icon],
                defaultParts: ["ItemIcon", "ItemTitle"]
            ),
            .autofill: Schema(
                title: "Autofill list", icon: "key",
                summary: "Saved logins and passkeys for the field you click, or a strong password on a sign-up form. The arrow keys move through it.",
                isCard: true, badgesIcon: true,
                kinds: k(("login", "Saved login"), ("passkey", "Passkey"), ("generate", "Strong password"), ("manage", "Passwords link")),
                fallbackKind: "login",
                fields: text("title", "message") + [icon],
                defaultParts: ["ItemIcon", "ItemTitle", "ItemMessage"],
                kindParts: ["manage": ["ItemIcon", "ItemTitle"]]
            ),
            .video: Schema(
                title: "Video control", icon: "play.rectangle",
                summary: "The video under the pointer. Its parts slow it down, speed it up, skip and pop it out.",
                kinds: k(("video", "Video")), fallbackKind: "video",
                fields: [],
                defaultParts: LayoutDocument.videoPartTypes
            ),
        ]
    }()

    var schema: Schema { Self.schemas[self]! }
    /// This source represented as a `ProviderSpec`, sharing the same descriptor shape as JS providers.
    var spec: ProviderSpec { schema.providerSpec }

    /// Lists that show over web pages, laid out inside the WebView rather than the window chrome.
    var isPageContent: Bool { self == .autofill || self == .video }

    var title: String { schema.title }
    var icon: String { schema.icon }
    var summary: String { schema.summary }
    var isCard: Bool { schema.isCard }
    var badgesIcon: Bool { schema.badgesIcon }
    /// Whether items come and go over time, so the list can put the newest first or last.
    var isTimeline: Bool { schema.isTimeline }
    /// Its kinds of item. Every list has one item for each. A provider declares its own.
    var kinds: [String] { schema.kinds.map(\.id) }
    /// The kind an item of no known kind is drawn as.
    var fallbackKind: String { schema.fallbackKind }

    func title(of kind: String) -> String {
        schema.kinds.first { $0.id == kind }?.title ?? schema.kinds.first { $0.id == fallbackKind }?.title ?? kind
    }

    /// The parts an item of `kind` can hold, in the order the library lists them.
    func parts(for kind: String, provider: ProviderSpec? = nil) -> [String] {
        if self == .component, let provider { return provider.allParts }
        return schema.kindParts[kind] ?? schema.defaultParts
    }

    /// The name a list of this source opens and closes by. Opening it opens the panels around every such list.
    /// A provided list goes by its provider's name instead: see `ListSettings.name`.
    var name: String { LayoutDocument.listPrefix + rawValue }

    /// The fields its rows carry for parts to show. A provider declares its own.
    var fields: [ProviderSpec.Field] { schema.fields }
}

/// Which of a row's fields a part shows. Parts that show text, a symbol or an image read the field their
/// `field` prop names, or the one they're named for, so a provider's rows can put anything in any part.
enum ItemPartField {
    /// The parts a provided list's items can hold: those that show one of the row's fields.
    static let providerParts = ["ItemFavicon", "ItemIcon", "ItemTitle", "ItemMessage", "ItemBadge", "ItemSource"]

    /// What kind of field a part shows, and the one it shows unless it names another.
    static func binding(of type: String) -> (kind: ProviderSpec.FieldKind, field: String)? {
        switch type {
        case "ItemTitle": (.text, "title")
        case "ItemMessage": (.text, "message")
        case "ItemBadge": (.text, "badge")
        case "ItemSource": (.text, "source")
        case "ItemIcon": (.symbol, "icon")
        case "ItemFavicon": (.image, "favicon")
        default: nil
        }
    }

    /// The field a placed part shows.
    static func field(of part: LayoutNode) -> String? {
        guard let binding = binding(of: part.type) else { return nil }
        return part.props?["field"]?.string?.nonEmpty ?? binding.field
    }
}

/// How a list stacks what it shows. A list is placed like anything else; its placed frame is the most
/// it grows to, and it takes only as much as its items and sections need.
struct ListSettings: Codable, Equatable, Sendable {
    enum Grow: String, Codable, CaseIterable, Sendable {
        /// Its top edge stays put and it grows down.
        case down
        /// Its bottom edge stays put and it grows up.
        case up
        /// Its left edge stays put and it grows right, in one row, like a tab strip.
        case right
    }

    var source: ListSource = .notices
    /// For a `.component` list, the component whose `items` it shows.
    var provider: String?
    /// For a provided list, the input each of its provider's inputs reads, by the provider's name for it,
    /// where it differs from the provider's own choice.
    var inputs: [String: String] = [:]
    var grow: Grow = .down
    /// Items side by side in a column that grows down or up, like a grid of bookmarks.
    var columns = 1
    /// The newest item comes first. Otherwise it comes last. Only for sources where items come and go.
    var newestFirst = true
    var spacing: Double = 8
    /// The most items it shows at once. Older ones wait until a newer one goes.
    var limit = 4
    var padding: Double = 0
    /// "glass", "solid" or "none".
    var background = "none"
    var cornerRadius: Double = 14
    /// "none" or "outline".
    var border = "none"
    var animation: PanelSettings.Animation = .slide
    /// The edge a new item slides in from. Nil uses the edge that stays put.
    var slideFrom: PanelEdge?

    init(source: ListSource = .notices, provider: String? = nil) {
        self.source = source
        self.provider = source == .component ? provider : nil
    }

    /// The name it opens and closes by: "list:<source>", or "list:<Provider>" for a provided list.
    var name: String {
        source == .component ? LayoutDocument.listPrefix + (provider ?? "") : source.name
    }

    var isRow: Bool { grow == .right }
    /// How many items sit side by side.
    var perLine: Int { isRow ? 1 : max(1, columns) }

    /// The edge that stays put as it grows.
    var anchor: PanelEdge {
        switch grow {
        case .down: .top
        case .up: .bottom
        case .right: .left
        }
    }

    private enum CodingKeys: String, CodingKey {
        case source, provider, inputs, grow, columns, newestFirst, spacing, limit, padding, background, cornerRadius, border
        case animation, slideFrom
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(String.self, forKey: .source) ?? ListSource.notices.rawValue
        if raw == "suggestions" {
            // Layout v14 and before: the suggestions list Aria drew from the Suggestions component.
            source = .component
            provider = "Suggestions"
        } else {
            guard let parsed = ListSource(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .source, in: c, debugDescription: "Unknown list source \(raw).")
            }
            source = parsed
            provider = parsed == .component ? try c.decodeIfPresent(String.self, forKey: .provider) : nil
        }
        inputs = try c.decodeIfPresent([String: String].self, forKey: .inputs) ?? [:]
        grow = try c.decodeIfPresent(Grow.self, forKey: .grow) ?? .down
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? 1
        newestFirst = try c.decodeIfPresent(Bool.self, forKey: .newestFirst) ?? true
        spacing = try c.decodeIfPresent(Double.self, forKey: .spacing) ?? 8
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 4
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? 0
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? "none"
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 14
        border = try c.decodeIfPresent(String.self, forKey: .border) ?? "none"
        animation = try c.decodeIfPresent(PanelSettings.Animation.self, forKey: .animation) ?? .slide
        slideFrom = try c.decodeIfPresent(PanelEdge.self, forKey: .slideFrom)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(provider, forKey: .provider)
        if !inputs.isEmpty { try c.encode(inputs, forKey: .inputs) }
        try c.encode(grow, forKey: .grow)
        if columns != 1 { try c.encode(columns, forKey: .columns) }
        try c.encode(newestFirst, forKey: .newestFirst)
        try c.encode(spacing, forKey: .spacing)
        try c.encode(limit, forKey: .limit)
        try c.encode(padding, forKey: .padding)
        try c.encode(background, forKey: .background)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(border, forKey: .border)
        try c.encode(animation, forKey: .animation)
        try c.encodeIfPresent(slideFrom, forKey: .slideFrom)
    }
}

/// One kind of item in a list: how it looks, and where its parts sit. Across the list it takes the list's
/// size, or a column's in a grid.
struct ItemSettings: Codable, Equatable, Sendable {
    /// One of its list source's `kinds`.
    var kind = "custom"
    /// Its size along the list: its height in a list that grows down or up, its width in one that grows right.
    var height: Double = 72
    /// "glass", "solid", "subtle" (a light tint) or "none".
    var background = "glass"
    var cornerRadius: Double = 18
    /// "none" or "outline".
    var border = "outline"

    init(kind: String, height: Double, background: String = "glass", cornerRadius: Double = 18, border: String = "outline") {
        self.kind = kind
        self.height = height
        self.background = background
        self.cornerRadius = cornerRadius
        self.border = border
    }

    private enum CodingKeys: String, CodingKey { case kind, height, background, cornerRadius, border }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "custom"
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 72
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? "glass"
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 18
        border = try c.decodeIfPresent(String.self, forKey: .border) ?? "outline"
    }
}

/// A part of a list that isn't one of its items, like a header, a footer or what it shows when it's empty.
struct SectionSettings: Codable, Equatable, Sendable {
    enum Show: String, Codable, CaseIterable, Sendable {
        case always
        /// Only while the list has no items, like "No downloads yet".
        case empty
        /// Only while the list has items, like a "Clear all" button.
        case items
    }

    enum Position: String, Codable, CaseIterable, Sendable {
        case above, below
    }

    var show: Show = .always
    var position: Position = .above
    var height: Double = 40

    init(show: Show = .always, position: Position = .above, height: Double = 40) {
        self.show = show
        self.position = position
        self.height = height
    }

    func shows(hasItems: Bool) -> Bool {
        switch show {
        case .always: true
        case .empty: !hasItems
        case .items: hasItems
        }
    }

    /// Its name in the editor, from where and when it shows.
    var title: String {
        switch (show, position) {
        case (.always, .above): "Header"
        case (.always, .below): "Footer"
        case (.empty, _): "Empty state"
        case (.items, .above): "Header (with items)"
        case (.items, .below): "Footer (with items)"
        }
    }

    private enum CodingKeys: String, CodingKey { case show, position, height }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = try c.decodeIfPresent(Show.self, forKey: .show) ?? .always
        position = try c.decodeIfPresent(Position.self, forKey: .position) ?? .above
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 40
    }
}

/// One thing placed in the window or inside a panel: the WebView, the traffic lights,
/// a panel, a component, or a hover area that opens a component or panel.
struct LayoutNode: Codable, Equatable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable {
        /// The thing itself.
        case view
        /// An invisible area that opens a component or panel while the pointer is over it.
        case hover
        case button
    }

    var id: String
    /// "WebView", "TrafficLights", "Panel", or the name of a component. A hover area
    /// names what it opens: a component, or a panel as "panel:<id>".
    var type: String
    var role: Role = .view
    /// Where it sits in the window, or in the panel that holds it.
    var layout = Placement()
    /// A panel's look and what opens it.
    var panel: PanelSettings?
    /// How a list stacks what it shows.
    var list: ListSettings?
    /// An item's kind, size and look.
    var item: ItemSettings?
    /// When and where a list's section shows.
    var section: SectionSettings?
    /// What a panel holds, each placed freely inside it; a list's items and sections, in order; or
    /// what an item or section holds, placed freely inside it. Later ones draw on top.
    var children: [LayoutNode] = []
    /// This placement's own settings, for a component that's placed many times with different
    /// settings, like a Button. Having them makes it an instance, named "<type>#<id>", that renders
    /// and keeps its own state apart from the component's other placements.
    var props: [String: JSONValue]?
    /// Its name in Layers, like "Back" for a Button set up to go back.
    var title: String?
    /// The list row a component inside an item is drawn for. Never saved: each row of a list draws the
    /// item's components again, under names of their own, so each can show its row.
    var row: String?

    init(id: String = LayoutNode.newID(), type: String, role: Role = .view, layout: Placement = Placement(),
         panel: PanelSettings? = nil, list: ListSettings? = nil, item: ItemSettings? = nil,
         section: SectionSettings? = nil, children: [LayoutNode] = [], props: [String: JSONValue]? = nil,
         title: String? = nil) {
        self.id = id
        self.type = type
        self.role = role
        self.layout = layout
        self.panel = panel
        self.list = list
        self.item = item
        self.section = section
        self.children = children
        self.props = props
        self.title = title
    }

    static func newID() -> String { UUID().uuidString.prefix(8).lowercased() }

    private enum CodingKeys: String, CodingKey { case id, type, role, title, layout, props, panel, list, item, section, children }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        role = try container.decodeIfPresent(Role.self, forKey: .role) ?? .view
        layout = try container.decodeIfPresent(Placement.self, forKey: .layout) ?? Placement()
        panel = try container.decodeIfPresent(PanelSettings.self, forKey: .panel)
        list = try container.decodeIfPresent(ListSettings.self, forKey: .list)
        item = try container.decodeIfPresent(ItemSettings.self, forKey: .item)
        section = try container.decodeIfPresent(SectionSettings.self, forKey: .section)
        children = try container.decodeIfPresent([LayoutNode].self, forKey: .children) ?? []
        props = try container.decodeIfPresent([String: JSONValue].self, forKey: .props)
        title = try container.decodeIfPresent(String.self, forKey: .title)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(type, forKey: .type)
        if role != .view { try container.encode(role, forKey: .role) }
        try container.encodeIfPresent(title, forKey: .title)
        if !layout.isEmpty { try container.encode(layout, forKey: .layout) }
        try container.encodeIfPresent(props, forKey: .props)
        try container.encodeIfPresent(panel, forKey: .panel)
        try container.encodeIfPresent(list, forKey: .list)
        try container.encodeIfPresent(item, forKey: .item)
        try container.encodeIfPresent(section, forKey: .section)
        if !children.isEmpty { try container.encode(children, forKey: .children) }
    }

    var isPanel: Bool { type == LayoutDocument.panelType }
    var isList: Bool { type == LayoutDocument.listType }
    var isItem: Bool { type == LayoutDocument.itemType }
    var isSection: Bool { type == LayoutDocument.sectionType }
    var isItemPart: Bool { LayoutDocument.itemPartTypes.contains(type) }
    /// Sits in a list's stack, so it's sized there rather than placed.
    var isStacked: Bool { isItem || isSection }
    /// Panels, lists, items, sections and the WebView (which holds anchored page-overlay panels) hold children.
    var holdsChildren: Bool { isPanel || isList || isItem || isSection || type == LayoutDocument.webViewType }
    var panelKey: String { LayoutDocument.panelName(id) }
    /// The panel a hover zone or button opens.
    var triggerOwnerID: String? { role == .view ? nil : LayoutDocument.panelID(type) }

    /// The name it opens and closes by: a component's name, "panel:<id>" for a panel, "list:<source>"
    /// for a list, or "<type>#<id>" for an instance. A hover area's name is what it opens.
    var name: String {
        let base: String
        if isPanel { base = LayoutDocument.panelName(id) }
        else if isList { base = listSettings.name }
        else if isInstance { base = LayoutDocument.instanceName(type, id) }
        else { base = type }
        return row.map { LayoutDocument.rowName(base, $0) } ?? base
    }

    /// Its id, and the row it's drawn for, so each row's copy keeps its own focus and hover.
    var key: String { row.map { "\(id)@\($0)" } ?? id }

    /// For a list: the item that draws `data`, the one for its kind, else the source's fallback, else the first.
    func item(for data: AnyJSON) -> LayoutNode? {
        let items = children.filter(\.isItem)
        let source = listSettings.source
        let kind = data["kind"]?.string ?? source.fallbackKind
        return items.first { $0.itemSettings.kind == kind }
            ?? items.first { $0.itemSettings.kind == source.fallbackKind }
            ?? items.first
    }

    /// Placed with settings of its own, apart from the component's other placements.
    var isInstance: Bool { props != nil && role == .view && !LayoutDocument.builtInTypes.contains(type) }

    /// A panel's settings, with defaults when the file left them out.
    var settings: PanelSettings { panel ?? PanelSettings() }
    var listSettings: ListSettings { list ?? ListSettings() }
    var itemSettings: ItemSettings { item ?? ItemSettings(kind: "custom", height: 72) }
    var sectionSettings: SectionSettings { section ?? SectionSettings() }

    /// This node and everything inside it, depth first.
    var flattened: [LayoutNode] {
        [self] + children.flatMap(\.flattened)
    }
}

struct LayoutDocument: Codable, Equatable, Sendable {
    static let currentVersion = 17
    static let webViewType = "WebView"
    static let trafficLightsType = "TrafficLights"
    static let panelType = "Panel"
    static let listType = "ItemList"
    static let itemType = "Item"
    static let sectionType = "Section"
    /// What an item is made of. Each shows one thing about what the item is for; `ListSource.parts`
    /// says which go in which kind of item.
    static let itemPartTypes: Set<String> = Set([
        "ItemIcon", "ItemFavicon", "ItemSource", "ItemTitle", "ItemMessage", "ItemBadge", "ItemProgress", "ItemActions",
        "ItemDismiss", "ItemField",
    ]).union(videoPartTypes)
    /// A video control's parts, in the order the library lists them.
    static let videoPartTypes = ["ItemSlower", "ItemSpeed", "ItemFaster", "ItemPictureInPicture", "ItemSkipBack", "ItemSkipForward"]
    private static let panelPrefix = "panel:"
    static let listPrefix = "list:"

    /// The name a panel opens and closes by.
    static func panelName(_ id: String) -> String { panelPrefix + id }

    /// The panel id in a name made by `panelName`.
    static func panelID(_ name: String) -> String? {
        name.hasPrefix(panelPrefix) ? String(name.dropFirst(panelPrefix.count)) : nil
    }

    /// The name of one placement of a component that has settings of its own.
    static func instanceName(_ type: String, _ id: String) -> String { "\(type)#\(id)" }

    /// The component type and node id in a name made by `instanceName`.
    static func instance(_ name: String) -> (type: String, id: String)? {
        let name = rowBase(name)
        guard let mark = name.firstIndex(of: "#") else { return nil }
        return (String(name[..<mark]), String(name[name.index(after: mark)...]))
    }

    /// The name a component inside a list item renders under for one row: "<name>@<row id>".
    static func rowName(_ name: String, _ row: String) -> String { "\(name)@\(row)" }

    /// A row's name without its row: the component, or instance, it's a copy of.
    static func rowBase(_ name: String) -> String {
        name.firstIndex(of: "@").map { String(name[..<$0]) } ?? name
    }

    /// The component a name renders: the type of an instance, or the name itself.
    static func baseType(_ name: String) -> String { instance(name)?.type ?? rowBase(name) }

    /// Types Aria draws itself, with no component file.
    static let builtInTypes: Set<String> = Set([webViewType, trafficLightsType, panelType, listType, itemType, sectionType])
        .union(itemPartTypes)

    var version = currentVersion
    /// Everything placed directly in the window. Later nodes draw on top.
    var root: [LayoutNode]
    /// Prop values set in the editor, by component name. Instances keep theirs on their node.
    var props: [String: [String: JSONValue]] = [:]

    init(root: [LayoutNode], props: [String: [String: JSONValue]] = [:]) {
        self.root = root
        self.props = props
    }

    private enum CodingKeys: String, CodingKey { case version, root, props }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        root = try container.decode([LayoutNode].self, forKey: .root)
        props = try container.decodeIfPresent([String: [String: JSONValue]].self, forKey: .props) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(root, forKey: .root)
        let set = props.filter { !$0.value.isEmpty }
        if !set.isEmpty { try container.encode(set, forKey: .props) }
    }

    static func read(from url: URL) throws -> Self {
        let document = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try document.validate()
        return document
    }

    /// The versions `migrated()` brings up to date.
    static let migratableVersions: Set<Int> = [14, 15, 16]

    /// The layout in the current version's format, or nil when it's from a version Aria can't bring forward.
    /// - v14 → v15: `list:suggestions` becomes the `Suggestions` component provider (`list:Suggestions`).
    /// - v15 → v16: page overlays (autofill, video control) live directly inside `WebView.children` in
    ///   `ui-config.json` with `PanelSettings.anchor`, eliminating the separate `page-content.json` file.
    /// - v16 → v17: a clear panel's outline moves onto the list it holds. The list only grows as tall as
    ///   its rows, so an outline on the panel drew the panel's whole frame around empty space.
    func migrated(pageContent: LayoutDocument? = nil) -> LayoutDocument? {
        guard version != Self.currentVersion else { return self }
        guard Self.migratableVersions.contains(version) else { return nil }
        var result = self
        result.version = Self.currentVersion
        for node in allNodes where node.props?["linked"]?.string == "list:suggestions" {
            result.update(node.id) { $0.props?["linked"] = .string("list:Suggestions") }
        }
        if let web = result.webView, web.children.isEmpty {
            let panels = PageContentLayout.normalizedPanels(from: pageContent?.root ?? PageContentLayout.defaultPanels)
            result.update(web.id) { $0.children = panels }
        }
        for panel in allNodes where panel.panel?.background == "none" && panel.panel?.border == "outline" {
            let shown = panel.children.filter { $0.role != .hover }
            guard shown.count == 1, let list = shown.first?.list, list.background != "none", list.border == "none" else { continue }
            result.update(panel.id) { $0.panel?.border = "none" }
            result.update(shown[0].id) { $0.list?.border = "outline" }
        }
        return result
    }

    var webView: LayoutNode? { root.first { $0.type == Self.webViewType } }

    var trafficLights: LayoutNode? { allNodes.first { $0.type == Self.trafficLightsType } }

    /// Everything placed, including what sits inside panels and WebView page overlays.
    var allNodes: [LayoutNode] { root.flatMap(\.flattened) }

    /// Window chrome panels (excludes page overlay panels living inside `WebView.children`).
    var panels: [LayoutNode] {
        root.filter { $0.type != Self.webViewType }.flatMap(\.flattened).filter(\.isPanel)
    }

    /// Overlay panels living inside the WebView (autofill, video control, or custom page-anchored panels).
    var pagePanels: [LayoutNode] { webView?.children.filter(\.isPanel) ?? [] }

    /// A document view of `WebView.children` with the shared `props`, for rendering overlays over pages.
    var pageOverlayDocument: LayoutDocument { LayoutDocument(root: pagePanels, props: props) }

    /// Where a component or panel is placed, by the name it opens by.
    func view(of name: String) -> LayoutNode? {
        allNodes.first { $0.name == name && $0.role == .view }
    }

    func nodes(of type: String) -> [LayoutNode] { allNodes.filter { $0.type == type } }

    /// Whether the component named `component` is placed inside the panel named `panel` (see `panelName`).
    func places(_ component: String, inside panel: String) -> Bool {
        guard let id = Self.panelID(panel), let node = node(id) else { return false }
        return node.flattened.dropFirst().contains { $0.role == .view && $0.name == component }
    }

    /// Searches without building `allNodes`, since the editor asks many times while something is dragged.
    func node(_ id: String) -> LayoutNode? {
        func find(_ nodes: [LayoutNode]) -> LayoutNode? {
            for node in nodes {
                if node.id == id { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(root)
    }

    func props(of type: String) -> [String: JSONValue] { props[type] ?? [:] }

    /// The panel, list, item or section holding `id`, or nil when it sits directly in the window.
    func parent(of id: String) -> LayoutNode? {
        func find(_ nodes: [LayoutNode]) -> LayoutNode? {
            for node in nodes {
                if node.children.contains(where: { $0.id == id }) { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(root)
    }

    /// The panels around `id`, outermost first.
    func ancestors(of id: String) -> [LayoutNode] {
        guard let parent = parent(of: id) else { return [] }
        return ancestors(of: parent.id) + [parent]
    }

    /// The node placed directly in the window that holds `id`, or `id` itself.
    func host(of id: String) -> LayoutNode? {
        root.first { $0.flattened.contains { $0.id == id } }
    }

    /// What a panel holds, or what sits directly in the window when `parent` is nil.
    func children(of parent: String?) -> [LayoutNode] {
        guard let parent else { return root }
        return node(parent)?.children ?? []
    }

    func triggers(of owner: LayoutNode) -> [LayoutNode] {
        allNodes.filter { $0.triggerOwnerID == owner.id }
    }

    /// Whether a hover zone or button opens its panel right now. The rest are kept, with
    /// where they were placed, for when their trigger is turned back on.
    func triggerIsEnabled(_ node: LayoutNode) -> Bool {
        guard let id = node.triggerOwnerID else { return true }
        guard let owner = self.node(id), owner.isPanel else { return false }
        switch node.role {
        case .hover: return owner.settings.opens(by: .hover)
        case .button: return owner.settings.opens(by: .button)
        case .view: return false
        }
    }

    /// A strip along one edge inside a panel, where a new hover zone goes.
    static func hoverStrip(along edge: PanelEdge, thickness: Double = 6) -> Placement {
        switch edge {
        case .left: Placement(left: 0, top: 0, bottom: 0, width: thickness)
        case .right: Placement(top: 0, right: 0, bottom: 0, width: thickness)
        case .top: Placement(left: 0, top: 0, right: 0, height: thickness)
        case .bottom: Placement(left: 0, right: 0, bottom: 0, height: thickness)
        }
    }

    /// Adds a hover zone or a button for each trigger the panel has that has none yet. Hover zones go
    /// inside the panel along `hoverEdge`; buttons go in `buttonHost`, or in the window.
    mutating func ensureTriggers(for id: String, hoverEdge: PanelEdge, buttonHost: String? = nil,
                                 buttonLayout: Placement? = nil) {
        guard let owner = node(id), owner.isPanel else { return }
        let existing = triggers(of: owner)
        if owner.settings.opens(by: .hover), !existing.contains(where: { $0.role == .hover }) {
            insert(LayoutNode(type: owner.panelKey, role: .hover, layout: Self.hoverStrip(along: hoverEdge)), into: id)
        }
        if owner.settings.opens(by: .button), !existing.contains(where: { $0.role == .button }) {
            let host = buttonHost.flatMap { $0 == id || ancestors(of: $0).contains { $0.id == id } ? nil : $0 }
            insert(LayoutNode(type: owner.panelKey, role: .button,
                              layout: buttonLayout ?? Placement(left: 12, top: 12, width: 28, height: 28)), into: host)
        }
    }

    /// Validates the unified layout document: window chrome and any anchored overlay panels inside `WebView.children`.
    func validate() throws {
        let nodes = allNodes
        let webID = webView?.id
        let pageSubtreeIDs: Set<String> = Set(webView?.children.flatMap(\.flattened).map(\.id) ?? [])
        let pageLists = nodes.filter { $0.isList && $0.listSettings.source.isPageContent }
        // WebView direct children must be panels; page overlay subtrees hold no WebView, TrafficLights, or triggers.
        if let web = webView {
            guard web.children.allSatisfy({ $0.isPanel && $0.role == .view }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let pageNodes = web.children.flatMap(\.flattened)
            guard !pageNodes.contains(where: { $0.role != .view || $0.type == Self.webViewType || $0.type == Self.trafficLightsType }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        // Page-content lists (autofill, video) must live inside a WebView child panel, at most one of each.
        guard Set(pageLists.map(\.listSettings.source)).count == pageLists.count,
              pageLists.allSatisfy({ list in
                  guard pageSubtreeIDs.contains(list.id),
                        let panel = parent(of: list.id), panel.isPanel,
                        parent(of: panel.id)?.id == webID else { return false }
                  return true
              }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let numbers = nodes.flatMap { node in
            [node.layout.left, node.layout.top, node.layout.right, node.layout.bottom,
             node.layout.width, node.layout.height, node.panel?.cornerRadius, node.panel?.closeDelay,
             node.panel?.closeAfter, node.list?.spacing, node.list?.padding, node.list?.cornerRadius, node.item?.height,
             node.item?.cornerRadius, node.section?.height].compactMap { $0 }
        }
        let nested = nodes.filter { node in !root.contains { $0.id == node.id } }
        let builtIn = nodes.filter { Self.builtInTypes.contains($0.type) }
        guard version == Self.currentVersion,
              Set(nodes.map(\.id)).count == nodes.count,
              root.filter({ $0.type == Self.webViewType }).count <= 1,
              nodes.filter({ $0.type == Self.trafficLightsType }).count <= 1,
              // The WebView, traffic lights and panels are things in themselves, never hover areas.
              !builtIn.contains(where: { $0.role != .view }),
              // The page and components' hover areas belong to the window; only containers hold things.
              !nested.contains(where: { $0.type == Self.webViewType || ($0.role == .hover && $0.triggerOwnerID == nil) }),
              !nodes.contains(where: { !$0.holdsChildren && !$0.children.isEmpty }),
              // A list sits in the window or a panel and holds only items, one of each of its kinds, and sections.
              // Items hold their kind's parts and components; sections hold components. Parts sit nowhere else.
              !nodes.contains(where: { node in
                  let parent = parent(of: node.id)
                  if node.isList {
                      let source = node.listSettings.source
                      let kinds = node.children.filter(\.isItem).map(\.itemSettings.kind)
                      // A provider declares its own kinds, which only its file knows, so any are kept.
                      let provided = source == .component
                      let provider = node.listSettings.provider ?? ""
                      return !node.children.allSatisfy(\.isStacked) || Set(kinds).count != kinds.count
                          || (provided ? provider.range(of: "^[A-Z][A-Za-z0-9]*$", options: .regularExpression) == nil
                                       : !kinds.allSatisfy(source.kinds.contains))
                          || !(1...12).contains(node.listSettings.columns) || node.listSettings.limit < 0
                          || !(parent == nil || parent?.isPanel == true)
                  }
                  if node.isStacked {
                      guard let list = parent, list.isList else { return true }
                      let parts = node.isItem ? Set(list.listSettings.source.parts(for: node.itemSettings.kind)) : []
                      return !node.children.allSatisfy { child in
                          child.role == .view && (child.isItemPart ? parts.contains(child.type) : !Self.builtInTypes.contains(child.type))
                      }
                  }
                  if node.isItemPart { return parent?.isItem != true }
                  return false
              }),
              // A panel's hover zones sit directly inside it. Its buttons sit outside it, where they can be clicked.
              !nodes.contains(where: { node in
                  guard let ownerID = node.triggerOwnerID else { return node.role == .button }
                  guard self.node(ownerID)?.isPanel == true else { return true }
                  if node.role == .hover { return parent(of: node.id)?.id != ownerID }
                  return ancestors(of: node.id).contains { $0.id == ownerID }
              }),
              numbers.allSatisfy(\.isFinite) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    // MARK: Editing

    mutating func update(_ id: String, _ change: (inout LayoutNode) -> Void) {
        func visit(_ nodes: inout [LayoutNode]) -> Bool {
            for index in nodes.indices {
                if nodes[index].id == id { change(&nodes[index]); return true }
                if visit(&nodes[index].children) { return true }
            }
            return false
        }
        _ = visit(&root)
    }

    private mutating func edit(_ parent: String?, _ change: (inout [LayoutNode]) -> Void) {
        guard let parent else { change(&root); return }
        update(parent) { change(&$0.children) }
    }

    /// Takes the node out of the layout and returns it.
    @discardableResult
    mutating func remove(_ id: String) -> LayoutNode? {
        var removed: LayoutNode?
        edit(parent(of: id)?.id) { children in
            if let index = children.firstIndex(where: { $0.id == id }) { removed = children.remove(at: index) }
        }
        return removed
    }

    /// Inserts into a panel, or into the window when `parent` is nil.
    mutating func insert(_ node: LayoutNode, into parent: String? = nil, at index: Int? = nil) {
        edit(parent) { children in
            children.insert(node, at: min(max(0, index ?? children.count), children.count))
        }
    }

    /// Moves a node forward or back among its siblings. Later nodes draw on top.
    mutating func reorder(_ id: String, by offset: Int) {
        edit(parent(of: id)?.id) { children in
            guard let index = children.firstIndex(where: { $0.id == id }) else { return }
            let target = min(max(0, index + offset), children.count - 1)
            children.insert(children.remove(at: index), at: target)
        }
    }
}

/// A copied layer includes its descendants and any owned triggers placed outside that subtree.
struct LayoutClipboardItem: Codable {
    struct Trigger: Codable {
        var node: LayoutNode
        var host: String?
    }

    var layer: LayoutNode
    var triggers: [Trigger]
    var props: [String: [String: JSONValue]]
    var profileID: String
    var size: CGSize

    init(layer: LayoutNode, document: LayoutDocument, profileID: String, size: CGSize) {
        self.layer = layer
        self.profileID = profileID
        self.size = size
        let subtree = layer.flattened
        let ids = Set(subtree.map(\.id))
        let types = Set(subtree.map(\.type))
        props = document.props.filter { types.contains($0.key) }
        triggers = document.allNodes.compactMap { node in
            guard let owner = node.triggerOwnerID, ids.contains(owner), !ids.contains(node.id) else { return nil }
            return Trigger(node: node, host: document.parent(of: node.id)?.id)
        }
    }

    /// Assemble and validate a new document before changing the draft. Every copied owner gets
    /// a new ID, so its copied triggers operate on the new panel independently of the original.
    func paste(into document: inout LayoutDocument, parent: String?, placement: Placement, profileID: String) -> String? {
        var result = document
        let nodes = layer.flattened + triggers.map(\.node)
        var ids: [String: String] = [:]
        for node in nodes {
            guard ids[node.id] == nil else { return nil }
            ids[node.id] = LayoutNode.newID()
        }
        let sameProfile = self.profileID == profileID
        func duplicate(_ node: LayoutNode) -> LayoutNode? {
            if node.type == LayoutDocument.webViewType && document.webView != nil { return nil }
            if node.type == LayoutDocument.trafficLightsType && document.trafficLights != nil { return nil }
            guard let id = ids[node.id] else { return nil }
            var copy = node
            copy.id = id
            if let owner = node.triggerOwnerID {
                if let newOwner = ids[owner] { copy.type = LayoutDocument.panelName(newOwner) }
                else if !sameProfile || document.node(owner)?.isPanel != true { return nil }
            }
            copy.children = node.children.compactMap(duplicate)
            return copy
        }
        guard var copy = duplicate(layer) else { return nil }
        copy.layout = placement
        if copy.type == LayoutDocument.webViewType, copy.children.isEmpty {
            copy.children = PageContentLayout.defaultPanels
        }
        result.insert(copy, into: parent)
        for trigger in triggers {
            guard let buttonOrZone = duplicate(trigger.node) else { return nil }
            let host = trigger.host.flatMap { sameProfile && document.node($0)?.isPanel == true ? $0 : nil }
            result.insert(buttonOrZone, into: host)
        }
        for (type, settings) in props where result.props[type] == nil && document.nodes(of: type).isEmpty {
            result.props[type] = settings
        }
        guard (try? result.validate()) != nil else { return nil }
        document = result
        return copy.id
    }
}

// MARK: Window layout

/// Frames of everything placed, in window coordinates.
struct WindowFrames: Equatable {
    var frames: [String: CGRect] = [:]
    /// The WebView's frame, before it grows into the gaps of closed components.
    var webView: CGRect?
    /// The part of each list its sections and items take, inside the list's frame, which is the most it grows to.
    var listContent: [String: CGRect] = [:]

    /// Lays out the window inside `bounds`, and each panel's contents inside the panel.
    /// `hidden` holds views of closed components and panels. A list is laid out with one of each
    /// of its items, as the editor shows it, or with none when it's in `emptyLists`, or with only the item
    /// `soloItems` names for it.
    init(_ document: LayoutDocument, in bounds: CGRect, hidden: Set<String> = [], emptyLists: Set<String> = [],
         soloItems: [String: String] = [:],
         natural: (LayoutNode) -> CGSize) {
        defer {
            for node in document.root { placeChildren(of: node, emptyLists: emptyLists, soloItems: soloItems, natural: natural) }
        }
        guard let web = document.webView else {
            for node in document.root { frames[node.id] = node.layout.rect(in: bounds, natural: natural(node)) }
            return
        }
        let base = web.layout.rect(in: bounds, natural: bounds.size).intersection(bounds)
        webView = base
        var grown = base
        for node in document.root where node.id != web.id {
            if let side = node.layout.attach {
                frames[node.id] = Self.gap(side, beside: base, in: bounds)
            } else {
                frames[node.id] = node.layout.rect(in: bounds, natural: natural(node))
            }
        }
        if document.props(of: web.type)["fillWhenNeighbourHidden"]?.bool ?? true {
            for side in PanelEdge.allCases {
                let attached = document.root.filter { $0.layout.attach == side && $0.id != web.id }
                guard !attached.isEmpty, attached.allSatisfy({ hidden.contains($0.id) }) else { continue }
                switch side {
                case .left: grown = CGRect(x: bounds.minX, y: grown.minY, width: grown.maxX - bounds.minX, height: grown.height)
                case .right: grown.size.width = bounds.maxX - grown.minX
                case .top: grown = CGRect(x: grown.minX, y: bounds.minY, width: grown.width, height: grown.maxY - bounds.minY)
                case .bottom: grown.size.height = bounds.maxY - grown.minY
                }
            }
        }
        frames[web.id] = grown
    }

    /// Places a panel's contents inside its frame, pinned to its edges, and stacks a list's rows.
    private mutating func placeChildren(of node: LayoutNode, emptyLists: Set<String>, soloItems: [String: String],
                                        natural: (LayoutNode) -> CGSize) {
        guard let area = frames[node.id] else { return }
        if node.isList {
            let rows = Self.stack(node, hasItems: !emptyLists.contains(node.id), only: soloItems[node.id])
            let settings = node.listSettings
            let above = rows.prefix { !$0.isItem && $0.sectionSettings.position == .above }
            let items = rows.filter(\.isItem)
            let below = rows.filter { $0.isSection && !above.contains($0) }
            let geometry = ListGeometry(above: above.map(Self.rowLength), items: items.map(Self.rowLength),
                                        below: below.map(Self.rowLength), settings: settings, in: area.size)
            let origin = geometry.origin(in: area)
            listContent[node.id] = CGRect(origin: origin, size: geometry.size)
            let placed = zip(above, geometry.above).map { ($0, $1) }
                + zip(items, geometry.items).map { ($0, $1.offsetBy(dx: geometry.block.minX, dy: geometry.block.minY)) }
                + zip(below, geometry.below).map { ($0, $1) }
            for (row, rect) in placed {
                frames[row.id] = rect.offsetBy(dx: origin.x, dy: origin.y)
                placeChildren(of: row, emptyLists: emptyLists, soloItems: soloItems, natural: natural)
            }
            return
        }
        for child in node.children {
            frames[child.id] = child.layout.rect(in: area, natural: natural(child))
            placeChildren(of: child, emptyLists: emptyLists, soloItems: soloItems, natural: natural)
        }
    }

    /// A list's rows as the editor shows them, top to bottom: the sections above that show, one of
    /// each item unless the list is shown empty, then the sections below that show.
    static func stack(_ list: LayoutNode, hasItems: Bool, only: String? = nil) -> [LayoutNode] {
        let items = hasItems ? list.children.filter { $0.isItem && (only == nil || $0.id == only) } : []
        let shows = { (node: LayoutNode) in node.isSection && node.sectionSettings.shows(hasItems: !items.isEmpty) }
        let above = list.children.filter { shows($0) && $0.sectionSettings.position == .above }
        let below = list.children.filter { shows($0) && $0.sectionSettings.position == .below }
        return above + items + below
    }

    /// A row's size along its list.
    static func rowLength(_ row: LayoutNode) -> CGFloat {
        CGFloat(row.isItem ? row.itemSettings.height : row.sectionSettings.height)
    }

    /// The space between the WebView and one window edge. Side gaps run the
    /// full height; top and bottom gaps run between them.
    static func gap(_ side: PanelEdge, beside web: CGRect, in bounds: CGRect) -> CGRect {
        switch side {
        case .left: CGRect(x: bounds.minX, y: bounds.minY, width: max(0, web.minX - bounds.minX), height: bounds.height)
        case .right: CGRect(x: web.maxX, y: bounds.minY, width: max(0, bounds.maxX - web.maxX), height: bounds.height)
        case .top: CGRect(x: web.minX, y: bounds.minY, width: web.width, height: max(0, web.minY - bounds.minY))
        case .bottom: CGRect(x: web.minX, y: web.maxY, width: web.width, height: max(0, bounds.maxY - web.maxY))
        }
    }
}

/// Where a list's sections and items go. Sections take their own size along the list and its whole size
/// across it. Items do too, or share a line `columns` at a time; in a row they shrink to fit, as tabs do.
/// What doesn't fit scrolls inside `block`, while the sections stay put.
struct ListGeometry: Equatable {
    /// What the list takes, at most the size it's placed at.
    var size: CGSize = .zero
    /// Sections before and after the items, inside `size`.
    var above: [CGRect] = []
    var below: [CGRect] = []
    /// Where the items show, inside `size`.
    var block: CGRect = .zero
    /// Each item, inside a scrolling area of `content`'s size.
    var items: [CGRect] = []
    var content: CGSize = .zero
    let grow: ListSettings.Grow

    var scrolls: Bool { content.width > block.width + 0.5 || content.height > block.height + 0.5 }

    init(above: [CGFloat], items: [CGFloat], below: [CGFloat], settings: ListSettings, in area: CGSize) {
        grow = settings.grow
        let spacing = CGFloat(settings.spacing)
        let padding = CGFloat(settings.padding)
        let blocks = above.count + below.count + (items.isEmpty ? 0 : 1)
        guard blocks > 0 else { return }
        let horizontal = settings.isRow
        let along = horizontal ? area.width : area.height
        let across = max(0, (horizontal ? area.height : area.width) - padding * 2)
        let fixed = (above + below).reduce(0, +) + spacing * CGFloat(blocks - 1) + padding * 2
        let room = max(0, along - fixed)
        // Items along the list, each with its offset and length; side by side `perLine` at a time.
        var placed: [(start: CGFloat, length: CGFloat, column: Int)] = []
        var full: CGFloat = 0
        if horizontal {
            let total = items.reduce(0, +) + spacing * CGFloat(max(0, items.count - 1))
            let shrink = total > room && total > 0
                ? max(0, room - spacing * CGFloat(max(0, items.count - 1))) / max(1, items.reduce(0, +)) : 1
            var x: CGFloat = 0
            for length in items {
                let size = shrink < 1 ? max(min(length, 32), (length * shrink).rounded(.down)) : length
                placed.append((x, size, 0))
                x += size + spacing
            }
            full = max(0, x - spacing)
        } else {
            let perLine = settings.perLine
            var y: CGFloat = 0
            var index = 0
            while index < items.count {
                let line = items[index..<min(items.count, index + perLine)]
                let height = line.max() ?? 0
                for (column, length) in line.enumerated() { placed.append((y, length, column)) }
                y += height + spacing
                index += perLine
            }
            full = max(0, y - spacing)
        }
        let shown = min(full, room)
        let length = fixed + (items.isEmpty ? 0 : shown)
        size = horizontal ? CGSize(width: min(along, length), height: area.height)
                          : CGSize(width: area.width, height: min(along, length))
        let cellAcross = (across - spacing * CGFloat(settings.perLine - 1)) / CGFloat(settings.perLine)
        func rect(_ start: CGFloat, _ length: CGFloat) -> CGRect {
            horizontal ? CGRect(x: start, y: padding, width: length, height: across)
                       : CGRect(x: padding, y: start, width: across, height: length)
        }
        var cursor = padding
        for length in above { self.above.append(rect(cursor, length)); cursor += length + spacing }
        if !items.isEmpty {
            block = rect(cursor, shown)
            content = horizontal ? CGSize(width: full, height: across) : CGSize(width: across, height: full)
            self.items = placed.map { item in
                horizontal ? CGRect(x: item.start, y: 0, width: item.length, height: across)
                           : CGRect(x: CGFloat(item.column) * (cellAcross + spacing), y: item.start,
                                    width: max(0, cellAcross), height: item.length)
            }
            cursor += shown + spacing
        }
        for length in below { self.below.append(rect(cursor, length)); cursor += length + spacing }
    }

    /// Where it sits in `area`: against the edge that stays put.
    func origin(in area: CGRect) -> CGPoint {
        grow == .up ? CGPoint(x: area.minX, y: area.maxY - size.height) : area.origin
    }
}

// MARK: Default lists

extension LayoutNode {
    /// A list with an item for each of its source's kinds, laid out the usual way. A provided list takes
    /// its provider's name and what it declares.
    static func list(_ source: ListSource, provider: (name: String, spec: ProviderSpec)? = nil,
                     id: String = LayoutNode.newID(), layout: Placement) -> LayoutNode {
        var settings = ListSettings(source: source, provider: provider?.name)
        var sections: [LayoutNode] = []
        switch source {
        case .notices:
            break
        case .downloads:
            settings.grow = .up
            settings.limit = 30
            settings.spacing = 2
            settings.padding = 4
            settings.background = "glass"
            sections = [
                section(SectionSettings(show: .always, position: .above, height: 34), id: "\(id)-header", children: [
                    LayoutNode(id: "\(id)-header-title", type: "Text", layout: Placement(left: 6, top: 6, right: 64, height: 22),
                               props: ["content": "text", "text": "Downloads", "size": 12, "weight": "semibold"]),
                    LayoutNode(id: "\(id)-header-reveal", type: "Button", layout: Placement(top: 4, right: 32, width: 26, height: 26),
                               props: ["action": "revealLatestDownload", "size": 11]),
                    LayoutNode(id: "\(id)-header-folder", type: "Button", layout: Placement(top: 4, right: 2, width: 26, height: 26),
                               props: ["action": "downloadsFolder", "size": 11]),
                ]),
                section(SectionSettings(show: .empty, position: .below, height: 44), id: "\(id)-empty", children: [
                    LayoutNode(id: "\(id)-empty-text", type: "Text", layout: Placement(left: 6, top: 12, right: 6, height: 20),
                               props: ["content": "text", "text": "No downloads yet", "size": 12, "color": "secondary"]),
                ]),
            ]
        case .component:
            settings.limit = 8
            settings.spacing = 2
            settings.padding = 4
            settings.background = "glass"
        case .tabs:
            settings.limit = 500
            settings.spacing = 2
        case .bookmarks:
            settings.limit = 200
            settings.spacing = 2
        case .history:
            settings.limit = 20
            settings.spacing = 2
        case .profiles:
            settings.limit = 20
            settings.spacing = 2
        case .autofill:
            settings.limit = 12
            settings.spacing = 1
            settings.animation = .none
        case .video:
            settings.limit = 1
            settings.spacing = 0
            settings.animation = .none
        }
        settings.newestFirst = true
        let kinds = source == .component ? (provider?.spec.kinds.map(\.id) ?? []) : source.kinds
        return LayoutNode(id: id, type: LayoutDocument.listType, layout: layout, list: settings,
                          children: sections + kinds.map { item(kind: $0, source: source, provider: provider?.spec, idPrefix: id) })
    }

    static func section(_ settings: SectionSettings, id: String = LayoutNode.newID(), children: [LayoutNode] = []) -> LayoutNode {
        LayoutNode(id: id, type: LayoutDocument.sectionType, section: settings, children: children)
    }

    /// An item of `kind` with the parts it usually has. Parts with no top or bottom pin sit centred.
    /// A provided list's item shows its provider's fields, in the order it declares them.
    static func item(kind: String, source: ListSource, provider: ProviderSpec? = nil,
                     idPrefix: String = LayoutNode.newID()) -> LayoutNode {
        func part(_ type: String, _ layout: Placement, field: String? = nil) -> LayoutNode {
            let defaultField = ItemPartField.binding(of: type)?.field
            return LayoutNode(id: "\(idPrefix)-\(kind)-\(type.dropFirst(4).lowercased())", type: type, layout: layout,
                              props: field.flatMap { $0 == defaultField ? nil : ["field": .string($0)] })
        }
        /// A row with its icon on the left and its title beside it, as tabs, bookmarks and history show.
        func row(_ height: Double, icon: String, right: Double, extra: [LayoutNode]) -> (ItemSettings, [LayoutNode]) {
            (ItemSettings(kind: kind, height: height, background: "none", cornerRadius: 8, border: "none"),
             [part(icon, Placement(left: 8, width: 16, height: 16)),
              part("ItemTitle", Placement(left: 32, right: right, height: 16))] + extra)
        }
        var settings: ItemSettings
        var parts: [LayoutNode]
        switch source {
        case .notices:
            let icon = part("ItemIcon", Placement(left: 12, top: 12, width: 22, height: 22))
            let dismiss = part("ItemDismiss", Placement(top: 10, right: 10, width: 18, height: 18))
            let source = part("ItemSource", Placement(left: 42, top: 10, right: 34, height: 12))
            let title = part("ItemTitle", Placement(left: 42, top: 24, right: 34, height: 16))
            let actions = part("ItemActions", Placement(left: 42, right: 12, bottom: 10, height: 24))
            switch kind {
            case "download":
                settings = ItemSettings(kind: kind, height: 78)
                parts = [
                    icon,
                    part("ItemTitle", Placement(left: 42, top: 12, right: 34, height: 16)),
                    part("ItemMessage", Placement(left: 42, top: 30, right: 34, height: 14)),
                    part("ItemProgress", Placement(left: 42, right: 14, bottom: 14, height: 6)),
                    part("ItemActions", Placement(left: 42, right: 12, bottom: 8, height: 24)),
                    dismiss,
                ]
            case "permission":
                settings = ItemSettings(kind: kind, height: 104)
                parts = [icon, source, title, part("ItemMessage", Placement(left: 42, top: 42, right: 14, height: 28)), actions, dismiss]
            case "dialog", "login":
                // A page's alert, confirm or prompt, or a site asking to sign in: its fields sit above its buttons.
                let fields = kind == "login" ? 56.0 : 24.0
                settings = ItemSettings(kind: kind, height: 104 + fields)
                parts = [
                    icon, source, title,
                    part("ItemMessage", Placement(left: 42, top: 42, right: 14, height: 16)),
                    part("ItemField", Placement(left: 42, right: 12, bottom: 42, height: fields)),
                    actions, dismiss,
                ]
            default:
                settings = ItemSettings(kind: kind, height: 96)
                parts = [icon, source, title, part("ItemMessage", Placement(left: 42, top: 42, right: 14, height: 14)), actions, dismiss]
            }
        case .downloads:
            settings = ItemSettings(kind: kind, height: 50, background: "none", cornerRadius: 8, border: "none")
            parts = [
                part("ItemIcon", Placement(left: 6, top: 12, width: 22, height: 22)),
                part("ItemTitle", Placement(left: 36, top: 8, right: 104, height: 16)),
                part("ItemMessage", Placement(left: 36, top: 26, right: 104, height: 14)),
                part("ItemProgress", Placement(left: 36, right: 8, bottom: 5, height: 4)),
                part("ItemActions", Placement(top: 12, right: 6, width: 96, height: 22)),
            ]
        case .component:
            // A site icon or symbol on the left, the first text field as the title, the second under it,
            // the third as a label on the right, and a symbol on the right when there's an image too.
            let fields = provider?.fields ?? []
            let texts = fields.filter { $0.kind == .text }.map(\.name)
            let image = fields.first { $0.kind == .image }?.name
            let symbol = fields.first { $0.kind == .symbol }?.name
            let twoLines = texts.count > 1
            let trailing = (texts.count > 2 ? 84.0 : 0) + (image != nil && symbol != nil ? 46 : 0)
            settings = ItemSettings(kind: kind, height: twoLines ? 46 : 34, background: "none", cornerRadius: 8, border: "none")
            let lead = twoLines ? 30.0 : 20
            parts = []
            if let image {
                parts.append(part("ItemFavicon", Placement(left: 8, width: lead, height: lead), field: image))
            } else if let symbol {
                parts.append(part("ItemIcon", Placement(left: 8, width: lead, height: lead), field: symbol))
            }
            let left = parts.isEmpty ? 12.0 : lead + 18
            if let title = texts.first {
                parts.append(part("ItemTitle", twoLines ? Placement(left: left, top: 6, right: trailing + 12, height: 18)
                                                        : Placement(left: left, right: trailing + 12, height: 16), field: title))
            }
            if twoLines {
                parts.append(part("ItemMessage", Placement(left: left, top: 25, right: trailing + 12, height: 14), field: texts[1]))
            }
            if texts.count > 2 {
                parts.append(part("ItemBadge", Placement(right: (image != nil && symbol != nil ? 46 : 0) + 12, width: 80, height: 16),
                                  field: texts[2]))
            }
            if image != nil, let symbol {
                parts.append(part("ItemIcon", Placement(right: 8, width: lead, height: lead), field: symbol))
            }
        case .tabs:
            (settings, parts) = row(34, icon: "ItemFavicon", right: 52, extra: [
                part("ItemIcon", Placement(right: 30, width: 16, height: 16)),
                part("ItemDismiss", Placement(right: 8, width: 16, height: 16)),
            ])
        case .bookmarks:
            (settings, parts) = row(32, icon: "ItemFavicon", right: 30, extra: [
                part("ItemDismiss", Placement(right: 8, width: 16, height: 16)),
            ])
        case .history:
            (settings, parts) = row(32, icon: "ItemFavicon", right: 72, extra: [
                part("ItemBadge", Placement(right: 8, width: 60, height: 14)),
            ])
        case .profiles:
            (settings, parts) = row(32, icon: "ItemIcon", right: 8, extra: [])
        case .autofill:
            settings = ItemSettings(kind: kind, height: kind == "manage" ? 30 : 40, background: "none", cornerRadius: 7, border: "none")
            if kind == "manage" {
                parts = [
                    part("ItemIcon", Placement(left: 9, width: 18, height: 18)),
                    part("ItemTitle", Placement(left: 36, right: 8, height: 15)),
                ]
            } else {
                parts = [
                    part("ItemIcon", Placement(left: 6, width: 26, height: 26)),
                    part("ItemTitle", Placement(left: 40, top: 5, right: 8, height: 16)),
                    part("ItemMessage", Placement(left: 40, top: 22, right: 8, height: 13)),
                ]
            }
        case .video:
            settings = ItemSettings(kind: kind, height: 30, background: "none", cornerRadius: 0, border: "none")
            parts = [
                part("ItemSlower", Placement(left: 2, width: 26, height: 26)),
                part("ItemSpeed", Placement(left: 30, width: 54, height: 26)),
                part("ItemFaster", Placement(left: 86, width: 26, height: 26)),
                part("ItemPictureInPicture", Placement(left: 114, width: 26, height: 26)),
            ]
        }
        return LayoutNode(id: "\(idPrefix)-\(kind)", type: LayoutDocument.itemType, item: settings, children: parts)
    }
}
