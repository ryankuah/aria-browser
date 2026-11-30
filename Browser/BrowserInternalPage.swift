import Foundation
import os

enum BrowserSettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case layout
    case content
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
        case .layout: "Layout"
        case .content: "Page Content"
        case .pages: "Pages"
        case .keybinds: "Keybinds"
        case .profiles: "Profiles"
        }
    }

    var iconSystemName: String {
        switch self {
        case .general: "gearshape"
        case .layout: "rectangle.3.group"
        case .content: "doc.richtext"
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
    case component(route: String)

    static let scheme = "browser"
    static let reservedRoutes: Set<String> = ["settings", "preferences"]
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
        value.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil
    }

    var isSettings: Bool {
        if case .settings = self { return true }
        return false
    }

    var route: String {
        switch self {
        case .settings(let section):
            return section == .general ? "settings" : "settings/\(section.rawValue)"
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
        case .component(let route):
            return Self.registeredPage(for: route)?.title ?? route.capitalized
        }
    }

    var iconSystemName: String {
        switch self {
        case .settings(let section):
            return section.iconSystemName
        case .component(let route):
            return Self.registeredPage(for: route)?.iconSystemName ?? "doc.richtext"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .settings:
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
            let section = BrowserSettingsSection.resolve(subroute)
            return .settings(section: section)
        }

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
