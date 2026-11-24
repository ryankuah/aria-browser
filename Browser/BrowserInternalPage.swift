import Foundation
import os

struct RegisteredComponentPage: Equatable, Sendable {
    let route: String
    let componentType: String
    let title: String
    let iconSystemName: String
}

enum BrowserInternalPage: Equatable, Hashable, Sendable {
    case settings
    case component(route: String)

    static let scheme = "browser"
    static let reservedRoutes: Set<String> = ["settings", "preferences"]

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

    var route: String {
        switch self {
        case .settings:
            return "settings"
        case .component(let route):
            return route
        }
    }

    var url: URL {
        URL(string: "\(Self.scheme)://\(route)")!
    }

    var title: String {
        switch self {
        case .settings:
            return "Settings"
        case .component(let route):
            return Self.registeredPage(for: route)?.title ?? route.capitalized
        }
    }

    var iconSystemName: String {
        switch self {
        case .settings:
            return "gearshape"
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
        let path = url.path
            .split(separator: "/")
            .first
            .map(String.init)?
            .lowercased()
        guard let rawPage = host?.isEmpty == false ? host : path, !rawPage.isEmpty else {
            return nil
        }

        switch rawPage {
        case "settings", "preferences":
            return .settings
        default:
            return isValidRouteSlug(rawPage) ? .component(route: rawPage) : nil
        }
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
