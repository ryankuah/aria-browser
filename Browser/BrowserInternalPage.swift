import Foundation
import os

enum BrowserSettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case addons
    case layout
    case pages
    case keybinds
    case profiles

    static func resolve(_ route: String?) -> Self {
        return route.flatMap(Self.init(rawValue:)) ?? .general
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .addons: "Add-ons"
        case .layout: "Layout"
        case .pages: "Pages"
        case .keybinds: "Keybinds"
        case .profiles: "Profiles"
        }
    }

    var iconSystemName: String {
        switch self {
        case .general: "gearshape"
        case .addons: "puzzlepiece.extension"
        case .layout: "rectangle.3.group"
        case .pages: "doc.on.doc"
        case .keybinds: "command"
        case .profiles: "person.2"
        }
    }
}

struct RegisteredComponentPage: Equatable, Sendable {
    let route: String
    let componentType: String
    let title: String
    let iconSystemName: String
}

enum BrowserInternalPage: Equatable, Hashable, Sendable {
    case settings(section: BrowserSettingsSection)
    /// Saved logins and passkeys, at `browser://passwords`.
    case passwords
    case component(route: String)

    static let scheme = "browser"
    static let reservedRoutes: Set<String> = ["settings", "preferences", passwordsRoute]
    static let passwordsRoute = "passwords"
    static let settings = BrowserInternalPage.settings(section: .general)

    private static let registeredPagesLock = OSAllocatedUnfairLock(initialState: [String: RegisteredComponentPage]())

    static func registerComponentPages(_ definitions: [ComponentDefinition]) {
        var map: [String: RegisteredComponentPage] = [:]
        for definition in definitions where definition.opensAs == .page && !definition.pageRoute.isEmpty {
            map[definition.pageRoute] = RegisteredComponentPage(
                route: definition.pageRoute,
                componentType: definition.type,
                title: definition.title,
                iconSystemName: definition.icon
            )
        }
        let snapshot = map
        registeredPagesLock.withLock { $0 = snapshot }
    }

    static func registeredPage(for route: String) -> RegisteredComponentPage? {
        registeredPagesLock.withLock { $0[route.lowercased()] }
    }

    static func isValidRouteSlug(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first,
              (first >= 97 && first <= 122) || (first >= 48 && first <= 57) else {
            return false
        }
        return bytes.allSatisfy { b in
            (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45
        }
    }

    var isSettings: Bool {
        if case .settings = self { return true }
        return false
    }

    var route: String {
        switch self {
        case .settings(let section):
            return section == .general ? "settings" : "settings/\(section.rawValue)"
        case .passwords:
            return Self.passwordsRoute
        case .component(let route):
            return route
        }
    }

    var url: URL {
        URL(string: "\(Self.scheme)://\(route)")!
    }

    var title: String {
        switch self {
        case .settings(let section):
            return section == .general ? "Settings" : "Settings — \(section.title)"
        case .passwords:
            return "Passwords"
        case .component(let route):
            return Self.registeredPage(for: route)?.title ?? route.capitalized
        }
    }

    var iconSystemName: String {
        switch self {
        case .settings(let section):
            return section.iconSystemName
        case .passwords:
            return "key"
        case .component(let route):
            return Self.registeredPage(for: route)?.iconSystemName ?? "doc.richtext"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .settings, .passwords:
            return true
        case .component(let route):
            return Self.registeredPage(for: route) != nil
        }
    }

    static func page(for url: URL?) -> BrowserInternalPage? {
        guard let url,
              url.scheme?.lowercased() == scheme else {
            return nil
        }

        let host = url.host()?.lowercased()
        let pathParts = url.path
            .split(separator: "/")
            .map { String($0).lowercased() }

        let primary = (host?.isEmpty == false ? host : pathParts.first) ?? ""
        guard !primary.isEmpty else {
            return nil
        }

        if primary == "settings" || primary == "preferences" {
            let subroute = (host?.isEmpty == false ? pathParts.first : pathParts.dropFirst().first) ?? ""
            // Settings › Page Content became the WebView's settings and this page.
            if subroute == "content" { return .passwords }
            let section = BrowserSettingsSection.resolve(subroute)
            return .settings(section: section)
        }

        if primary == passwordsRoute { return .passwords }
        return isValidRouteSlug(primary) ? .component(route: primary) : nil
    }

    static func url(from address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()

        guard lowercased == scheme || lowercased.hasPrefix("\(scheme)://") else {
            return nil
        }

        if let url = URL(string: trimmed), let page = page(for: url), page.isAvailable {
            return page.url
        }

        return nil
    }
}
