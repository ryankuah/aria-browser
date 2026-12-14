import Foundation

/// The basic controls every layout is built from: Button, Text, Field, Picker and Divider. Aria draws
/// them itself, so a window works with no add-on files at all. They render through the same piece
/// trees as component files, and a component file with the same name replaces one: a `Field.js` in the
/// Addons folder draws every Field instead, and the native Field comes back when the file is removed or
/// can't be loaded.
enum NativeControls {
    /// The source `LayoutStore.sources` holds for a native control, so instances, list rows and
    /// prop resolution treat it like any component while `ComponentRuntime` draws it in Swift.
    static let sourcePrefix = "aria-native:"

    static func source(for type: String) -> String { sourcePrefix + type }

    static func isNativeSource(_ source: String) -> Bool { source.hasPrefix(sourcePrefix) }

    static let definitions: [ComponentDefinition] = [button, text, field, picker, divider]

    /// Draws a native control from its resolved props and the state slice its `uses` grants.
    static func render(_ type: String, props: [String: JSONValue], state: [String: AnyJSON]) -> Piece {
        let state = State(raw: state)
        switch type {
        case "Button": return renderButton(props, state)
        case "Text": return renderText(props, state)
        case "Field": return renderField(props, state)
        case "Picker": return renderPicker(props, state)
        case "Divider": return renderDivider(props)
        default: return Piece(kind: "column")
        }
    }

    // MARK: Definitions

    private static func make(
        type: String, icon: String, summary: String, group: String, width: CGFloat, height: CGFloat,
        uses: Set<String>, props: [PropSpec], presets: [ComponentPreset] = [],
        roles: [ComponentRoleRule] = [], previews: [ComponentPreviewRule] = []
    ) -> ComponentDefinition {
        let declared = Set(props.map(\.name))
        let allProps = props + ComponentCatalog.containerStyle(background: "none", cornerRadius: 14, paddingX: 0, paddingY: 0)
            .filter { !declared.contains($0.name) }
        var definition = ComponentDefinition(type: type, title: type, icon: icon, summary: summary, props: allProps,
                                             width: width, height: height)
        definition.group = group
        definition.uses = uses
        definition.instanced = true
        definition.isNative = true
        definition.presets = presets
        definition.roles = roles
        definition.previews = previews
        return definition
    }

    private static func choice(_ name: String, _ options: [String], _ value: String, _ label: String) -> PropSpec {
        PropSpec(name: name, label: label, kind: .choice(options), defaultValue: .string(value))
    }

    private static func textProp(_ name: String, _ value: String, _ label: String) -> PropSpec {
        PropSpec(name: name, label: label, kind: .text, defaultValue: .string(value))
    }

    private static func number(_ name: String, _ value: Double, min: Double, max: Double, step: Double, _ label: String) -> PropSpec {
        PropSpec(name: name, label: label, kind: .number(min: min, max: max, step: step), defaultValue: .number(value))
    }

    private static func toggle(_ name: String, _ value: Bool, _ label: String) -> PropSpec {
        PropSpec(name: name, label: label, kind: .toggle, defaultValue: .bool(value))
    }

    private static func preset(_ type: String, _ title: String, icon: String, group: String, summary: String,
                               width: CGFloat? = nil, height: CGFloat? = nil, _ props: [String: JSONValue]) -> ComponentPreset {
        ComponentPreset(type: type, title: title, icon: icon, summary: summary, group: group, props: props,
                        width: width, height: height)
    }

    // MARK: Button

    private struct ButtonAction: Sendable {
        var icon: String
        var label: String = ""
        var run: PieceAction?
        var enabled: @Sendable (State) -> Bool = { _ in true }
        var active: @Sendable (State) -> Bool = { _ in false }
    }

    private static func cmd(_ name: String, _ arg: AnyJSON? = nil) -> PieceAction {
        PieceAction(kind: .command, target: name, arg: arg)
    }

    private static let buttonActionOrder = [
        "none", "back", "forward", "reload", "stop", "home", "newPage", "reopenPage", "closePage", "editAddress",
        "copyLink", "saveBookmark", "mutePage", "zoomIn", "zoomOut", "resetZoom", "find", "findNext", "findPrevious",
        "history", "downloads", "downloadsFolder", "revealLatestDownload", "settings", "profiles", "customize",
        "makeDefaultBrowser", "console", "camera", "microphone", "open", "toggle", "close", "navigate", "openAddress",
    ]

    private static let buttonActions: [String: ButtonAction] = [
        "none": ButtonAction(icon: "circle"),
        "back": ButtonAction(icon: "chevron.left", label: "Back", run: cmd("back"), enabled: { $0.bool("canGoBack") }),
        "forward": ButtonAction(icon: "chevron.right", label: "Forward", run: cmd("forward"), enabled: { $0.bool("canGoForward") }),
        "reload": ButtonAction(icon: "arrow.clockwise", label: "Reload", run: cmd("reload"), enabled: { $0.bool("hasPage") }),
        "stop": ButtonAction(icon: "xmark", label: "Stop", run: cmd("stop"), enabled: { $0.bool("isLoading") }),
        "home": ButtonAction(icon: "house", label: "Home"),
        "newPage": ButtonAction(icon: "plus", label: "New Tab", run: cmd("newPage")),
        "reopenPage": ButtonAction(icon: "arrow.uturn.backward", label: "Reopen Closed Tab", run: cmd("reopenPage")),
        "closePage": ButtonAction(icon: "xmark", label: "Close Tab", run: cmd("closePage"), enabled: { $0.bool("hasPage") }),
        "editAddress": ButtonAction(icon: "magnifyingglass", label: "Open Location", run: cmd("editAddress")),
        "copyLink": ButtonAction(icon: "link", label: "Copy Link", run: cmd("copyLink"), enabled: { $0.bool("hasPage") }),
        "saveBookmark": ButtonAction(icon: "bookmark", label: "Bookmark Tab", run: cmd("saveBookmark"), enabled: { $0.bool("hasPage") }),
        "mutePage": ButtonAction(icon: "speaker.slash", label: "Mute Tab", run: cmd("mutePage"), enabled: { $0.bool("hasPage") }),
        "zoomIn": ButtonAction(icon: "plus.magnifyingglass", label: "Zoom In", run: cmd("zoomIn"), enabled: { $0.bool("hasPage") }),
        "zoomOut": ButtonAction(icon: "minus.magnifyingglass", label: "Zoom Out", run: cmd("zoomOut"), enabled: { $0.bool("hasPage") }),
        "resetZoom": ButtonAction(icon: "1.magnifyingglass", label: "Actual Size", run: cmd("resetZoom"), enabled: { $0.bool("hasPage") }),
        "find": ButtonAction(icon: "text.magnifyingglass", label: "Find in Page", run: cmd("find")),
        "findNext": ButtonAction(icon: "chevron.down", label: "Next Match", run: cmd("findNext"),
                                 enabled: { !$0.string("page", "find", "query").isEmpty }),
        "findPrevious": ButtonAction(icon: "chevron.up", label: "Previous Match", run: cmd("findPrevious"),
                                     enabled: { !$0.string("page", "find", "query").isEmpty }),
        "history": ButtonAction(icon: "clock.arrow.circlepath", label: "History", run: cmd("history")),
        "downloads": ButtonAction(icon: "arrow.down.circle", label: "Downloads", run: cmd("downloads")),
        "downloadsFolder": ButtonAction(icon: "folder", label: "Downloads Folder", run: cmd("openDownloadsFolder")),
        "revealLatestDownload": ButtonAction(icon: "magnifyingglass.circle", label: "Show Latest Download in Finder",
                                             enabled: { !$0.array("downloads").isEmpty }),
        "settings": ButtonAction(icon: "gearshape", label: "Settings", run: cmd("settings")),
        "profiles": ButtonAction(icon: "person.2", label: "Profiles", run: cmd("openProfiles")),
        "customize": ButtonAction(icon: "rectangle.3.group", label: "Customize Layout", run: cmd("customize")),
        "makeDefaultBrowser": ButtonAction(icon: "star", label: "Make Aria Your Default Browser", run: cmd("makeDefaultBrowser"),
                                           enabled: { !$0.bool("settings", "isDefaultBrowser") }),
        "console": ButtonAction(icon: "terminal", label: "Console", run: cmd("console")),
        "camera": ButtonAction(icon: "video", label: "Camera", run: cmd("togglePermission", AnyJSON("camera")),
                               enabled: { $0.bool("page", "canSetPermissions") }, active: { $0.bool("page", "camera") }),
        "microphone": ButtonAction(icon: "mic", label: "Microphone", run: cmd("togglePermission", AnyJSON("microphone")),
                                   enabled: { $0.bool("page", "canSetPermissions") }, active: { $0.bool("page", "microphone") }),
        "open": ButtonAction(icon: "rectangle.on.rectangle", label: "Open"),
        "toggle": ButtonAction(icon: "rectangle.on.rectangle", label: "Open or Close"),
        "close": ButtonAction(icon: "xmark", label: "Close"),
        "navigate": ButtonAction(icon: "arrow.forward", label: "Go"),
        "openAddress": ButtonAction(icon: "plus.square", label: "Open in New Tab"),
    ]

    private static let securityColor = [
        "secure": "green", "local": "blue", "insecure": "orange", "certificateError": "orange", "none": "secondary",
    ]

    private static let button: ComponentDefinition = {
        let type = "Button"
        func p(_ title: String, _ icon: String, _ group: String, summary: String = "A button. Choose what it shows, what clicking it does, and how it looks.",
               width: CGFloat? = nil, height: CGFloat? = nil, _ props: [String: JSONValue]) -> ComponentPreset {
            preset(type, title, icon: icon, group: group, summary: summary, width: width, height: height, props)
        }
        return make(
            type: type, icon: "button.horizontal",
            summary: "A button. Choose what it shows, what clicking it does, and how it looks.",
            group: "Generic", width: 28, height: 28, uses: ["page", "pages", "bookmarks", "downloads", "settings"],
            props: [
                choice("content", ["icon", "label", "icon and label", "address", "download count"], "icon", "Shows"),
                textProp("icon", "", "Icon (SF Symbol; empty uses the action’s)"),
                textProp("label", "", "Label (empty uses the action’s)"),
                choice("action", buttonActionOrder, "none", "Clicking it"),
                textProp("target", "", "Address, or component or panel name, for actions that need one"),
                choice("style", ["plain", "pill", "address", "menu"], "plain", "Style"),
                number("size", 12, min: 8, max: 24, step: 1, "Icon size"),
            ],
            presets: [
                p("Back", "chevron.left", "Navigation", ["action": "back"]),
                p("Forward", "chevron.right", "Navigation", ["action": "forward"]),
                p("Reload", "arrow.clockwise", "Navigation", ["action": "reload"]),
                p("Home", "house", "Navigation", ["action": "home", "size": 13]),
                p("Address button", "magnifyingglass", "Navigation",
                  summary: "Shows the page’s address. Clicking it opens the address field’s panel, like ⌘L.",
                  width: 216, height: 34, ["content": "address", "action": "editAddress", "style": "address"]),
                p("Copy link", "link", "Navigation", ["action": "copyLink"]),
                p("New tab", "plus", "Tabs", ["action": "newPage"]),
                p("Reopen closed tab", "arrow.uturn.backward", "Tabs", ["action": "reopenPage"]),
                p("Bookmark tab", "bookmark", "Bookmarks", ["action": "saveBookmark"]),
                p("Zoom in", "plus.magnifyingglass", "Find & zoom", ["action": "zoomIn"]),
                p("Zoom out", "minus.magnifyingglass", "Find & zoom", ["action": "zoomOut"]),
                p("Actual size", "1.magnifyingglass", "Find & zoom", ["action": "resetZoom"]),
                p("Next match", "chevron.down", "Find & zoom", ["action": "findNext", "size": 11]),
                p("Previous match", "chevron.up", "Find & zoom", ["action": "findPrevious", "size": 11]),
                p("Downloads", "arrow.down.circle", "Downloads",
                  summary: "Opens the panel holding the downloads list, with a count of active downloads.",
                  ["content": "download count", "action": "downloads"]),
                p("Downloads folder", "folder", "Downloads", ["action": "downloadsFolder", "size": 11]),
                p("Latest download", "magnifyingglass.circle", "Downloads", summary: "Show the latest download in Finder.",
                  ["action": "revealLatestDownload", "size": 11]),
                p("History", "clock.arrow.circlepath", "History", ["action": "history"]),
                p("Settings", "gearshape", "Settings", ["action": "settings"]),
                p("Profiles", "person.2", "Settings", ["action": "profiles"]),
                p("Customize layout", "rectangle.3.group", "Settings", ["action": "customize"]),
                p("Make default browser", "star", "Settings", width: 240, height: 28,
                  ["content": "icon and label", "action": "makeDefaultBrowser", "style": "pill"]),
                p("Camera", "video", "Settings", width: 120, height: 28,
                  ["content": "icon and label", "action": "camera", "style": "pill"]),
                p("Microphone", "mic", "Settings", width: 120, height: 28,
                  ["content": "icon and label", "action": "microphone", "style": "pill"]),
                p("Console", "terminal", "Window", ["action": "console"]),
                p("Close panel", "xmark", "Generic", ["action": "close", "size": 11]),
                p("Menu item", "list.bullet", "Generic", summary: "A full-width row for a menu in a panel. Pick its action.",
                  width: 240, height: 28, ["content": "icon and label", "style": "menu"]),
            ]
        )
    }()

    /// What clicking a button does, or nil when it does nothing.
    private static func buttonAction(_ name: String, target rawTarget: String, state: State) -> PieceAction? {
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "none": return nil
        case "home":
            let address = target.isEmpty ? "https://www.google.com" : target
            return PieceAction(kind: state.bool("hasPage") ? .navigate : .openAddress, target: address)
        case "revealLatestDownload":
            return state.array("downloads").first?["id"]?.string.map { cmd("revealDownload", AnyJSON($0)) }
        case "open": return target.isEmpty ? nil : PieceAction(kind: .open, target: target)
        case "toggle": return target.isEmpty ? nil : PieceAction(kind: .toggle, target: target)
        case "close": return PieceAction(kind: .close, target: target)
        case "navigate": return target.isEmpty ? nil : PieceAction(kind: .navigate, target: target)
        case "openAddress": return target.isEmpty ? nil : PieceAction(kind: .openAddress, target: target)
        default:
            if name.hasPrefix("command.") { return cmd(String(name.dropFirst(8)), target.isEmpty ? nil : AnyJSON(target)) }
            return buttonActions[name]?.run
        }
    }

    private static func renderButton(_ props: [String: JSONValue], _ state: State) -> Piece {
        let name = props["action"]?.string ?? "none"
        let entry = buttonActions[name] ?? ButtonAction(icon: "bolt", label: String(name.dropFirst(8)))
        let action = buttonAction(name, target: props["target"]?.string ?? "", state: state)
        let enabled = action != nil && entry.enabled(state)
        let active = entry.active(state)
        let customIcon = props["icon"]?.string ?? ""
        var iconName = customIcon.isEmpty ? entry.icon : customIcon
        if name == "reload" && state.bool("isLoading") && customIcon.isEmpty { iconName = "xmark" }
        let customLabel = props["label"]?.string ?? ""
        let label = customLabel.isEmpty ? entry.label : customLabel
        let content = props["content"]?.string ?? "icon"
        let style = props["style"]?.string ?? "plain"
        let size = props["size"]?.number ?? 12

        if style == "address" || content == "address" {
            let url = state.string("url")
            let address = displayAddress(url)
            let security = state.string("page", "security")
            let warn = security == "insecure" || security == "certificateError"
            var children: [Piece] = []
            if warn {
                var shield = icon(state.string("page", "securityIcon"), size: 12, color: securityColor[security])
                shield.help = state.string("page", "securityLabel")
                children.append(shield)
            }
            var label = text(address.isEmpty ? "Search or enter website" : address, size: 13, color: address.isEmpty ? "secondary" : "primary")
            label.lineLimit = 1
            label.truncate = "middle"
            label.grow = true
            children.append(label)
            var row = stack("row", children, spacing: 8, padding: [12, 8], grow: true)
            row.cornerRadius = 8
            row.background = "primary/0.06"
            row.border = "secondary/0.22"
            row.hoverBackground = "primary/0.09"
            row.help = url.isEmpty ? "Search or enter website" : url
            row.action = action
            return row
        }

        let showsIcon = content != "label"
        let showsLabel = content == "label" || content == "icon and label"

        if style == "menu" {
            var children: [Piece] = []
            if showsIcon {
                var glyph = icon(iconName, size: size, color: enabled ? "secondary" : "tertiary")
                glyph.width = 18
                children.append(glyph)
            }
            var title = text(label, size: 12, color: enabled ? "primary" : "secondary")
            title.grow = true
            title.lineLimit = 1
            children.append(title)
            var row = stack("row", children, spacing: 8, padding: [8, 6], grow: true)
            row.cornerRadius = 6
            row.hoverBackground = enabled ? "primary/0.08" : nil
            row.opacity = enabled ? 1 : 0.45
            row.action = enabled ? action : nil
            return row
        }

        var piece = Piece(kind: "button")
        piece.icon = showsIcon ? iconName : nil
        piece.label = showsLabel ? label : nil
        piece.size = size
        piece.help = label.isEmpty ? nil : label
        piece.badge = content == "download count" ? state.number("activeDownloadCount") : nil
        piece.active = active
        piece.action = action
        piece.enabled = enabled
        piece.grow = style == "pill"
        if style == "pill" {
            piece.background = active ? "accent/0.28" : "primary/0.06"
            piece.cornerRadius = 6
        }
        return piece
    }

    // MARK: Text

    private static let text: ComponentDefinition = {
        let type = "Text"
        let summary = "Shows a label or a live browser value, like the zoom level, page title or profile."
        return make(
            type: type, icon: "textformat", summary: summary,
            group: "Generic", width: 140, height: 22, uses: ["page", "downloads", "profiles"],
            props: [
                choice("content", ["text", "zoom", "find status", "title", "url", "host", "profile", "downloads"], "text", "Shows"),
                textProp("text", "Label", "Text (when Shows is Text)"),
                textProp("icon", "", "Leading icon (SF Symbol, optional)"),
                number("size", 12, min: 9, max: 32, step: 1, "Size"),
                choice("weight", ["regular", "medium", "semibold", "bold"], "regular", "Weight"),
                choice("color", ["primary", "secondary", "tertiary", "accent"], "primary", "Color"),
                choice("align", ["left", "center", "right"], "left", "Align"),
                toggle("monospaced", false, "Monospaced"),
            ],
            presets: [
                preset(type, "Heading", icon: "textformat.size.larger", group: "Generic", summary: summary, width: 160, height: 22,
                       ["content": "text", "text": "Section", "size": 12, "weight": "semibold"]),
                preset(type, "Caption", icon: "textformat.size.smaller", group: "Generic", summary: summary, width: 160, height: 18,
                       ["content": "text", "text": "Label", "size": 11, "weight": "medium", "color": "secondary"]),
                preset(type, "Page title", icon: "doc.text", group: "Navigation", summary: summary, width: 180, height: 22,
                       ["content": "title", "size": 12, "weight": "medium"]),
                preset(type, "Current URL", icon: "link", group: "Navigation", summary: summary, width: 220, height: 22,
                       ["content": "url", "size": 12, "color": "secondary"]),
                preset(type, "Zoom level", icon: "plus.magnifyingglass", group: "Find & zoom",
                       summary: "Shows the current page zoom percentage.", width: 108, height: 32,
                       ["content": "zoom", "icon": "magnifyingglass", "size": 18, "weight": "bold", "align": "center", "monospaced": true]),
                preset(type, "Match status", icon: "text.magnifyingglass", group: "Find & zoom",
                       summary: "Shows when Find in Page found no match.", width: 64, height: 22,
                       ["content": "find status", "size": 11, "color": "secondary", "align": "right"]),
                preset(type, "Active profile", icon: "person.circle", group: "Settings", summary: summary, width: 140, height: 20,
                       ["content": "profile", "size": 11, "weight": "medium", "color": "secondary"]),
            ],
            previews: [ComponentPreviewRule(prop: "content", equals: "zoom", kind: "zoom", state: nil)]
        )
    }()

    private static func renderText(_ props: [String: JSONValue], _ state: State) -> Piece {
        let content = props["content"]?.string ?? "text"
        let value: String
        switch content {
        case "zoom":
            value = state.optionalString("page", "zoomFlash") ?? state.string("page", "zoomText")
        case "find status":
            let matched = state.value("page", "find", "matched")?.bool
            value = !state.string("page", "find", "query").isEmpty && matched == false ? "No match" : ""
        case "title":
            let title = state.string("title")
            value = title.isEmpty ? "New Tab" : title
        case "url":
            value = displayAddress(state.string("url"))
        case "host":
            value = state.string("host")
        case "profile":
            value = state.string("profiles", "activeName")
        case "downloads":
            let active = Int(state.number("activeDownloadCount") ?? 0)
            value = active > 0 ? "\(active) downloading" : "\(state.array("downloads").count) downloads"
        default:
            value = props["text"]?.string ?? ""
        }

        let size = props["size"]?.number ?? 12
        let align = props["align"]?.string ?? "left"
        let iconName = (props["icon"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        var children: [Piece] = []
        if align == "center" || align == "right" { children.append(Piece(kind: "spacer")) }
        if !value.isEmpty {
            if !iconName.isEmpty {
                children.append(icon(iconName, size: max(10, (size * 0.78).rounded()), color: "secondary"))
            }
            var label = text(value, size: size, color: props["color"]?.string ?? "primary")
            label.weight = props["weight"]?.string ?? "regular"
            label.monospaced = props["monospaced"]?.bool ?? false
            label.lineLimit = 1
            label.truncate = content == "url" ? "middle" : "tail"
            children.append(label)
        }
        if align == "center" || align == "left" { children.append(Piece(kind: "spacer")) }
        var row = stack("row", children, spacing: 6, grow: true)
        row.align = "center"
        return row
    }

    // MARK: Field

    private static let field: ComponentDefinition = {
        let type = "Field"
        return make(
            type: type, icon: "character.textbox",
            summary: "A text field for an address bar, Find in Page, or an input a list reads.",
            group: "Generic", width: 280, height: 32, uses: ["address", "page", "inputs"],
            props: [
                choice("content", ["address", "find", "input"], "address", "For"),
                textProp("input", "", "Input name (when For is input)"),
                textProp("linked", "", "List it steers (like list:Suggestions)"),
                textProp("placeholder", "", "Placeholder (empty uses default)"),
                choice("style", ["bar", "prominent", "plain"], "bar", "Style"),
                number("size", 13, min: 11, max: 24, step: 1, "Text size"),
                toggle("showIcon", true, "Show icon"),
            ],
            presets: [
                preset(type, "Address field", icon: "magnifyingglass", group: "Navigation",
                       summary: "Type an address or search. Typing opens the panel around a Suggestions list.", width: 460, height: 32,
                       ["content": "address", "linked": "list:Suggestions", "style": "bar", "size": 13, "showIcon": true]),
                preset(type, "Address prompt", icon: "magnifyingglass", group: "Navigation",
                       summary: "A larger address field for a centered panel.", width: 500, height: 46,
                       ["content": "address", "linked": "list:Suggestions", "style": "prominent", "size": 18, "showIcon": true]),
                preset(type, "Find field", icon: "text.magnifyingglass", group: "Find & zoom",
                       summary: "Search text on the active page. Return finds next; ⇧Return finds previous.", width: 200, height: 30,
                       ["content": "find", "style": "plain", "size": 13, "showIcon": true]),
            ],
            roles: [
                ComponentRoleRule(role: "address", prop: "content", equals: "address"),
                ComponentRoleRule(role: "find", prop: "content", equals: "find"),
                ComponentRoleRule(role: "input", prop: "content", equals: "input"),
            ],
            previews: [ComponentPreviewRule(prop: "content", equals: "find", kind: "find",
                                            state: ["page": ["find": ["query": "", "matched": nil, "focus": 0]]])]
        )
    }()

    /// The Field's own close hook: closing a find field clears the search, closing an address field ends editing.
    static func fieldOnClose(_ props: [String: JSONValue]) -> PieceAction? {
        switch props["content"]?.string ?? "address" {
        case "find": cmd("clearFind")
        case "address": cmd("endAddress")
        default: nil
        }
    }

    private static func renderField(_ props: [String: JSONValue], _ state: State) -> Piece {
        let content = props["content"]?.string ?? "address"
        let style = props["style"]?.string ?? "bar"
        let size = props["size"]?.number ?? 13
        let showIcon = props["showIcon"]?.bool ?? true
        let linked = props["linked"]?.string ?? ""
        let placeholder = props["placeholder"]?.string ?? ""
        // ↑ and ↓ move through the linked list's rows; Tab goes to the list's provider.
        var steering: [String: PieceAction] = [:]
        if !linked.isEmpty {
            steering = [
                "up": cmd("moveSelection", ["list": AnyJSON(linked), "by": AnyJSON(-1)]),
                "down": cmd("moveSelection", ["list": AnyJSON(linked), "by": AnyJSON(1)]),
                "tab": cmd("listKey", ["list": AnyJSON(linked), "key": AnyJSON("tab")]),
            ]
        }
        let editing = state.bool("address", "editing")

        func frame(_ children: [Piece]) -> Piece {
            switch style {
            case "bar":
                var row = stack("row", children, spacing: 8, padding: [10, 6], grow: true)
                row.cornerRadius = 8
                row.background = "primary/0.06"
                row.border = content == "address" && editing ? "accent/0.65" : "secondary/0.22"
                return row
            case "prominent":
                return stack("row", children, spacing: 10, padding: [14, 10], grow: true)
            default:
                return stack("row", children, spacing: 6, padding: [6, 6], grow: true)
            }
        }
        func magnifier(_ size: Double) -> Piece? { showIcon ? icon("magnifyingglass", size: size, color: "secondary") : nil }

        var field = Piece(kind: "textField")
        field.size = size
        field.selectAll = true
        field.grow = true

        switch content {
        case "find":
            field.text = state.string("page", "find", "query")
            field.focusKey = state.number("page", "find", "focus")
            field.placeholder = placeholder.isEmpty ? "Find in page" : placeholder
            field.autofocus = true
            field.onChange = cmd("find")
            field.onSubmit = cmd("findNext")
            field.onKey = ["shift+enter": cmd("findPrevious"), "escape": PieceAction(kind: .close)]
            return frame([magnifier(12), field].compactMap { $0 })
        case "input":
            let name = props["input"]?.string ?? ""
            field.text = state.string("inputs", name)
            field.placeholder = placeholder.isEmpty ? "Type to search" : placeholder
            field.onChange = cmd("setInput", ["name": AnyJSON(name)])
            field.onBlur = cmd("blurInput", AnyJSON(name))
            field.onSubmit = cmd("chooseSelection", ["list": AnyJSON(linked)])
            field.onKey = steering.merging(["escape": cmd("setInput", ["name": AnyJSON(name), "text": AnyJSON("")])]) { _, new in new }
            return frame([magnifier(12), field].compactMap { $0 })
        default:
            let security = state.string("page", "security")
            let warn = security == "insecure" || security == "certificateError"
            let url = state.string("url")
            var leading: Piece?
            if showIcon {
                if editing || url.isEmpty {
                    leading = icon("magnifyingglass", size: max(12, (size * 0.78).rounded()), color: "secondary")
                } else {
                    leading = icon(state.string("page", "securityIcon"), size: 12,
                                   color: warn ? securityColor[security] : "secondary")
                    leading?.help = state.string("page", "securityLabel")
                }
            }
            field.text = editing ? state.string("address", "text") : url
            field.focusKey = state.number("address", "focus")
            field.placeholder = placeholder.isEmpty ? "Search or enter website" : placeholder
            field.autofocus = editing
            field.onFocus = cmd("focusAddress")
            field.onBlur = cmd("blurAddress")
            field.onChange = cmd("typeAddress")
            // Return picks the row the arrow keys are on, else opens what's typed.
            field.onSubmit = linked.isEmpty
                ? cmd("submitAddress")
                : cmd("chooseSelection", ["list": AnyJSON(linked), "otherwise": AnyJSON("submitAddress")])
            field.onKey = steering.merging(["escape": cmd("endAddress")]) { _, new in new }
            return frame([leading, field].compactMap { $0 })
        }
    }

    // MARK: Picker

    private static let picker: ComponentDefinition = {
        let type = "Picker"
        let summary = "Pick one option for a browser setting, such as bezel style, search engine, or profile."
        return make(
            type: type, icon: "slider.horizontal.3", summary: summary,
            group: "Generic", width: 256, height: 30, uses: ["settings", "profiles"],
            props: [
                choice("content", ["bezel style", "search engine", "profile"], "bezel style", "Setting"),
                choice("direction", ["row", "column"], "row", "Layout"),
            ],
            presets: [
                preset(type, "Bezel style", icon: "macwindow", group: "Settings", summary: summary, width: 256, height: 30,
                       ["content": "bezel style", "direction": "row"]),
                preset(type, "Search engine", icon: "magnifyingglass", group: "Settings", summary: summary, width: 256, height: 30,
                       ["content": "search engine", "direction": "row"]),
                preset(type, "Profile", icon: "person.2", group: "Settings", summary: summary, width: 256, height: 30,
                       ["content": "profile", "direction": "row"]),
            ]
        )
    }()

    private static func renderPicker(_ props: [String: JSONValue], _ state: State) -> Piece {
        let isColumn = props["direction"]?.string == "column"
        let options: [(label: String, selected: Bool, action: PieceAction)]
        switch props["content"]?.string ?? "bezel style" {
        case "search engine":
            let current = state.string("settings", "searchEngine")
            options = state.array("settings", "searchEngines").map { engine in
                let id = engine["id"]?.string ?? ""
                return (engine["label"]?.string ?? id, id == current, cmd("setSearchEngine", AnyJSON(id)))
            }
        case "profile":
            options = state.array("profiles", "items").map { profile in
                let id = profile["id"]?.string ?? ""
                return (profile["name"]?.string ?? id, profile["isActive"]?.bool ?? false, cmd("switchProfile", AnyJSON(id)))
            }
        default:
            let current = state.string("settings", "bezelStyle")
            options = state.array("settings", "bezelStyles").map { style in
                let id = style["id"]?.string ?? ""
                return (style["label"]?.string ?? id, id == current, cmd("setBezelStyle", AnyJSON(id)))
            }
        }
        let scrollable = options.count > 4
        let buttons = options.map { option in
            var segment = Piece(kind: "button")
            segment.label = option.label
            segment.active = option.selected
            segment.action = option.action
            segment.grow = isColumn || !scrollable
            segment.background = option.selected ? "accent/0.28" : "primary/0.06"
            segment.cornerRadius = 6
            return segment
        }
        if scrollable {
            var scroll = stack("scroll", buttons, spacing: 6)
            scroll.direction = isColumn ? "column" : "row"
            return scroll
        }
        return stack(isColumn ? "column" : "row", buttons, spacing: 6, grow: true)
    }

    // MARK: Divider

    private static let divider: ComponentDefinition = make(
        type: "Divider", icon: "minus", summary: "A subtle line to separate sections inside a panel.",
        group: "Generic", width: 240, height: 8, uses: [],
        props: [
            choice("direction", ["horizontal", "vertical"], "horizontal", "Direction"),
            number("opacity", 0.14, min: 0.04, max: 0.5, step: 0.02, "Opacity"),
        ],
        presets: [
            preset("Divider", "Vertical divider", icon: "line.diagonal", group: "Generic",
                   summary: "A subtle line to separate sections inside a panel.", width: 8, height: 24, ["direction": "vertical"]),
        ]
    )

    private static func renderDivider(_ props: [String: JSONValue]) -> Piece {
        let opacity = min(0.5, max(0.04, props["opacity"]?.number ?? 0.14))
        let background = "primary/" + String(format: "%.2f", opacity)
        var line = Piece(kind: props["direction"]?.string == "vertical" ? "column" : "row")
        if props["direction"]?.string == "vertical" { line.width = 1 } else { line.height = 1 }
        line.grow = true
        line.background = background
        return stack(props["direction"]?.string == "vertical" ? "row" : "column",
                     [Piece(kind: "spacer"), line, Piece(kind: "spacer")], grow: true)
    }

    // MARK: Pieces

    private static func stack(_ kind: String, _ children: [Piece], spacing: Double? = nil, padding: [Double]? = nil,
                              grow: Bool = false) -> Piece {
        var piece = Piece(kind: kind, children: children)
        piece.spacing = spacing
        piece.padding = padding
        piece.grow = grow
        return piece
    }

    private static func text(_ value: String, size: Double, color: String?) -> Piece {
        var piece = Piece(kind: "text")
        piece.text = value
        piece.size = size
        piece.color = color
        return piece
    }

    private static func icon(_ name: String, size: Double, color: String?) -> Piece {
        var piece = Piece(kind: "icon")
        piece.icon = name
        piece.size = size
        piece.color = color
        return piece
    }

    /// An address without its scheme or trailing slash, as the address bar shows it.
    private static func displayAddress(_ url: String) -> String {
        var address = url
        for scheme in ["https://", "http://"] where address.lowercased().hasPrefix(scheme) {
            address.removeFirst(scheme.count)
            break
        }
        if address.hasSuffix("/") { address.removeLast() }
        return address
    }

    /// Reads the JSON state a control was given.
    private struct State: Sendable {
        let raw: [String: AnyJSON]

        func value(_ path: String...) -> AnyJSON? { value(path) }

        func value(_ path: [String]) -> AnyJSON? {
            guard let first = path.first else { return nil }
            var current = raw[first]
            for key in path.dropFirst() { current = current?[key] }
            return current
        }

        func string(_ path: String...) -> String { value(path)?.string ?? "" }
        func optionalString(_ path: String...) -> String? { value(path)?.string }
        func bool(_ path: String...) -> Bool { value(path)?.bool ?? false }
        func number(_ path: String...) -> Double? { value(path)?.number }
        func array(_ path: String...) -> [AnyJSON] { value(path)?.array ?? [] }
    }
}
