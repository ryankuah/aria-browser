import SwiftUI
import WebKit

struct ApplicationDocument: Codable, Hashable, Sendable {
    let html: String
    let contract: String
}

/// Only verified package documents are mounted here. Never attach these handlers
/// to a BrowserPage, even when both views live in the same window.
struct ApplicationSurface: NSViewRepresentable {
    struct Identity: Hashable {
        let profile: String
        let owner: PackageIdentity
        let document: ApplicationDocument
        let generation: UInt64
    }
    let document: ApplicationDocument
    let owner: PackageIdentity
    let export: String
    let range: String

    @MainActor func available(in profile: String) -> Bool {
        let runtime = AddonRuntime.shared
        let layout = LayoutStore.shared
        let name = self.document.contract
        guard runtime.isReady, !runtime.safeMode, profile == runtime.profileID,
              let definition = layout.definition(for: self.export), definition.identity == self.owner,
              definition.application == self.document, definition.services[name] == self.range,
              let provider = runtime.contractToAddon[name], let manifest = runtime.vmsByAddon[provider]?.manifest,
              layout.packageOwners[manifest.fileName] == self.owner,
              let contract = manifest.contracts[name], contract.section == nil,
              AddonSemver(contract.version)?.satisfies(self.range) == true else { return false }
        return true
    }

    func makeCoordinator() -> Host { Host(self) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.mount() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Host) { coordinator.stop() }

    @MainActor
    final class Host: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKURLSchemeHandler {
        let surface: ApplicationSurface
        let profile = ProfileStore.shared.activeProfileID
        let url = URL(string: "aria-app://mount-\(UUID().uuidString.lowercased())/index.html")!
        private weak var view: WKWebView?
        private var initialNavigation = true

        init(_ surface: ApplicationSurface) { self.surface = surface }

        func mount() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            configuration.setURLSchemeHandler(self, forURLScheme: "aria-app")
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "contract")
            let web = WKWebView(frame: .zero, configuration: configuration)
            view = web
            web.navigationDelegate = self
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: AddonRuntime.invalidated, object: nil)
            web.load(URLRequest(url: url))
            return web
        }

        @objc private func changed(_ notification: Notification) {
            guard notification.object as? String == surface.document.contract, isCurrent else { return }
            view?.evaluateJavaScript("window.dispatchEvent(new Event('ariachange'))", completionHandler: nil)
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            view?.configuration.userContentController.removeScriptMessageHandler(forName: "contract", contentWorld: .page)
            view?.stopLoading()
            view = nil
        }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard webView === view, task.request.url == url else {
                task.didFailWithError(URLError(.noPermissionsToReadFile))
                return
            }
            let header = """
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; object-src 'none'; base-uri 'none'; frame-src 'none'; form-action 'none'">
            <meta name="referrer" content="no-referrer">
            <script>
            Object.defineProperty(window,"aria",{value:Object.freeze({
              service:()=>new Proxy(Object.create(null),{get:(_,method)=>method==="then"?undefined:
                async (payload=null)=>JSON.parse(await webkit.messageHandlers.contract.postMessage({method,payload}))})
            })});
            </script>
            """
            let data = Data((header + surface.document.html).utf8)
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8"))
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard initialNavigation, webView === view, action.targetFrame?.isMainFrame == true,
                  action.request.url == url, !action.shouldPerformDownload else { decisionHandler(.cancel); return }
            initialNavigation = false
            decisionHandler(.allow)
        }

        private var isCurrent: Bool { view != nil && surface.available(in: profile) }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            let runtime = AddonRuntime.shared, name = surface.document.contract
            guard message.webView === view, message.frameInfo.isMainFrame, message.frameInfo.request.url == url,
                  let body = message.body as? [String: Any], let method = body["method"] as? String,
                  isCurrent, let spec = runtime.publicContract(name), method == "state" || spec.actions.contains(method)
            else { replyHandler(nil, "Unavailable app operation"); return }
            let input = AnyJSON.fromFoundation(body["payload"])
            let generation = runtime.reloadGeneration
            Task {
                do {
                    guard isCurrent, generation == runtime.reloadGeneration else { throw CancellationError() }
                    let output = try await runtime.request(name, method, input, from: .application(surface.owner.id))
                    guard isCurrent, generation == runtime.reloadGeneration else { throw CancellationError() }
                    replyHandler(output.jsonString(), nil)
                } catch { replyHandler(nil, "Application request rejected") }
            }
        }
    }
}

/// A disabled or replaced service removes the whole interactive document.
/// Keep the layout node so a subsequent activation can restore it.
struct InstalledApplication: View {
    let surface: ApplicationSurface
    @ObservedObject private var runtime = AddonRuntime.shared
    @ObservedObject private var profiles = ProfileStore.shared
    var body: some View {
        if surface.available(in: profiles.activeProfileID) {
            surface.id(ApplicationSurface.Identity(profile: profiles.activeProfileID, owner: surface.owner,
                                                   document: surface.document, generation: runtime.reloadGeneration))
        } else {
            Label("Application unavailable", systemImage: "puzzlepiece.extension")
                .foregroundStyle(.secondary).allowsHitTesting(false)
        }
    }
}
