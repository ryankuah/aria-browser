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
    func runAddonCommand(
        _ name: String,
        _ arg: AnyJSON?,
        from callerComponent: String = "",
        callerUses: Set<String> = [],
        defaultBrowser: DefaultBrowserController
    ) -> Bool {
        sdk.execute(
            name,
            arg,
            from: callerComponent,
            callerUses: callerUses,
            in: self,
            defaultBrowser: defaultBrowser
        )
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
