import AppKit
import SwiftUI

// Thin bridge forwarding BrowserState add-on hooks to `AriaSDK`.
// All domain state builders, caching, favicon lookups, and command handlers live in AriaSDK.swift.

extension BrowserState {
    func addonState(isDefaultBrowser: Bool, uses: Set<String>, includeHistoryData: Bool = true) -> RuntimeState {
        sdk.state(for: self, isDefaultBrowser: isDefaultBrowser, uses: uses, includeHistoryData: includeHistoryData)
    }

    func addonFavicon(_ token: String) -> NSImage? {
        sdk.favicon(token, in: self)
    }

    @discardableResult
    func runAddonCommand(_ name: String, _ arg: AnyJSON?, defaultBrowser: DefaultBrowserController) -> Bool {
        sdk.execute(name, arg, in: self, defaultBrowser: defaultBrowser)
    }

    // MARK: Address suggestions

    /// Suggestions for what's typed in an address field: open tabs, sites and pages from
    /// history. `completion` is what the top site or page would complete the typing to.
    func addressSuggestions(_ typed: String) -> AnyJSON {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = Self.normalizedQuery(trimmed)
        let openTabURLs = Set(tabs.compactMap { $0.url?.absoluteString })
        let sites = siteSuggestions(query: query)
        var items: [AnyJSON] = openTabSuggestions(query: query).map { tab in
            ["id": AnyJSON("tab-\(tab.id.uuidString)"), "kind": "tab", "title": AnyJSON(tab.displayTitle),
             "subtitle": AnyJSON(tab.addressText), "address": AnyJSON(tab.addressText),
             "tabId": AnyJSON(tab.id.uuidString), "favicon": AnyJSON("tab:\(tab.id.uuidString)")]
        }
        items += sites.map { site in
            ["id": AnyJSON("site-\(site.id)"), "kind": "site", "title": AnyJSON(site.displayTitle),
             "subtitle": AnyJSON(site.displayURL), "address": AnyJSON(site.displayURL), "favicon": AnyJSON("site:\(site.host)")]
        }
        let pages = pageSuggestions(query: query, topSite: sites.first, openTabURLs: openTabURLs)
        items += pages.map { page in
            ["id": AnyJSON("page-\(page.id)"), "kind": "page", "title": AnyJSON(page.displayTitle),
             "subtitle": AnyJSON(page.displayURL), "address": AnyJSON(page.url.absoluteString),
             "favicon": AnyJSON("page:\(page.url.absoluteString)")]
        }
        items = Array(items.prefix(7))
        let completion = (sites.map(\.displayURL) + pages.map(\.displayURL)).first { candidate in
            !trimmed.isEmpty && candidate.lowercased().hasPrefix(trimmed.lowercased()) && candidate.count > trimmed.count
        }
        return ["query": AnyJSON(typed), "items": .array(items), "completion": AnyJSON(completion)]
    }

    private func openTabSuggestions(query: String) -> [BrowserTab] {
        let candidates = tabs.filter { $0.url != nil && $0.id != selectedTabID }
        guard !query.isEmpty else { return Array(candidates.prefix(3)) }
        let strict = candidates.filter { tabMatches($0, query: query, allowWWWFallback: false) }
        let matches = strict.isEmpty ? candidates.filter { tabMatches($0, query: query, allowWWWFallback: true) } : strict
        return Array(matches.sorted { tabScore($0, query: query) > tabScore($1, query: query) }.prefix(3))
    }

    private func siteSuggestions(query: String) -> [BrowserAutocompleteSite] {
        guard !query.isEmpty, !query.contains("/") else { return [] }
        return Array(autocompleteSites
            .filter { site in
                [site.host, site.registrableDomain, site.subdomain ?? "", site.displayTitle]
                    .contains { Self.normalizedQuery($0).contains(query) }
            }
            .sorted { siteScore($0, query: query) > siteScore($1, query: query) }
            .prefix(3))
    }

    private func pageSuggestions(query: String, topSite: BrowserAutocompleteSite?,
                                 openTabURLs: Set<String>) -> [BrowserAutocompletePage] {
        guard !query.isEmpty else { return [] }
        let domainPages = topSite.map {
            query == Self.normalizedQuery($0.host) || query == Self.normalizedQuery($0.registrableDomain)
        } ?? false
        guard domainPages || query.contains("/") || query.contains(" ") else { return [] }
        return Array(autocompletePages
            .filter { page in
                !openTabURLs.contains(page.url.absoluteString) && (topSite?.host == page.host
                    || [page.displayTitle, page.displayURL, page.host].contains { Self.normalizedQuery($0).contains(query) })
            }
            .sorted { pageScore($0, query: query, topSite: topSite) > pageScore($1, query: query, topSite: topSite) }
            .prefix(3))
    }

    private func tabMatches(_ tab: BrowserTab, query: String, allowWWWFallback: Bool) -> Bool {
        let host = (tab.url?.host() ?? "").lowercased()
        return Self.normalizedQuery(tab.displayTitle).contains(query)
            || Self.normalizedQuery(tab.addressText).contains(query)
            || (allowWWWFallback ? host.removingWWWPrefix : host).contains(query)
    }

    private func tabScore(_ tab: BrowserTab, query: String) -> Int {
        let host = (tab.url?.host() ?? "").lowercased()
        let title = Self.normalizedQuery(tab.displayTitle)
        if host == query { return 1000 }
        if host.hasPrefix(query) { return 800 }
        if title.hasPrefix(query) { return 600 }
        if host.contains(query) { return 450 }
        if title.contains(query) { return 300 }
        return 0
    }

    private func siteScore(_ site: BrowserAutocompleteSite, query: String) -> Int {
        let names = [site.host, site.registrableDomain, site.subdomain ?? ""].map(Self.normalizedQuery)
        let match = names.contains(query) ? 2000 : names.contains { $0.hasPrefix(query) } ? 1500 : 800
        return match + min(site.visitCount, 500)
    }

    private func pageScore(_ page: BrowserAutocompletePage, query: String, topSite: BrowserAutocompleteSite?) -> Int {
        let boost = topSite?.host == page.host ? 1000 : 0
        let prefixed = Self.normalizedQuery(page.displayTitle).hasPrefix(query) || Self.normalizedQuery(page.displayURL).hasPrefix(query)
        return boost + (prefixed ? 600 : 250) + min(page.visitCount, 500)
    }

    private static func normalizedQuery(_ value: String) -> String {
        var value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("http://") { value.removeFirst(7) } else if value.hasPrefix("https://") { value.removeFirst(8) }
        return value.removingWWWPrefix
    }
}

// MARK: Default browser

/// Whether Aria is the default browser, and making it so.
@MainActor
final class DefaultBrowserController: ObservableObject {
    static let shared = DefaultBrowserController()

    @Published private(set) var isDefaultBrowser = false
    @Published private(set) var isUpdating = false

    private let urlSchemes = ["http", "https"]

    func refresh() {
        let value = urlSchemes.allSatisfy(Self.isCurrentAppDefaultHandler(for:))
        if value != isDefaultBrowser { isDefaultBrowser = value }
    }

    func setAsDefaultBrowser() {
        guard !isUpdating else { return }
        isUpdating = true
        Task { @MainActor in
            for scheme in urlSchemes {
                try? await Self.setCurrentAppAsDefaultHandler(for: scheme)
            }
            refresh()
            isUpdating = false
        }
    }

    private static func isCurrentAppDefaultHandler(for scheme: String) -> Bool {
        guard let probeURL = URL(string: "\(scheme)://example.com"),
              let defaultApplicationURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL),
              let defaultBundleIdentifier = Bundle(url: defaultApplicationURL)?.bundleIdentifier,
              let currentBundleIdentifier = Bundle.main.bundleIdentifier else {
            return false
        }
        return defaultBundleIdentifier == currentBundleIdentifier
    }

    private static func setCurrentAppAsDefaultHandler(for scheme: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
