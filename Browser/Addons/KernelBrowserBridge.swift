import AppKit
import Foundation
import WebKit

/// `kernel.browser` for service add-ons with the `"browser"` permission: lists, opens, navigates and
/// closes tabs, runs scripts in pages, and takes screenshots, across the active profile's windows.
///
/// Aria's own pages (`browser://…`, including saved passwords) can't be opened, read, scripted or captured.
@MainActor
final class KernelBrowserBridge {
    static let shared = KernelBrowserBridge()

    /// Scripts run here by default, apart from the page's own scripts and other add-ons' page scripts.
    private static let isolatedWorld = WKContentWorld.world(name: "AriaKernelBrowser")

    enum BridgeError: LocalizedError {
        case noWindow
        case unknownPage(String)
        case invalidAddress(String)
        case internalPage
        case notLoaded
        case timedOut(String)
        case unknownOperation(String)
        case script(String)

        var errorDescription: String? {
            switch self {
            case .noWindow: "No Aria window is open."
            case .unknownPage(let id): "No open tab has the id \"\(id)\"."
            case .invalidAddress(let address): "\"\(address)\" isn't a web address Aria can open (only http and https)."
            case .internalPage: "Aria’s own pages (browser://) can’t be read, scripted or captured."
            case .notLoaded: "That tab hasn’t loaded a page yet. Select it or navigate it first."
            case .timedOut(let what): "Timed out waiting for \(what)."
            case .unknownOperation(let op): "Unknown browser operation \"\(op)\"."
            case .script(let message): message
            }
        }
    }

    func perform(_ op: String, args: AnyJSON) async throws -> AnyJSON {
        switch op {
        case "pages":
            return .array(windows().flatMap { window in
                window.browser.pages.open.map { describe($0, in: window) }
            })

        case "open":
            let browser = try frontBrowser()
            let url = try webURL(args["url"]?.string ?? "", browser: browser)
            let tab = browser.openKernelPage(url: url, background: args["background"]?.bool == true)
            if args["wait"]?.bool != false {
                try await waitForLoad(tab, timeout: timeout(args, default: 20))
            }
            return describe(tab)

        case "navigate":
            let (browser, tab) = try resolve(args)
            let url = try webURL(args["url"]?.string ?? "", browser: browser)
            browser.loadKernelURL(url, in: tab)
            if args["wait"]?.bool != false {
                try await waitForLoad(tab, timeout: timeout(args, default: 20))
            }
            return describe(tab)

        case "back", "forward", "reload":
            let (browser, tab) = try resolve(args)
            switch op {
            case "back": browser.goBack(pageID: tab.id)
            case "forward": browser.goForward(pageID: tab.id)
            default: browser.reloadOrStop(pageID: tab.id)
            }
            if args["wait"]?.bool != false {
                try await waitForLoad(tab, timeout: timeout(args, default: 20))
            }
            return describe(tab)

        case "select":
            let (browser, tab) = try resolve(args, requireID: true)
            browser.focusPage(id: tab.id)
            return describe(tab)

        case "close":
            let (browser, tab) = try resolve(args, requireID: true)
            browser.closePage(id: tab.id)
            return .bool(true)

        case "waitForLoad":
            let (_, tab) = try resolve(args)
            try await waitForLoad(tab, timeout: timeout(args, default: 20))
            return describe(tab)

        case "eval":
            let (browser, tab) = try resolve(args)
            try await requireWebPage(tab, in: browser)
            let world = args["world"]?.string == "page" ? WKContentWorld.page : Self.isolatedWorld
            return try await evaluate(
                args["code"]?.string ?? "",
                arguments: args["args"]?.object ?? [:],
                in: tab,
                world: world,
                timeout: timeout(args, default: 10)
            )

        case "screenshot":
            let (browser, tab) = try resolve(args)
            try await requireWebPage(tab, in: browser)
            let maxWidth = args["maxWidth"]?.number.map { CGFloat(max(200, min($0, 4000))) } ?? 1280
            guard let image = await tab.takeSnapshot(),
                  let encoded = Self.jpeg(image, maxWidth: maxWidth) else {
                throw BridgeError.script("The page couldn’t be captured.")
            }
            return [
                "mimeType": "image/jpeg",
                "data": .string(encoded.data.base64EncodedString()),
                "width": AnyJSON(Int(encoded.size.width)),
                "height": AnyJSON(Int(encoded.size.height)),
            ]

        case "console":
            let browser: BrowserState
            if args["pageId"]?.string != nil {
                browser = try resolve(args).browser
            } else {
                browser = try frontBrowser()
            }
            let limit = Int(args["limit"]?.number ?? 50)
            let level = args["level"]?.string
            let messages = browser.consoleMessages
                .filter { level == nil || $0.level == level }
                .suffix(max(1, min(limit, 500)))
            return .array(messages.map { message in
                [
                    "level": .string(message.level),
                    "message": .string(message.message),
                    "url": AnyJSON(message.url),
                    "source": .string(message.source),
                    "time": .number(message.date.timeIntervalSince1970),
                ]
            })

        default:
            throw BridgeError.unknownOperation(op)
        }
    }

    // MARK: - Windows and tabs

    private struct Window {
        let index: Int
        let browser: BrowserState
    }

    private func windows() -> [Window] {
        let profileID = ProfileStore.shared.activeProfile.id
        return BrowserWindowCoordinator.shared.browsers
            .filter { $0.activeProfileID == profileID }
            .enumerated()
            .map { Window(index: $0.offset, browser: $0.element) }
    }

    /// The window the user is working in: the key or main window, else the first one.
    private func frontBrowser() throws -> BrowserState {
        let all = windows().map(\.browser)
        let front = all.first { $0.focusedPage?.webView.window?.isKeyWindow == true }
            ?? all.first { $0.focusedPage?.webView.window?.isMainWindow == true }
            ?? all.first
        guard let front else { throw BridgeError.noWindow }
        return front
    }

    /// The tab named by `args.pageId`, or the front window's active tab.
    private func resolve(_ args: AnyJSON, requireID: Bool = false) throws -> (browser: BrowserState, tab: BrowserPage) {
        if let raw = args["pageId"]?.string, !raw.isEmpty {
            guard let id = UUID(uuidString: raw) else { throw BridgeError.unknownPage(raw) }
            for window in windows() {
                if let tab = window.browser.pages.open.first(where: { $0.id == id }) {
                    return (window.browser, tab)
                }
            }
            throw BridgeError.unknownPage(raw)
        }
        if requireID { throw BridgeError.unknownPage("") }
        let browser = try frontBrowser()
        guard let tab = browser.focusedPage else { throw BridgeError.script("The front window has no active tab.") }
        return (browser, tab)
    }

    private func describe(_ tab: BrowserPage, in window: Window? = nil) -> AnyJSON {
        let owner = window?.browser ?? windows().first { $0.browser.pages.open.contains { $0 === tab } }?.browser
        let index = window?.index ?? windows().first { $0.browser === owner }?.index ?? 0
        return [
            "id": .string(tab.id.uuidString.lowercased()),
            "title": .string(tab.displayTitle),
            "url": AnyJSON(tab.currentURL?.absoluteString),
            "active": .bool(owner?.focusedPageID == tab.id),
            "loading": .bool(tab.isLoading),
            "canGoBack": .bool(tab.canGoBack),
            "canGoForward": .bool(tab.canGoForward),
            "window": AnyJSON(index),
        ]
    }

    private func webURL(_ address: String, browser: BrowserState) throws -> URL {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = BrowserNavigation.url(from: trimmed, searchEngine: browser.searchEngine),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw BridgeError.invalidAddress(trimmed)
        }
        return url
    }

    /// Refuses Aria's own pages, and loads a restored background tab that hasn't loaded its page yet.
    private func requireWebPage(_ tab: BrowserPage, in browser: BrowserState) async throws {
        if BrowserNavigation.isInternalPageURL(tab.currentURL) || BrowserInternalPage.page(for: tab.url) != nil {
            throw BridgeError.internalPage
        }
        if tab.webView.url == nil, browser.startDeferredKernelLoad(for: tab) {
            try await waitForLoad(tab, timeout: 20)
        }
        if tab.webView.url == nil {
            throw BridgeError.notLoaded
        }
    }

    private func timeout(_ args: AnyJSON, default seconds: Double) -> Double {
        guard let ms = args["timeoutMs"]?.number, ms.isFinite else { return seconds }
        return max(0.1, min(ms / 1000, 120))
    }

    // MARK: - Loading

    /// Waits until `tab` finishes loading. A load that hasn't started yet gets a short grace period
    /// (longer for a tab whose WebView is still being mounted).
    private func waitForLoad(_ tab: BrowserPage, timeout: Double) async throws {
        let start = Date()
        let grace: TimeInterval = tab.webView.url == nil ? 3 : 0.5
        var sawLoading = tab.isLoading
        while true {
            let elapsed = Date().timeIntervalSince(start)
            if tab.isLoading {
                sawLoading = true
            } else if sawLoading || elapsed > grace {
                return
            }
            if elapsed > timeout {
                throw BridgeError.timedOut("the page to load")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - Scripts

    /// Runs `code` as the body of an async function, so it can `await` and must `return` its result.
    private func evaluate(
        _ code: String,
        arguments: [String: AnyJSON],
        in tab: BrowserPage,
        world: WKContentWorld,
        timeout: Double
    ) async throws -> AnyJSON {
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError.script("No script to run.")
        }
        let webView = tab.webView
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AnyJSON, Error>) in
            let once = ResumeOnce(continuation)
            webView.callAsyncJavaScript(
                code,
                arguments: arguments.mapValues(\.foundation),
                in: nil,
                in: world
            ) { result in
                switch result {
                case .success(let value):
                    once.resume(.success(AnyJSON.fromFoundation(value)))
                case .failure(let error):
                    once.resume(.failure(BridgeError.script(Self.scriptErrorMessage(error))))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                once.resume(.failure(BridgeError.timedOut("the script")))
            }
        }
    }

    private static func scriptErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String {
            return message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message
        }
        return nsError.localizedDescription
    }

    /// Resumes a continuation once, whichever of the script and its timeout finishes first.
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<AnyJSON, Error>?

        init(_ continuation: CheckedContinuation<AnyJSON, Error>) {
            self.continuation = continuation
        }

        func resume(_ result: Result<AnyJSON, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }

    // MARK: - Screenshots

    private static func jpeg(_ image: NSImage, maxWidth: CGFloat) -> (data: Data, size: CGSize)? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let sourceWidth = CGFloat(cgImage.width)
        let sourceHeight = CGFloat(cgImage.height)
        let scale = min(1, maxWidth / max(sourceWidth, 1))
        let width = max(1, Int((sourceWidth * scale).rounded()))
        let height = max(1, Int((sourceHeight * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        context.cgContext.interpolationQuality = .high
        context.cgContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
        return (data, CGSize(width: width, height: height))
    }
}
