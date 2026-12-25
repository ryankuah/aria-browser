import Foundation
import JavaScriptCore

/// Discovered source for a single service add-on file.
struct AddonSourceFile: Equatable, Sendable {
    let fileName: String
    let source: String
    let sourceURL: URL?
    var packageID: String? = nil
}

/// Classification result when scanning the unified `Addons/` directory.
enum AddonFileClassification: Sendable {
    case addon(AddonManifest)
    case addonError(fileName: String, sourceURL: URL?, message: String)
    case component
}

/// Callback invoked when one add-on calls a method on a required contract.
typealias AddonServiceRouter = @Sendable (_ caller: String, _ contract: String, _ method: String, _ args: [AnyJSON]) async throws -> AnyJSON

/// Isolated JavaScriptCore execution environment for a single `defineAddon(...)` service add-on.
/// Each add-on gets its own `JSVirtualMachine`, `JSContext`, and serial `DispatchQueue` so
/// cross-add-on async calls never deadlock and globals cannot leak between add-ons.
final class AddonVM: @unchecked Sendable {
    let manifest: AddonManifest
    private let queue: DispatchQueue
    private let sqlite: KernelSQLiteStore
    /// Identifies this VM's SQLite handles, so a VM being torn down never closes its replacement's.
    private let sqliteOwner = UUID().uuidString
    private let fileStore: KernelFileStore
    private let network: KernelNetworkClient
    private let secrets: KernelSecretsVault
    private let router: AddonServiceRouter
    private let onEvent: @Sendable (String, String, AnyJSON) -> Void
    private let onLog: @Sendable (String, String, String) -> Void

    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var isDisposed = false

    private let pendingLock = NSLock()
    private var nextCallID: UInt64 = 0
    private var pendingInvocations: [UInt64: CheckedContinuation<AnyJSON, Error>] = [:]
    private var nextAsyncBridgeID: UInt64 = 0

    /// `kernel.http.serve` servers by id, and requests waiting for the add-on's handler to answer.
    private let httpLock = NSLock()
    private var httpServers: [Int: KernelHTTPServer] = [:]
    private var nextHTTPServerID = 0
    private var nextHTTPReplyID: UInt64 = 0
    private var pendingHTTPReplies: [UInt64: CheckedContinuation<KernelHTTPResponse, Never>] = [:]
    private static let httpHandlerTimeout: TimeInterval = 150

    init(
        manifest: AddonManifest,
        sqlite: KernelSQLiteStore,
        fileStore: KernelFileStore,
        network: KernelNetworkClient,
        secrets: KernelSecretsVault,
        router: @escaping AddonServiceRouter,
        onEvent: @escaping @Sendable (String, String, AnyJSON) -> Void,
        onLog: @escaping @Sendable (String, String, String) -> Void
    ) {
        self.manifest = manifest
        self.queue = DispatchQueue(label: "com.aria.browser.addon.\(manifest.name)", qos: .userInitiated)
        self.sqlite = sqlite
        self.fileStore = fileStore
        self.network = network
        self.secrets = secrets
        self.router = router
        self.onEvent = onEvent
        self.onLog = onLog
    }

    /// Evaluates the add-on file and awaits its `setup({ deps, kernel, addon })` lifecycle hook.
    func start(source: String, resolvedDeps: [String: String], timeoutSeconds: TimeInterval = 10) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self, !self.isDisposed else {
                    continuation.resume(throwing: AddonRuntimeError.executionFailed(addon: "Addon", message: "VM disposed."))
                    return
                }
                do {
                    try self.initializeContext(source: source, resolvedDeps: resolvedDeps)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // Now await the async setup() function inside JS.
        _ = try await invokeInternal(
            jsEntrypoint: "__ariaRunSetup",
            argsJSON: "[]",
            operation: "setup()",
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Invokes a method on one of the contracts exported by this add-on's `setup()`.
    func call(contract: String, method: String, args: [AnyJSON], timeoutSeconds: TimeInterval = 15) async throws -> AnyJSON {
        let payload = AnyJSON.object([
            "contract": .string(contract),
            "method": .string(method),
            "args": .array(args),
        ]).jsonString()
        return try await invokeInternal(
            jsEntrypoint: "__ariaInvokeService",
            argsJSON: payload,
            operation: "\(contract).\(method)",
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Delivers a kernel event to listeners registered via `kernel.events.on(name, fn)`.
    func deliverEvent(name: String, payload: AnyJSON) {
        let payloadJSON = payload.jsonString()
        queue.async { [weak self] in
            guard let self, !self.isDisposed, let ctx = self.context else { return }
            _ = ctx.objectForKeyedSubscript("__ariaDeliverEvent")?.call(withArguments: [name, payloadJSON])
        }
    }

    /// Tears down the add-on, rejects any in-flight invocations, and closes its SQLite handles.
    func dispose() {
        queue.async { [weak self] in
            guard let self, !self.isDisposed else { return }
            self.isDisposed = true
            if let ctx = self.context {
                _ = ctx.objectForKeyedSubscript("__ariaRunTeardown")?.call(withArguments: [])
            }
            self.context = nil
            self.vm = nil
            self.sqlite.closeAll(forOwner: self.sqliteOwner)
            self.stopAllHTTPServers()

            self.pendingLock.lock()
            let remaining = self.pendingInvocations
            self.pendingInvocations.removeAll()
            self.pendingLock.unlock()
            let err = AddonRuntimeError.executionFailed(addon: self.manifest.name, message: "Add-on was reloaded or stopped.")
            for (_, cont) in remaining {
                cont.resume(throwing: err)
            }
        }
    }

    // MARK: - Internal JSContext Wiring

    private func initializeContext(source: String, resolvedDeps: [String: String]) throws {
        let vm = JSVirtualMachine()
        guard let ctx = JSContext(virtualMachine: vm) else {
            throw AddonRuntimeError.executionFailed(addon: manifest.name, message: "Could not create JSContext.")
        }
        self.vm = vm
        self.context = ctx

        var lastException: String?
        ctx.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "Unknown JavaScript error."
            lastException = message
            if let self {
                self.onLog(self.manifest.name, "error", message)
            }
        }

        // 1. Completion bridge for Swift -> JS async calls.
        let completeCall: @convention(block) (Double, Bool, String) -> Void = { [weak self] rawID, ok, payloadJSON in
            guard let self else { return }
            let callID = UInt64(rawID)
            self.pendingLock.lock()
            let continuation = self.pendingInvocations.removeValue(forKey: callID)
            self.pendingLock.unlock()
            guard let continuation else { return }
            if ok {
                let parsed = AnyJSON.parseJSONString(payloadJSON) ?? .null
                continuation.resume(returning: parsed)
            } else {
                continuation.resume(throwing: AddonRuntimeError.executionFailed(addon: self.manifest.name, message: payloadJSON))
            }
        }
        ctx.setObject(completeCall, forKeyedSubscript: "__ariaCompleteCall" as NSString)

        // 2. Utilities: uuid, now, log, events.
        let uuidFn: @convention(block) () -> String = { UUID().uuidString.lowercased() }
        let nowFn: @convention(block) () -> Double = { Date().timeIntervalSince1970 }
        let logFn: @convention(block) (String, String) -> Void = { [weak self] level, msg in
            guard let self else { return }
            self.onLog(self.manifest.name, level, msg)
        }
        let emitEventFn: @convention(block) (String, String) -> Void = { [weak self] name, payloadJSON in
            guard let self else { return }
            let payload = AnyJSON.parseJSONString(payloadJSON) ?? .null
            self.onEvent(self.manifest.name, name, payload)
        }
        ctx.setObject(uuidFn, forKeyedSubscript: "__ariaUUID" as NSString)
        ctx.setObject(nowFn, forKeyedSubscript: "__ariaNow" as NSString)
        ctx.setObject(logFn, forKeyedSubscript: "__ariaLog" as NSString)
        ctx.setObject(emitEventFn, forKeyedSubscript: "__ariaEmitEvent" as NSString)

        // 3. Cross-add-on service call bridge (async Promise).
        let callServiceFn: @convention(block) (String, String, String, Double) -> Void = { [weak self] contract, method, argsJSON, rawBridgeID in
            guard let self else { return }
            let bridgeID = UInt64(rawBridgeID)
            let args = AnyJSON.parseJSONString(argsJSON)?.array ?? []
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let result = try await self.router(self.manifest.name, contract, method, args)
                    self.resolveJSBridge(id: bridgeID, ok: true, payload: result.jsonString())
                } catch {
                    self.resolveJSBridge(id: bridgeID, ok: false, payload: error.localizedDescription)
                }
            }
        }
        ctx.setObject(callServiceFn, forKeyedSubscript: "__ariaBridgeCallService" as NSString)

        // 4. SQLite kernel bridge (synchronous on this add-on's background serial queue, wrapped in Promise in JS).
        let sqliteOpenFn: @convention(block) (String) -> String = { [weak self] name in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSQLitePermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "sqlite").localizedDescription)
            }
            do {
                let handle = try self.sqlite.open(name: name, addonName: self.manifest.storageID, owner: self.sqliteOwner)
                return Self.okEnvelope(.string(handle))
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let sqliteQueryFn: @convention(block) (String, String, String, Double) -> String = { [weak self] handle, sql, paramsJSON, limit in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSQLitePermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "sqlite").localizedDescription)
            }
            let params = AnyJSON.parseJSONString(paramsJSON)?.array ?? []
            do {
                let result = try self.sqlite.query(handle: handle, owner: self.sqliteOwner, sql: sql, params: params, limit: Int(limit))
                return Self.okEnvelope(result)
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let sqliteExecFn: @convention(block) (String, String, String) -> String = { [weak self] handle, sql, paramsJSON in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSQLitePermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "sqlite").localizedDescription)
            }
            let params = AnyJSON.parseJSONString(paramsJSON)?.array ?? []
            do {
                let result = try self.sqlite.exec(handle: handle, owner: self.sqliteOwner, sql: sql, params: params)
                return Self.okEnvelope(result)
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let sqliteTxFn: @convention(block) (String, String) -> String = { [weak self] handle, opsJSON in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSQLitePermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "sqlite").localizedDescription)
            }
            let rawOps = AnyJSON.parseJSONString(opsJSON)?.array ?? []
            let ops: [(sql: String, params: [AnyJSON])] = rawOps.compactMap { item in
                guard let sql = item["sql"]?.string else { return nil }
                return (sql: sql, params: item["params"]?.array ?? [])
            }
            do {
                let result = try self.sqlite.transaction(handle: handle, owner: self.sqliteOwner, statements: ops)
                return Self.okEnvelope(result)
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let sqliteTablesFn: @convention(block) (String) -> String = { [weak self] handle in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSQLitePermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "sqlite").localizedDescription)
            }
            do {
                let result = try self.sqlite.tables(handle: handle, owner: self.sqliteOwner)
                return Self.okEnvelope(result)
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let sqliteCloseFn: @convention(block) (String) -> Void = { [weak self] handle in
            guard let self else { return }
            self.sqlite.close(handle: handle, owner: self.sqliteOwner)
        }
        ctx.setObject(sqliteOpenFn, forKeyedSubscript: "__ariaSQLiteOpen" as NSString)
        ctx.setObject(sqliteQueryFn, forKeyedSubscript: "__ariaSQLiteQuery" as NSString)
        ctx.setObject(sqliteExecFn, forKeyedSubscript: "__ariaSQLiteExec" as NSString)
        ctx.setObject(sqliteTxFn, forKeyedSubscript: "__ariaSQLiteTx" as NSString)
        ctx.setObject(sqliteTablesFn, forKeyedSubscript: "__ariaSQLiteTables" as NSString)
        ctx.setObject(sqliteCloseFn, forKeyedSubscript: "__ariaSQLiteClose" as NSString)

        // 5. Sandboxed FS kernel bridge.
        let fsOpFn: @convention(block) (String, String, String) -> String = { [weak self] op, path, payload in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasFSPermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "fs").localizedDescription)
            }
            do {
                switch op {
                case "readText":
                    let text = try self.fileStore.readText(path: path, addonName: self.manifest.storageID)
                    return Self.okEnvelope(text.map(AnyJSON.string) ?? .null)
                case "writeText":
                    try self.fileStore.writeText(path: path, text: payload, addonName: self.manifest.storageID)
                    return Self.okEnvelope(.bool(true))
                case "exists":
                    let found = try self.fileStore.exists(path: path, addonName: self.manifest.storageID)
                    return Self.okEnvelope(.bool(found))
                case "remove":
                    let removed = try self.fileStore.remove(path: path, addonName: self.manifest.storageID)
                    return Self.okEnvelope(.bool(removed))
                case "list":
                    let entries = try self.fileStore.list(path: path.isEmpty ? nil : path, addonName: self.manifest.storageID)
                    return Self.okEnvelope(.array(entries.map(AnyJSON.string)))
                default:
                    return Self.errorEnvelope("Unknown fs operation \"\(op)\".")
                }
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        ctx.setObject(fsOpFn, forKeyedSubscript: "__ariaFSOp" as NSString)

        // 6. Async HTTP(S) fetch kernel bridge.
        let fetchFn: @convention(block) (String, String, Double) -> Void = { [weak self] urlString, optionsJSON, rawBridgeID in
            guard let self else { return }
            let bridgeID = UInt64(rawBridgeID)
            let options = AnyJSON.parseJSONString(optionsJSON)
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let result = try await self.network.fetch(urlString: urlString, options: options, manifest: self.manifest)
                    self.resolveJSBridge(id: bridgeID, ok: true, payload: result.jsonString())
                } catch {
                    self.resolveJSBridge(id: bridgeID, ok: false, payload: error.localizedDescription)
                }
            }
        }
        ctx.setObject(fetchFn, forKeyedSubscript: "__ariaBridgeFetch" as NSString)

        // 6b. Kernel secrets / crypto / Touch ID (requires "secrets" permission).
        let secretsOpFn: @convention(block) (String, String) -> String = { [weak self] op, payload in
            guard let self else { return Self.errorEnvelope("VM disposed.") }
            guard self.manifest.hasSecretsPermission else {
                return Self.errorEnvelope(AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "secrets").localizedDescription)
            }
            do {
                switch op {
                case "seal":
                    return Self.okEnvelope(.string(try self.secrets.sealString(payload, owner: self.manifest.storageID)))
                case "open":
                    return Self.okEnvelope(.string(try self.secrets.openString(payload, owner: self.manifest.storageID)))
                case "randomBytes":
                    let count = Int(payload) ?? 16
                    return Self.okEnvelope(.string(try self.secrets.randomBytesBase64URL(count: count)))
                default:
                    return Self.errorEnvelope("Unknown secrets operation \"\(op)\".")
                }
            } catch {
                return Self.errorEnvelope(error.localizedDescription)
            }
        }
        let verifyUserFn: @convention(block) (String, Double) -> Void = { [weak self] reason, rawBridgeID in
            guard let self else { return }
            let bridgeID = UInt64(rawBridgeID)
            guard self.manifest.hasSecretsPermission else {
                self.resolveJSBridge(id: bridgeID, ok: false, payload: AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "secrets").localizedDescription)
                return
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let verified = await self.secrets.verifyUser(reason: reason)
                self.resolveJSBridge(id: bridgeID, ok: true, payload: AnyJSON.bool(verified).jsonString())
            }
        }
        ctx.setObject(secretsOpFn, forKeyedSubscript: "__ariaSecretsOp" as NSString)
        ctx.setObject(verifyUserFn, forKeyedSubscript: "__ariaBridgeVerifyUser" as NSString)

        // 6c. Browser tabs and pages (requires "browser" permission). Runs on the main actor.
        let browserOpFn: @convention(block) (String, String, Double) -> Void = { [weak self] op, argsJSON, rawBridgeID in
            guard let self else { return }
            let bridgeID = UInt64(rawBridgeID)
            guard self.manifest.hasBrowserPermission else {
                self.resolveJSBridge(id: bridgeID, ok: false, payload: AddonRuntimeError.permissionDenied(addon: self.manifest.name, permission: "browser").localizedDescription)
                return
            }
            let args = AnyJSON.parseJSONString(argsJSON) ?? .null
            Task { @MainActor [weak self] in
                do {
                    let result = try await KernelBrowserBridge.shared.perform(op, args: args)
                    self?.resolveJSBridge(id: bridgeID, ok: true, payload: result.jsonString())
                } catch {
                    self?.resolveJSBridge(id: bridgeID, ok: false, payload: error.localizedDescription)
                }
            }
        }
        ctx.setObject(browserOpFn, forKeyedSubscript: "__ariaBridgeBrowser" as NSString)

        // 6d. Local HTTP server (requires "serve:<port>" permission). Requests go to the add-on's handler.
        let httpServeFn: @convention(block) (String, Double) -> Void = { [weak self] optionsJSON, rawBridgeID in
            guard let self else { return }
            self.startHTTPServer(options: AnyJSON.parseJSONString(optionsJSON) ?? .null, bridgeID: UInt64(rawBridgeID))
        }
        let httpRespondFn: @convention(block) (Double, String) -> Void = { [weak self] rawReplyID, responseJSON in
            self?.completeHTTPReply(UInt64(rawReplyID), with: KernelHTTPResponse(json: AnyJSON.parseJSONString(responseJSON) ?? .null))
        }
        let httpCloseFn: @convention(block) (Double) -> Void = { [weak self] rawServerID in
            self?.stopHTTPServer(id: Int(rawServerID))
        }
        ctx.setObject(httpServeFn, forKeyedSubscript: "__ariaBridgeHTTPServe" as NSString)
        ctx.setObject(httpRespondFn, forKeyedSubscript: "__ariaHTTPRespond" as NSString)
        ctx.setObject(httpCloseFn, forKeyedSubscript: "__ariaHTTPClose" as NSString)

        // 7. Install JS runtime prelude inside this isolated context.
        let depsMapJSON = AnyJSON.object(resolvedDeps.mapValues(AnyJSON.string)).jsonString()
        let optionalKeysJSON = AnyJSON.array(manifest.optionalRequires.keys.sorted().map(AnyJSON.string)).jsonString()
        let addonMetaJSON = AnyJSON.object([
            "name": .string(manifest.name),
            "version": .string(manifest.version),
            "title": .string(manifest.title),
        ]).jsonString()

        ctx.evaluateScript(Self.jsPrelude(depsMapJSON: depsMapJSON, optionalKeysJSON: optionalKeysJSON, addonMetaJSON: addonMetaJSON))
        if let err = lastException {
            throw AddonRuntimeError.executionFailed(addon: manifest.name, message: "Prelude error: \(err)")
        }

        // 8. Evaluate the user's add-on source file.
        let transformed = Self.rewriteDefaultExport(source)
        let wrapped = """
        (function() {
          "use strict";
          const __spec = (function() {
        \(transformed)
          })();
          globalThis.__ariaAddonSpec = __spec;
        })();
        """
        lastException = nil
        ctx.evaluateScript(wrapped, withSourceURL: manifest.sourceURL)
        if let err = lastException {
            throw AddonRuntimeError.executionFailed(addon: manifest.name, message: err)
        }
    }

    // MARK: - kernel.http

    private func startHTTPServer(options: AnyJSON, bridgeID: UInt64) {
        let rawPort = options["port"]?.number ?? 0
        guard rawPort >= 1024, rawPort <= 65535, rawPort == rawPort.rounded() else {
            resolveJSBridge(id: bridgeID, ok: false, payload: "kernel.http.serve needs a port from 1024 to 65535.")
            return
        }
        let port = UInt16(rawPort)
        guard manifest.allowsServing(port: port) else {
            resolveJSBridge(id: bridgeID, ok: false, payload: AddonRuntimeError.permissionDenied(addon: manifest.name, permission: "serve:\(port)").localizedDescription)
            return
        }

        httpLock.lock()
        nextHTTPServerID += 1
        let serverID = nextHTTPServerID
        httpLock.unlock()

        let settled = NSLock()
        nonisolated(unsafe) var didSettle = false
        let settle: @Sendable (Bool, String) -> Void = { [weak self] ok, payload in
            settled.lock()
            let first = !didSettle
            didSettle = true
            settled.unlock()
            if first {
                self?.resolveJSBridge(id: bridgeID, ok: ok, payload: payload)
            } else if !ok {
                self?.onLog(self?.manifest.name ?? "Addon", "error", "Local server on port \(port) stopped: \(payload)")
            }
        }

        let server = KernelHTTPServer(port: port) { [weak self] request in
            guard let self else { return .text(503, "Add-on stopped") }
            return await self.dispatchHTTP(request, serverID: serverID)
        } onState: { [weak self] state in
            switch state {
            case .ready:
                settle(true, AnyJSON.object(["id": AnyJSON(serverID), "port": AnyJSON(Int(port))]).jsonString())
            case .failed(let message):
                self?.stopHTTPServer(id: serverID)
                settle(false, message)
            }
        }
        httpLock.lock()
        httpServers[serverID] = server
        httpLock.unlock()
        server.start()
    }

    /// Hands a request to the add-on's handler on its queue and waits for `__ariaHTTPRespond`.
    private func dispatchHTTP(_ request: KernelHTTPRequest, serverID: Int) async -> KernelHTTPResponse {
        await withCheckedContinuation { (continuation: CheckedContinuation<KernelHTTPResponse, Never>) in
            httpLock.lock()
            nextHTTPReplyID += 1
            let replyID = nextHTTPReplyID
            pendingHTTPReplies[replyID] = continuation
            httpLock.unlock()

            let requestJSON = request.json.jsonString()
            queue.async { [weak self] in
                guard let self, !self.isDisposed, let ctx = self.context else {
                    self?.completeHTTPReply(replyID, with: .text(503, "Add-on stopped"))
                    return
                }
                _ = ctx.objectForKeyedSubscript("__ariaHandleHTTP")?.call(withArguments: [Double(serverID), requestJSON, Double(replyID)])
            }
            queue.asyncAfter(deadline: .now() + Self.httpHandlerTimeout) { [weak self] in
                self?.completeHTTPReply(replyID, with: .text(504, "The add-on didn't answer in time."))
            }
        }
    }

    private func completeHTTPReply(_ replyID: UInt64, with response: KernelHTTPResponse) {
        httpLock.lock()
        let continuation = pendingHTTPReplies.removeValue(forKey: replyID)
        httpLock.unlock()
        continuation?.resume(returning: response)
    }

    private func stopHTTPServer(id: Int) {
        httpLock.lock()
        let server = httpServers.removeValue(forKey: id)
        httpLock.unlock()
        server?.stop()
    }

    private func stopAllHTTPServers() {
        httpLock.lock()
        let servers = Array(httpServers.values)
        httpServers.removeAll()
        let replies = pendingHTTPReplies
        pendingHTTPReplies.removeAll()
        httpLock.unlock()
        servers.forEach { $0.stop() }
        for continuation in replies.values {
            continuation.resume(returning: .text(503, "Add-on stopped"))
        }
    }

    private func resolveJSBridge(id: UInt64, ok: Bool, payload: String) {
        queue.async { [weak self] in
            guard let self, !self.isDisposed, let ctx = self.context else { return }
            _ = ctx.objectForKeyedSubscript("__ariaResolveBridge")?.call(withArguments: [Double(id), ok, payload])
        }
    }

    private func invokeInternal(
        jsEntrypoint: String,
        argsJSON: String,
        operation: String,
        timeoutSeconds: TimeInterval
    ) async throws -> AnyJSON {
        let callID: UInt64 = {
            pendingLock.lock()
            defer { pendingLock.unlock() }
            nextCallID &+= 1
            return nextCallID
        }()

        return try await withCheckedThrowingContinuation { continuation in
            pendingLock.lock()
            pendingInvocations[callID] = continuation
            pendingLock.unlock()

            // Timeout guard so a never-settling Promise cannot hang the browser.
            let addonName = manifest.name
            queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                guard let self else { return }
                self.pendingLock.lock()
                let timedOut = self.pendingInvocations.removeValue(forKey: callID)
                self.pendingLock.unlock()
                timedOut?.resume(throwing: AddonRuntimeError.timeout(addon: addonName, operation: operation))
            }

            queue.async { [weak self] in
                guard let self, !self.isDisposed, let ctx = self.context else {
                    self?.pendingLock.lock()
                    let pending = self?.pendingInvocations.removeValue(forKey: callID)
                    self?.pendingLock.unlock()
                    pending?.resume(throwing: AddonRuntimeError.executionFailed(addon: addonName, message: "Add-on VM is not running."))
                    return
                }
                _ = ctx.objectForKeyedSubscript(jsEntrypoint)?.call(withArguments: [Double(callID), argsJSON])
            }
        }
    }

    private static func okEnvelope(_ value: AnyJSON) -> String {
        AnyJSON.object(["ok": .bool(true), "value": value]).jsonString()
    }

    private static func errorEnvelope(_ message: String) -> String {
        AnyJSON.object(["ok": .bool(false), "error": .string(message)]).jsonString()
    }

    static func rewriteDefaultExport(_ source: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*export\s+default\s+"#, options: [.anchorsMatchLines]) else {
            return source
        }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        if let match = regex.firstMatch(in: source, options: [], range: range),
           let swiftRange = Range(match.range, in: source) {
            var copy = source
            copy.replaceSubrange(swiftRange, with: "return ")
            return copy
        }
        return source
    }

    private static func jsPrelude(depsMapJSON: String, optionalKeysJSON: String, addonMetaJSON: String) -> String {
        #"""
        "use strict";
        function defineAddon(spec) { return spec; }
        globalThis.defineAddon = defineAddon;

        const __bridgePending = new Map();
        let __bridgeSeq = 0;

        globalThis.__ariaResolveBridge = function(id, ok, payloadJSON) {
          const entry = __bridgePending.get(id);
          if (!entry) return;
          __bridgePending.delete(id);
          if (ok) {
            try { entry.resolve(JSON.parse(payloadJSON)); }
            catch (e) { entry.reject(e); }
          } else {
            entry.reject(new Error(String(payloadJSON || "Kernel call failed.")));
          }
        };

        function __unwrapSync(raw) {
          const parsed = JSON.parse(raw);
          if (!parsed.ok) throw new Error(parsed.error || "Kernel call failed.");
          return parsed.value;
        }

        const __httpHandlers = new Map();
        globalThis.__ariaHandleHTTP = function(serverId, requestJSON, replyId) {
          const reply = (res) => {
            let status = 200, headers = {}, body = "";
            if (res && typeof res === "object" && !Array.isArray(res) && ("status" in res || "body" in res || "headers" in res)) {
              status = Number(res.status ?? 200);
              headers = Object.assign({}, res.headers || {});
              body = res.body;
            } else {
              body = res;
            }
            if (body === undefined || body === null) {
              body = "";
            } else if (typeof body !== "string") {
              body = JSON.stringify(body);
              if (!Object.keys(headers).some((k) => k.toLowerCase() === "content-type")) headers["Content-Type"] = "application/json";
            }
            __ariaHTTPRespond(replyId, JSON.stringify({ status, headers, body }));
          };
          const handler = __httpHandlers.get(serverId);
          if (!handler) { reply({ status: 503, body: "No handler." }); return; }
          let request;
          try { request = JSON.parse(requestJSON); } catch (e) { reply({ status: 400, body: "Bad request." }); return; }
          Promise.resolve()
            .then(() => handler(request))
            .then(reply, (err) => {
              __ariaLog("error", "kernel.http handler: " + String(err && err.message ? err.message : err));
              reply({ status: 500, body: String(err && err.message ? err.message : err) });
            });
        };

        const __eventListeners = new Map();
        globalThis.__ariaDeliverEvent = function(name, payloadJSON) {
          const set = __eventListeners.get(name);
          if (!set || set.size === 0) return;
          let payload = null;
          try { payload = JSON.parse(payloadJSON); } catch (_) {}
          for (const fn of Array.from(set)) {
            try { fn(payload); } catch (e) { __ariaLog("error", "Event listener error (" + name + "): " + String(e)); }
          }
        };

        const kernel = Object.freeze({
          uuid: () => __ariaUUID(),
          now: () => __ariaNow(),
          log: Object.freeze({
            info: (msg) => __ariaLog("info", String(msg)),
            warn: (msg) => __ariaLog("warn", String(msg)),
            error: (msg) => __ariaLog("error", String(msg)),
          }),
          events: Object.freeze({
            emit: (name, payload) => __ariaEmitEvent(String(name), JSON.stringify(payload === undefined ? null : payload)),
            on: (name, fn) => {
              if (typeof fn !== "function") throw new Error("events.on requires a callback function.");
              const key = String(name);
              let set = __eventListeners.get(key);
              if (!set) { set = new Set(); __eventListeners.set(key, set); }
              set.add(fn);
              return () => { set.delete(fn); };
            },
          }),
          sqlite: Object.freeze({
            open: async (name) => {
              const handle = __unwrapSync(__ariaSQLiteOpen(String(name)));
              return Object.freeze({
                query: async (sql, params = [], limit = 2000) =>
                  __unwrapSync(__ariaSQLiteQuery(handle, String(sql), JSON.stringify(params || []), Number(limit || 2000))),
                exec: async (sql, params = []) =>
                  __unwrapSync(__ariaSQLiteExec(handle, String(sql), JSON.stringify(params || []))),
                transaction: async (ops = []) =>
                  __unwrapSync(__ariaSQLiteTx(handle, JSON.stringify(ops || []))),
                tables: async () =>
                  __unwrapSync(__ariaSQLiteTables(handle)),
                close: async () => { __ariaSQLiteClose(handle); },
              });
            },
          }),
          fs: Object.freeze({
            readText: async (path) => __unwrapSync(__ariaFSOp("readText", String(path), "")),
            writeText: async (path, text) => __unwrapSync(__ariaFSOp("writeText", String(path), String(text ?? ""))),
            readJSON: async (path) => {
              const text = __unwrapSync(__ariaFSOp("readText", String(path), ""));
              return text == null ? null : JSON.parse(text);
            },
            writeJSON: async (path, value) =>
              __unwrapSync(__ariaFSOp("writeText", String(path), JSON.stringify(value, null, 2))),
            exists: async (path) => __unwrapSync(__ariaFSOp("exists", String(path), "")),
            remove: async (path) => __unwrapSync(__ariaFSOp("remove", String(path), "")),
            list: async (path = "") => __unwrapSync(__ariaFSOp("list", String(path || ""), "")),
          }),
          fetch: (url, options = {}) => new Promise((resolve, reject) => {
            const id = ++__bridgeSeq;
            __bridgePending.set(id, { resolve, reject });
            __ariaBridgeFetch(String(url), JSON.stringify(options || {}), id);
          }),
          crypto: Object.freeze({
            seal: async (plaintext) => __unwrapSync(__ariaSecretsOp("seal", String(plaintext ?? ""))),
            open: async (sealedBase64) => __unwrapSync(__ariaSecretsOp("open", String(sealedBase64 ?? ""))),
            randomBytes: async (count = 16) => __unwrapSync(__ariaSecretsOp("randomBytes", String(Number(count || 16)))),
          }),
          auth: Object.freeze({
            verifyUser: (reason) => new Promise((resolve, reject) => {
              const id = ++__bridgeSeq;
              __bridgePending.set(id, { resolve, reject });
              __ariaBridgeVerifyUser(String(reason || "verify your identity"), id);
            }),
          }),
          http: Object.freeze({
            serve: (options, handler) => new Promise((resolve, reject) => {
              if (typeof handler !== "function") { reject(new Error("kernel.http.serve needs a handler function.")); return; }
              const id = ++__bridgeSeq;
              __bridgePending.set(id, {
                resolve: (info) => {
                  __httpHandlers.set(info.id, handler);
                  resolve(Object.freeze({
                    port: info.port,
                    close: () => { __httpHandlers.delete(info.id); __ariaHTTPClose(info.id); },
                  }));
                },
                reject,
              });
              __ariaBridgeHTTPServe(JSON.stringify(options || {}), id);
            }),
          }),
          browser: (() => {
            const op = (name) => (args) => new Promise((resolve, reject) => {
              const id = ++__bridgeSeq;
              __bridgePending.set(id, { resolve, reject });
              __ariaBridgeBrowser(name, JSON.stringify(args === undefined ? null : args), id);
            });
            return Object.freeze({
              pages: op("pages"),
              open: op("open"),
              navigate: op("navigate"),
              back: op("back"),
              forward: op("forward"),
              reload: op("reload"),
              select: op("select"),
              close: op("close"),
              waitForLoad: op("waitForLoad"),
              eval: op("eval"),
              screenshot: op("screenshot"),
              console: op("console"),
            });
          })(),
        });

        function __makeServiceProxy(contractName) {
          return new Proxy({}, {
            get(_target, prop) {
              if (typeof prop !== "string" || prop === "then") return undefined;
              return (...args) => new Promise((resolve, reject) => {
                const id = ++__bridgeSeq;
                __bridgePending.set(id, { resolve, reject });
                __ariaBridgeCallService(contractName, prop, JSON.stringify(args), id);
              });
            },
          });
        }

        const __resolvedDeps = __ARIA_RESOLVED_DEPS__;
        const __optionalKeys = __ARIA_OPTIONAL_KEYS__;
        const __addonMeta = __ARIA_ADDON_META__;

        const __depsObj = {};
        for (const key of __optionalKeys) __depsObj[key] = null;
        for (const contractName of Object.keys(__resolvedDeps)) {
          __depsObj[contractName] = __makeServiceProxy(contractName);
        }
        const deps = Object.freeze(__depsObj);

        globalThis.__ariaServices = {};
        globalThis.__ariaTeardown = null;

        globalThis.__ariaRunSetup = function(callId) {
          Promise.resolve().then(async () => {
            const spec = globalThis.__ariaAddonSpec;
            if (!spec || typeof spec.setup !== "function") {
              throw new Error("Add-on must export defineAddon({ setup(...) { ... } }).");
            }
            const exported = await spec.setup({ deps, kernel, addon: Object.freeze(__addonMeta) });
            if (exported && typeof exported === "object") {
              if (typeof exported.teardown === "function") {
                globalThis.__ariaTeardown = exported.teardown;
              }
              globalThis.__ariaServices = exported;
            }
            __ariaCompleteCall(callId, true, "true");
          }).catch((err) => {
            __ariaCompleteCall(callId, false, String(err && err.message ? err.message : err));
          });
        };

        globalThis.__ariaRunTeardown = function() {
          try {
            if (typeof globalThis.__ariaTeardown === "function") {
              globalThis.__ariaTeardown();
            }
          } catch (_) {}
        };

        globalThis.__ariaInvokeService = function(callId, payloadJSON) {
          Promise.resolve().then(async () => {
            const payload = JSON.parse(payloadJSON);
            const service = globalThis.__ariaServices && globalThis.__ariaServices[payload.contract];
            if (!service || typeof service !== "object") {
              throw new Error("Add-on does not export contract '" + payload.contract + "'.");
            }
            if (!Object.prototype.hasOwnProperty.call(globalThis.__ariaServices, payload.contract)) {
              throw new Error("Missing service export.");
            }
            if (payload.method === "$prepare") {
              const [members, state, handoff] = payload.args;
              for (const key of members) {
                if (!Object.prototype.hasOwnProperty.call(service, key) || typeof service[key] !== "function")
                  throw new Error("Missing method " + payload.contract + "." + key);
              }
              if (handoff && typeof service.adopt === "function" && await service.adopt(state) !== true)
                throw new Error("Provider rejected the current service state.");
              __ariaCompleteCall(callId, true, JSON.stringify(state ?? null));
              return;
            }
            const fn = Object.prototype.hasOwnProperty.call(service, payload.method) && service[payload.method];
            if (typeof fn !== "function") {
              throw new Error("Contract '" + payload.contract + "' has no method '" + payload.method + "'.");
            }
            const args = Array.isArray(payload.args) ? payload.args : [];
            const value = await fn(...args);
            const serialized = JSON.stringify(value === undefined ? null : value);
            __ariaCompleteCall(callId, true, serialized === undefined ? "null" : serialized);
          }).catch((err) => {
            __ariaCompleteCall(callId, false, String(err && err.message ? err.message : err));
          });
        };
        """#
        .replacingOccurrences(of: "__ARIA_RESOLVED_DEPS__", with: depsMapJSON)
        .replacingOccurrences(of: "__ARIA_OPTIONAL_KEYS__", with: optionalKeysJSON)
        .replacingOccurrences(of: "__ARIA_ADDON_META__", with: addonMetaJSON)
    }
}

/// Manages service add-ons (`defineAddon`) for the active profile:
/// discovery, semver dependency resolution, isolated JSContext VMs, kernel bindings,
/// Safe Mode, and contract invocation.
@MainActor
final class AddonRuntime: ObservableObject {
    static let shared = AddonRuntime()

    private static let logLimit = 200

    @Published private(set) var records: [AddonRecord] = []
    /// Each contract has one active owner. $native denotes Aria.
    @Published private(set) var activeProviders: [String: String] = [:]
    /// All enabled add-ons that offer each contract (for the provider selector in Settings -> Add-ons).
    @Published private(set) var providersByContract: [String: [String]] = [:]
    /// Compiled page detector scripts exported by active detector add-ons (`autofillDetector`, `videoDetector`, or custom).
    @Published private(set) var detectorScripts: [String: String] = [:]
    /// Page anchor IDs owned by each active detector contract, enforcing the detector → anchor trust boundary.
    private(set) var detectorAnchors: [String: Set<String>] = [:]
    /// Page overlay anchors dynamically registered by active add-ons for the layout editor.
    @Published private(set) var registeredAnchors: [AddonPageAnchor] = []

    func allowsAnchor(_ anchor: String, for detector: PageContentScripts.Detector) -> Bool {
        if let declared = detectorAnchors[detector.rawValue], declared.contains(anchor) { return true }
        return (detector == .video && anchor == "video") || (detector == .field && anchor == "field")
    }
    @Published private(set) var safeMode: Bool = false
    @Published private(set) var logs: [AddonLogEntry] = []
    @Published private(set) var isReady: Bool = false
    @Published private(set) var stateFile: AddonStateFile = AddonStateFile()
    @Published private(set) var revision: UInt64 = 0

    @Published private(set) var providerError: String?
    private var requestedSelection: (contract: String, provider: String, id: String)?
    private(set) var profileID: String
    private var profileDirectory: URL
    private var sqliteStore: KernelSQLiteStore
    private var fileStore: KernelFileStore
    private var secretsVault: KernelSecretsVault
    private let networkClient = KernelNetworkClient()

    private(set) var vmsByAddon: [String: AddonVM] = [:]
    private(set) var contractToAddon: [String: String] = [:]
    private var lastUserSources: [AddonSourceFile] = []
    private var reloadTask: Task<Void, Never>?
    private(set) var reloadGeneration: UInt64 = 0
    var serviceStorage: ServiceStorage
    var preparing: [String: ServiceStorage.Record] = [:]
    var serviceWrites: Set<String> = []

    /// Optional callback notified when an add-on emits a kernel event (e.g. `"history.changed"`, `"bookmarks.changed"`).
    var onKernelEvent: ((_ sourceAddon: String, _ eventName: String, _ payload: AnyJSON) -> Void)?
    /// Optional callback notified whenever detector scripts reload so open tabs refresh WKUserScripts.
    var onDetectorsChanged: (() -> Void)?

    init(
        profileID: String? = nil,
        profileDirectory: URL? = nil
    ) {
        let profile = ProfileStore.shared.activeProfile
        let resolvedProfileID = profileID ?? profile.id
        let dir = profileDirectory ?? ProfileStore.shared.directory(for: profile)
        self.profileID = resolvedProfileID
        self.profileDirectory = dir
        self.serviceStorage = ServiceStorage(directory: dir)
        self.sqliteStore = KernelSQLiteStore(profileDirectory: dir)
        self.fileStore = KernelFileStore(profileDirectory: dir)
        self.secretsVault = KernelSecretsVault(profileID: resolvedProfileID)
        self.stateFile = AddonStateFile.load(from: dir)
        let envSafeMode = ProcessInfo.processInfo.environment["ARIA_SAFE_MODE"] == "1"
        self.safeMode = envSafeMode || self.stateFile.safeMode
    }

    /// Switches the runtime to a different profile's directory and database.
    func switchProfile(profileID: String = BrowserProfile.defaultID, directory: URL) {
        reloadTask?.cancel()
        reloadTask = nil
        lastUserSources = []
        reloadGeneration &+= 1
        disposeAllVMs()
        self.profileID = profileID
        self.profileDirectory = directory
        requestedSelection = nil
        providerError = nil
        self.serviceStorage = ServiceStorage(directory: directory)
        self.sqliteStore.updateProfile(directory: directory)
        self.fileStore.updateProfile(directory: directory)
        self.secretsVault.updateProfile(profileID: profileID)
        self.stateFile = AddonStateFile.load(from: directory)
        let envSafeMode = ProcessInfo.processInfo.environment["ARIA_SAFE_MODE"] == "1"
        self.safeMode = envSafeMode || self.stateFile.safeMode
        self.isReady = false
    }

    // MARK: - Profile Preferences (No Auto-Updates)

    func setAddonEnabled(_ name: String, enabled: Bool) {
        if enabled {
            stateFile.disabledAddons.remove(name)
        } else {
            stateFile.disabledAddons.insert(name)
        }
        stateFile.save(to: profileDirectory)
        restartServices()
    }

    func setPreferredProvider(_ addonName: String, forContract contract: String) {
        guard !safeMode, isReady, requestedSelection == nil, providersByContract[contract]?.contains(addonName) == true,
              activeProviders[contract] != addonName else { return }
        let offer = addonName == ServiceContract.native ? ServiceContract.browser[contract]?.version :
            records.first(where: { $0.id == addonName })?.manifest.provides[contract]
        guard let offer, let version = AddonSemver(offer) else { return }
        let dependents = records.filter { $0.status.isHealthy }.compactMap { record -> String? in
            guard let range = record.manifest.requires[contract], !version.satisfies(range) else { return nil }
            return record.id + " " + range
        }
        let components = self === AddonRuntime.shared ? LayoutStore.shared.userComponents.compactMap { c -> String? in
            guard let range = c.services[contract], !version.satisfies(range) else { return nil }
            return c.type + " " + range
        } : []
        let incompatible = dependents + components
        guard incompatible.isEmpty else {
            providerError = "\(addonName) cannot serve \(contract) for " + incompatible.sorted().joined(separator: ", ")
            return
        }
        // Test the new graph against the same records before committing the choice.
        let candidate = addonName == ServiceContract.native ? AddonManifest.browserServices :
            records.first { $0.id == addonName }?.manifest
        guard let candidate else { return }
        requestedSelection = (contract, addonName, candidate.providerID)
        providerError = nil
        restartServices()
    }

    func setSafeMode(_ enabled: Bool) {
        guard safeMode != enabled || stateFile.safeMode != enabled else { return }
        safeMode = enabled
        requestedSelection = nil
        stateFile.safeMode = enabled
        stateFile.save(to: profileDirectory)
        appendLog(addon: "Kernel", level: "info", message: enabled ? "Safe Mode enabled: add-ons are off and Aria's native versions run." : "Safe Mode disabled.")
        restartServices()
        if self === Self.shared { LayoutStore.shared.reloadComponents(force: true) }
    }

    /// Whether `directory` is the active profile's directory.
    func isActiveProfile(_ directory: URL) -> Bool {
        directory.standardizedFileURL.path == profileDirectory.standardizedFileURL.path
    }

    /// Changes the profile's `addons-state.json` and saves it.
    func updateState(_ change: (inout AddonStateFile) -> Void) {
        var copy = stateFile
        change(&copy)
        guard copy != stateFile else { return }
        stateFile = copy
        stateFile.save(to: profileDirectory)
    }

    func recordInstall(_ installs: [String: AddonCatalogInstall]) throws {
        guard !installs.isEmpty else { return }
        var next = stateFile
        next.catalogInstalls.merge(installs) { _, incoming in incoming }
        try JSONEncoder().encode(next).write(to: profileDirectory.appendingPathComponent(AddonStateFile.fileName), options: .atomic)
        stateFile = next
    }

    func clearLogs() {
        logs.removeAll()
    }

    // MARK: - File Classification (Fast JSContext Probe)

    /// Classifies a `.js` file in `Addons/` as either a `defineAddon` service add-on or a `defineComponent` UI component.
    nonisolated static func classifyFile(
        source: String,
        fileName: String,
        sourceURL: URL?
    ) -> AddonFileClassification {
        guard source.contains("defineAddon") else {
            return .component
        }
        let vm = JSVirtualMachine()
        guard let ctx = JSContext(virtualMachine: vm) else {
            return .addonError(fileName: fileName, sourceURL: sourceURL, message: "Could not create JavaScript context.")
        }
        var exceptionText: String?
        ctx.exceptionHandler = { _, exc in
            exceptionText = exc?.toString() ?? "Syntax error."
        }
        let probeScript = #"""
        "use strict";
        function defineAddon(spec) { return { __ariaKind: "addon", spec }; }
        function defineComponent(spec) { return { __ariaKind: "component", spec }; }
        """#
        ctx.evaluateScript(probeScript)

        let rewritten = AddonVM.rewriteDefaultExport(source)
        let evalSource = """
        (function() {
          "use strict";
          const result = (function() {
        \(rewritten)
          })();
          if (!result || typeof result !== "object") return JSON.stringify({ kind: "unknown" });
          if (result.__ariaKind === "component") return JSON.stringify({ kind: "component" });
          if (result.__ariaKind !== "addon") return JSON.stringify({ kind: "unknown" });
          const s = result.spec || {};
          return JSON.stringify({
            kind: "addon",
            name: s.name,
            version: s.version,
            title: s.title,
            icon: s.icon,
            summary: s.summary,
            provides: s.provides,
            contracts: s.contracts,
            extends: s.extends,
            requires: s.requires,
            optionalRequires: s.optionalRequires,
            permissions: s.permissions,
            anchors: s.anchors,
            hasSetup: typeof s.setup === "function"
          });
        })();
        """
        let value = ctx.evaluateScript(evalSource, withSourceURL: sourceURL)
        if let err = exceptionText {
            return .addonError(fileName: fileName, sourceURL: sourceURL, message: err)
        }
        guard let rawJSON = value?.toString(),
              let obj = AnyJSON.parseJSONString(rawJSON)?.object,
              let kind = obj["kind"]?.string else {
            return .component
        }
        if kind == "component" { return .component }
        guard kind == "addon" else { return .component }

        guard let name = obj["name"]?.string,
              name.range(of: "^[A-Z][A-Za-z0-9_-]*$", options: .regularExpression) != nil else {
            return .addonError(fileName: fileName, sourceURL: sourceURL,
                               message: "Add-on name must start with a capital letter and use letters, digits, - or _.")
        }
        guard obj["hasSetup"]?.bool == true else {
            return .addonError(fileName: fileName, sourceURL: sourceURL,
                               message: "defineAddon(\"\(name)\") must provide a setup({ deps, kernel }) function.")
        }
        let version = obj["version"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1.0.0"
        guard AddonSemver(version) != nil else {
            return .addonError(fileName: fileName, sourceURL: sourceURL,
                               message: "Invalid semver version \"\(version)\".")
        }

        func stringMap(_ key: String) -> [String: String] {
            guard let dict = obj[key]?.object else { return [:] }
            var out: [String: String] = [:]
            for (k, v) in dict {
                if let str = v.string { out[k] = str }
            }
            return out
        }

        let provides = stringMap("provides")
        for (contract, ver) in provides {
            guard AddonSemver(ver) != nil else {
                return .addonError(fileName: fileName, sourceURL: sourceURL,
                                   message: "Invalid semver \"\(ver)\" for provided contract \"\(contract)\".")
            }
        }
        let requires = stringMap("requires")
        let optionalRequires = stringMap("optionalRequires")
        let rawPerms = (obj["permissions"]?.array ?? []).compactMap(\.string)
        let permissions = rawPerms.map { AddonPermission(raw: $0) }
        var anchors: [AddonPageAnchor] = []
        if let rawAnchors = obj["anchors"]?.object {
            for (anchorID, val) in rawAnchors.sorted(by: { $0.key < $1.key }) {
                let title = val["title"]?.string ?? anchorID.capitalized
                let icon = val["icon"]?.string ?? "rectangle.on.rectangle"
                let summary = val["summary"]?.string ?? ""
                anchors.append(AddonPageAnchor(id: anchorID, title: title, icon: icon, summary: summary, addonName: name))
            }
        }

        var manifest = AddonManifest(
            name: name,
            version: version,
            title: obj["title"]?.string ?? name,
            icon: obj["icon"]?.string ?? "puzzlepiece.extension",
            summary: obj["summary"]?.string ?? fileName,
            provides: provides,
            requires: requires,
            optionalRequires: optionalRequires,
            permissions: permissions,
            anchors: anchors,
            fileName: fileName,
            sourceURL: sourceURL
        )
        do { try manifest.parseServices(obj) }
        catch {
            return .addonError(fileName: fileName, sourceURL: sourceURL, message: error.localizedDescription)
        }
        return .addon(manifest)
    }

    // MARK: - Loading, Dependency Resolution & Lifecycle

    /// A shell or UI-only edit must leave in-flight service calls and listeners intact.
    func reload(with userSources: [AddonSourceFile]) {
        guard reloadTask == nil || lastUserSources != userSources else { return }
        lastUserSources = userSources
        restartServices()
    }

    /// Preference and Safe Mode changes also restart the graph, even when the files match.
    private func restartServices() {
        isReady = false
        reloadGeneration &+= 1
        let generation = reloadGeneration
        reloadTask?.cancel()

        let activeSources: [AddonSourceFile]
        let fromSafeMode: Bool
        if safeMode {
            activeSources = []
            fromSafeMode = true
        } else {
            activeSources = lastUserSources
            fromSafeMode = false
        }

        let currentStateFile = stateFile
        reloadTask = Task { [weak self] in
            guard let self else { return }
            await self.performReload(
                sources: activeSources,
                stateFile: currentStateFile,
                fromSafeMode: fromSafeMode,
                generation: generation
            )
        }
    }

    /// Awaits any in-progress reload so startup reads or tests can synchronize cleanly.
    func waitUntilReady() async {
        while !isReady, let current = reloadTask {
            let generation = reloadGeneration
            await current.value
            if generation == reloadGeneration { break }
        }
    }

    private func performReload(
        sources: [AddonSourceFile],
        stateFile: AddonStateFile,
        fromSafeMode: Bool,
        generation: UInt64
    ) async {
        guard !Task.isCancelled, generation == reloadGeneration else { return }
        disposeAllVMs()

        preparing = serviceStorage.records
        let selection = requestedSelection

        // 1. Classify all candidate files off-main-thread.
        let classified: [(AddonSourceFile, AddonFileClassification)] = await Task.detached(priority: .userInitiated) {
            sources.map { file in
                (file, Self.classifyFile(source: file.source, fileName: file.fileName, sourceURL: file.sourceURL))
            }
        }.value

        guard !Task.isCancelled, generation == reloadGeneration else { return }

        var manifestsByName: [String: AddonManifest] = [:]
        var sourceByName: [String: String] = [:]
        var finalRecords: [String: AddonRecord] = [:]

        var duplicates: Set<String> = []
        for (file, result) in classified {
            switch result {
            case .component:
                continue
            case .addonError(let fileName, let url, let message):
                let fallbackName = (fileName as NSString).deletingPathExtension
                let manifest = AddonManifest(
                    name: fallbackName,
                    version: "0.0.0",
                    title: fallbackName,
                    icon: "exclamationmark.triangle",
                    summary: fileName,
                    provides: [:],
                    requires: [:],
                    optionalRequires: [:],
                    permissions: [],
                    fileName: fileName,
                    sourceURL: url
                )
                finalRecords[fallbackName] = AddonRecord(
                    manifest: manifest,
                    status: .error(message),
                    activeContracts: []
                )
                appendLog(addon: fallbackName, level: "error", message: message)
            case .addon(var manifest):
                manifest.packageID = file.packageID ?? "file." + (file.fileName as NSString).deletingPathExtension
                if manifestsByName[manifest.name] != nil || duplicates.contains(manifest.name) || manifest.name == ServiceContract.native {
                    duplicates.insert(manifest.name)
                    manifestsByName.removeValue(forKey: manifest.name)
                    sourceByName.removeValue(forKey: manifest.name)
                    let msg = "Duplicate add-on name \"\(manifest.name)\" in \(file.fileName)."
                    appendLog(addon: manifest.name, level: "error", message: msg)
                    finalRecords[manifest.name] = AddonRecord(manifest: manifest, status: .error(msg), activeContracts: [])
                    continue
                }
                manifestsByName[manifest.name] = manifest
                sourceByName[manifest.name] = file.source
            }
        }

        // 2. Filter disabled add-ons (ignored in Safe Mode so bundled add-ons always boot cleanly).
        var enabledManifests: [AddonManifest] = []
        for manifest in manifestsByName.values.sorted(by: { $0.name < $1.name }) {
            if !fromSafeMode && stateFile.disabledAddons.contains(manifest.name) {
                finalRecords[manifest.name] = AddonRecord(
                    manifest: manifest,
                    status: .disabled,
                    activeContracts: []
                )
            } else {
                enabledManifests.append(manifest)
            }
        }

        // Native services participate in the same dependency graph. Installing
        // an additional candidate must never silently take ownership.
        let native = AddonManifest.browserServices
        manifestsByName[native.name] = native
        enabledManifests.append(native)
        var candidatesByContract: [String: [AddonManifest]] = [:]
        for manifest in enabledManifests {
            for contract in manifest.provides.keys {
                candidatesByContract[contract, default: []].append(manifest)
            }
        }
        var providerNamesByContract: [String: [String]] = [:]
        var winnerByContract: [String: AddonManifest] = [:]
        for (contract, candidates) in candidatesByContract {
            let builtIn = ServiceContract.browser[contract] != nil
            let prior = builtIn ? stateFile.preferredProviders[contract] : preparing[contract]?.owner ?? stateFile.preferredProviders[contract]
            let requested = selection?.contract == contract ? selection?.id : prior
            let eligible = candidates.filter { candidate in
                if let saved = preparing[contract], !builtIn {
                    return candidate.contracts[contract]?.compatible(with: saved.contract) == true
                }
                return true
            }
            providerNamesByContract[contract] = eligible.map(\.name).sorted()
            if !fromSafeMode, let requested, let match = eligible.first(where: { $0.providerID == requested }) {
                winnerByContract[contract] = match
            } else if builtIn {
                winnerByContract[contract] = native
                if !fromSafeMode, requested != nil && requested != native.name {
                    providerError = "The selected provider for \(contract) is unavailable. Aria is using its browser data directly."
                }
            } else if requested == nil, eligible.count == 1 {
                winnerByContract[contract] = eligible.first
            }
        }

        // 4. Filter out standby add-ons (those that provide contracts, none of which they won) and validate requires.
        var runnable: [String: AddonManifest] = [:]
        for manifest in enabledManifests {
            if !manifest.provides.isEmpty {
                let won = manifest.provides.keys.filter { winnerByContract[$0]?.name == manifest.name }
                if won.isEmpty {
                    let winners = Set(manifest.provides.keys.compactMap { winnerByContract[$0]?.name }).sorted().joined(separator: ", ")
                    finalRecords[manifest.name] = AddonRecord(
                        manifest: manifest,
                        status: .standby(winners.isEmpty ? "Choose a compatible provider in Service Contracts." : "Active provider is \(winners)."),
                        activeContracts: []
                    )
                    continue
                }
            }
            runnable[manifest.name] = manifest
        }

        // Iteratively prune any add-on whose required contracts are missing or version-incompatible.
        var pruned = true
        while pruned {
            pruned = false
            for (name, manifest) in Array(runnable) {
                for (reqContract, reqRange) in manifest.requires {
                    guard let provider = winnerByContract[reqContract],
                          runnable[provider.name] != nil,
                          let verStr = provider.provides[reqContract],
                          let ver = AddonSemver(verStr),
                          ver.satisfies(reqRange) else {
                        let reason: String
                        if let provider = winnerByContract[reqContract], runnable[provider.name] != nil {
                            let verStr = provider.provides[reqContract] ?? "unknown"
                            reason = "Requires \(reqContract) \(reqRange), but \(provider.name) provides \(verStr)."
                        } else {
                            reason = "Requires \(reqContract) \(reqRange), which has no active provider."
                        }
                        runnable.removeValue(forKey: name)
                        for c in manifest.provides.keys where winnerByContract[c]?.name == name {
                            winnerByContract.removeValue(forKey: c)
                        }
                        finalRecords[name] = AddonRecord(
                            manifest: manifest,
                            status: .missingDependency(reason),
                            activeContracts: []
                        )
                        appendLog(addon: name, level: "warn", message: reason)
                        pruned = true
                        break
                    }
                }
            }
        }

        // 5. Topological sort (dependencies start first; cycles detected).
        let (ordered, cyclic) = Self.topologicalOrder(manifests: runnable, winnerByContract: winnerByContract)
        for manifest in cyclic {
            let msg = "Circular dependency involving \(manifest.name)."
            finalRecords[manifest.name] = AddonRecord(
                manifest: manifest,
                status: .error(msg),
                activeContracts: []
            )
            appendLog(addon: manifest.name, level: "error", message: msg)
            for c in manifest.provides.keys where winnerByContract[c]?.name == manifest.name {
                winnerByContract.removeValue(forKey: c)
            }
        }

        // 6. Start VMs in dependency order.
        var liveVMs: [String: AddonVM] = [:]
        var liveContracts: [String: String] = [:]
        var failedAddons: Set<String> = []

        for manifest in ordered {
            guard !Task.isCancelled, generation == reloadGeneration else {
                for vm in liveVMs.values { vm.dispose() }
                return
            }

            // Re-check that every required dependency actually started cleanly.
            var failedDep: String?
            var resolvedDeps: [String: String] = [:]
            for (reqContract, _) in manifest.requires {
                if let providerName = liveContracts[reqContract], !failedAddons.contains(providerName) {
                    resolvedDeps[reqContract] = providerName
                } else {
                    failedDep = "Dependency \"\(reqContract)\" failed to start."
                    break
                }
            }
            if let failedDep {
                failedAddons.insert(manifest.name)
                finalRecords[manifest.name] = AddonRecord(
                    manifest: manifest,
                    status: .missingDependency(failedDep),
                    activeContracts: []
                )
                continue
            }
            for (optContract, optRange) in manifest.optionalRequires {
                if let providerName = liveContracts[optContract],
                   let providerManifest = manifestsByName[providerName],
                   let verStr = providerManifest.provides[optContract],
                   let ver = AddonSemver(verStr),
                   ver.satisfies(optRange) {
                    resolvedDeps[optContract] = providerName
                }
            }

            let wonContracts = manifest.provides.keys.filter { winnerByContract[$0]?.name == manifest.name }.sorted()
            if manifest.name == ServiceContract.native {
                for c in wonContracts { liveContracts[c] = manifest.name }
                continue
            }
            let source = sourceByName[manifest.name] ?? ""
            let allowed = Set(resolvedDeps.keys)
            let router: AddonServiceRouter = { [weak self] _, contract, method, args in
                guard let self, allowed.contains(contract), !method.hasPrefix("$") else {
                    throw AddonRuntimeError.contractUnavailable(contract)
                }
                return try await self.callDependency(manifest, generation: generation, contract: contract, method: method, args: args)
            }
            let vm = AddonVM(
                manifest: manifest,
                sqlite: sqliteStore,
                fileStore: fileStore,
                network: networkClient,
                secrets: secretsVault,
                router: router,
                onEvent: { [weak self] sourceAddon, eventName, payload in
                    Task { @MainActor [weak self] in
                        guard let self, generation == self.reloadGeneration, manifest.permissions.contains(.events),
                              !eventName.hasPrefix("service."), !eventName.hasPrefix("browser.") else { return }
                        self.broadcastEvent(from: sourceAddon, name: eventName, payload: payload)
                    }
                },
                onLog: { [weak self] addon, level, msg in
                    Task { @MainActor [weak self] in
                        self?.appendLog(addon: addon, level: level, message: msg)
                    }
                }
            )

            // Temporarily register liveVMs/liveContracts before awaiting setup so setup() can call deps!
            self.vmsByAddon = liveVMs
            self.contractToAddon = liveContracts

            do {
                try await vm.start(source: source, resolvedDeps: resolvedDeps)
                try await prepareService(vm, contracts: wonContracts, generation: generation)
                liveVMs[manifest.name] = vm
                for c in wonContracts {
                    liveContracts[c] = manifest.name
                }
                finalRecords[manifest.name] = AddonRecord(
                    manifest: manifest,
                    status: .active,
                    activeContracts: wonContracts
                )
                appendLog(addon: manifest.name, level: "info", message: "Started v\(manifest.version)" + (wonContracts.isEmpty ? "" : " providing \(wonContracts.joined(separator: ", "))"))
            } catch {
                vm.dispose()
                failedAddons.insert(manifest.name)
                let msg = error.localizedDescription
                finalRecords[manifest.name] = AddonRecord(
                    manifest: manifest,
                    status: .error(msg),
                    activeContracts: []
                )
                appendLog(addon: manifest.name, level: "error", message: "Setup failed: \(msg)")
            }
        }

        guard !Task.isCancelled, generation == reloadGeneration else {
            for vm in liveVMs.values { vm.dispose() }
            return
        }

        do {
            if let selection, liveContracts[selection.contract] != selection.provider {
                throw AddonRuntimeError.invalidManifest(finalRecords[selection.provider]?.status.detail ?? "Provider unavailable.")
            }
            if let selection {
                for previous in records where previous.status.isHealthy && previous.manifest.requires[selection.contract] != nil {
                    if finalRecords[previous.id]?.status.isHealthy != true {
                        throw AddonRuntimeError.invalidManifest("Changing \(selection.contract) would stop \(previous.id).")
                    }
                }
            }
            if !fromSafeMode && preparing != serviceStorage.records { try serviceStorage.commit(preparing) }
        } catch {
            providerError = error.localizedDescription
            if selection != nil {
                self.vmsByAddon = liveVMs
                requestedSelection = nil
                restartServices()
                return
            }
            // No package may run against an uncommitted state. Native stores are independent.
            for vm in liveVMs.values { vm.dispose() }
            liveVMs.removeAll()
            liveContracts = native.provides.mapValues { _ in native.name }
            for key in finalRecords.keys where finalRecords[key]?.status == .active {
                finalRecords[key]?.status = .error(error.localizedDescription)
                finalRecords[key]?.activeContracts = []
            }
        }
        if !fromSafeMode {
            requestedSelection = nil
            updateState { state in
                for (key, name) in liveContracts where name != native.name || selection?.contract == key {
                    state.preferredProviders[key] = manifestsByName[name]?.providerID
                }
            }
        }
        for name in native.provides.keys where liveContracts[name] == nil {
            liveContracts[name] = native.name
            providerError = "Provider startup failed for \(name). Aria is using its browser data directly."
        }
        self.vmsByAddon = liveVMs
        self.contractToAddon = liveContracts
        self.activeProviders = liveContracts
        self.providersByContract = providerNamesByContract
        self.records = finalRecords.values.sorted { $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }

        LayoutStore.shared.exportCapabilities()

        // Collect dynamically registered page anchors from active add-ons.
        var anchorsByID: [String: AddonPageAnchor] = [:]
        for record in self.records where record.status == .active {
            for anchor in record.manifest.anchors {
                anchorsByID[anchor.id] = anchor
            }
        }
        self.registeredAnchors = anchorsByID.values.sorted { $0.id < $1.id }

        // Fetch detector scripts from any active add-on contract declaring `site-script:<contract>`.
        var nextDetectors: [String: String] = [:]
        var nextDetectorAnchors: [String: Set<String>] = [:]
        for detectorContract in liveContracts.keys.sorted() {
            guard PageContentScripts.Detector.isValid(detectorContract),
                  let provider = liveContracts[detectorContract],
                  let vm = liveVMs[provider],
                  vm.manifest.permissions.contains(.detector(PageContentScripts.Detector(rawValue: detectorContract))) else { continue }
            if let value = try? await callLoaded(contract: detectorContract, method: "script", args: []),
               let script = value.string ?? value["script"]?.string,
               !script.isEmpty {
                nextDetectors[detectorContract] = script
                nextDetectorAnchors[detectorContract] = Set(vm.manifest.anchors.map(\.id))
            }
        }
        // A newer reload or a profile switch may have started while the scripts were fetched.
        guard !Task.isCancelled, generation == reloadGeneration else { return }
        let detectorsChanged = nextDetectors != self.detectorScripts
        self.detectorScripts = nextDetectors
        self.detectorAnchors = nextDetectorAnchors

        self.isReady = true
        self.revision &+= 1
        for key in liveContracts.keys.sorted() where publicContract(key) != nil {
            serviceEvent(key, event: "changed")
        }
        if detectorsChanged {
            onDetectorsChanged?()
        }
    }

    // MARK: - Service Invocation & Events

    /// Includes the browser services that remain available during recovery.
    func hasProvider(for contract: String) -> Bool {
        contractToAddon[contract] != nil
    }

    /// Calls `method` on the active JS provider of `contract`, awaiting initial load if needed.
    func call(contract: String, method: String, args: [AnyJSON] = [], timeoutSeconds: TimeInterval = 15) async throws -> AnyJSON {
        if !isReady { await waitUntilReady() }
        return try await callLoaded(contract: contract, method: method, args: args, timeoutSeconds: timeoutSeconds)
    }

    /// Calls `method` on an already-started JS provider (safe to call from inside another add-on's `setup()`).
    private func callLoaded(contract: String, method: String, args: [AnyJSON] = [], timeoutSeconds: TimeInterval = 15) async throws -> AnyJSON {
        guard publicContract(contract) == nil, !method.hasPrefix("$"),
              let addonName = contractToAddon[contract], let vm = vmsByAddon[addonName] else {
            throw AddonRuntimeError.contractUnavailable(contract)
        }
        return try await vm.call(contract: contract, method: method, args: args, timeoutSeconds: timeoutSeconds)
    }

    /// Workers and dependency proxies use the same contract dispatcher.
    func callFromComponent(_ component: String, windowID: String, profile: String, contract: String,
                           range: String, method: String, payload: AnyJSON, origin: ActionOrigin = .userAction,
                           uses: Set<String> = [], browser: BrowserState? = nil) async throws -> AnyJSON {
        let generation = reloadGeneration
        if !isReady { await waitUntilReady() }
        guard !safeMode, profileID == profile, generation == reloadGeneration,
              let spec = publicContract(contract), AddonSemver(spec.version)?.satisfies(range) == true,
              spec.section.map({ uses.contains($0) }) ?? true else {
            throw AddonRuntimeError.contractUnavailable(contract)
        }
        return try await request(contract, method, payload, from: .component(component, origin, uses, windowID), browser: browser)
    }

    /// Page events are window scoped. Only browser-authorized service add-ons receive them.
    func pageEvent(_ event: String, payload: AnyJSON, windowID: String) {
        guard !safeMode else { return }
        for (key, spec) in ServiceContract.browser where spec.signals.contains(event) {
            serviceEvent(key, event: event, windowID: windowID)
        }
        var object = payload.object ?? [:]
        object["windowId"] = AnyJSON(windowID)
        for vm in vmsByAddon.values where vm.manifest.permissions.contains(.events) && vm.manifest.permissions.contains(.browser) {
            vm.deliverEvent(name: "browser." + event, payload: .object(object))
        }
    }

    static let invalidated = Notification.Name("Aria.ServiceInvalidated")

    /// Ordinary kernel events are separate from host-issued service invalidations.
    func broadcastEvent(from sourceAddon: String = "Kernel", name: String, payload: AnyJSON = .null) {
        for (addonName, vm) in vmsByAddon where addonName != sourceAddon && vm.manifest.permissions.contains(.events) {
            vm.deliverEvent(name: name, payload: payload)
        }
        onKernelEvent?(sourceAddon, name, payload)
    }

    // MARK: - Helpers

    private func disposeAllVMs() {
        let old = vmsByAddon
        vmsByAddon.removeAll()
        contractToAddon.removeAll()
        activeProviders.removeAll()
        preparing.removeAll()
        serviceWrites.removeAll()
        for vm in old.values {
            vm.dispose()
        }
        sqliteStore.closeAll()
    }

    private func appendLog(addon: String, level: String, message: String) {
        logs.append(AddonLogEntry(timestamp: Date(), addonName: addon, level: level, message: message))
        if logs.count > Self.logLimit {
            logs.removeFirst(logs.count - Self.logLimit)
        }
    }

    private static func topologicalOrder(
        manifests: [String: AddonManifest],
        winnerByContract: [String: AddonManifest]
    ) -> (ordered: [AddonManifest], cyclic: [AddonManifest]) {
        var inDegree: [String: Int] = [:]
        var dependents: [String: [String]] = [:]

        for (name, manifest) in manifests {
            inDegree[name] = 0
            var deps = Set<String>()
            for reqContract in manifest.requires.keys {
                if let provider = winnerByContract[reqContract]?.name, provider != name, manifests[provider] != nil {
                    deps.insert(provider)
                }
            }
            for optContract in manifest.optionalRequires.keys {
                if let provider = winnerByContract[optContract]?.name, provider != name, manifests[provider] != nil {
                    deps.insert(provider)
                }
            }
            inDegree[name] = deps.count
            for dep in deps {
                dependents[dep, default: []].append(name)
            }
        }

        var queue = inDegree.filter { $0.value == 0 }.map(\.key).sorted()
        var ordered: [AddonManifest] = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if let manifest = manifests[current] {
                ordered.append(manifest)
            }
            for next in (dependents[current] ?? []).sorted() {
                inDegree[next, default: 0] -= 1
                if inDegree[next] == 0 {
                    queue.append(next)
                }
            }
        }

        let orderedNames = Set(ordered.map(\.name))
        let cyclic = manifests.values
            .filter { !orderedNames.contains($0.name) }
            .sorted { $0.name < $1.name }
        return (ordered, cyclic)
    }
}
