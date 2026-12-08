import Foundation

/// Typed Swift facade bridging `BrowserState` and `PageContentController` to JS service add-on contracts:
/// `storage@1`, `history@1`, `bookmarks@1`, `downloads@1`, `settings@1`, `session@1`, `tabs@1`,
/// `passwords@1`, and `passkeys@1` — with transparent fallback to `BrowserPersistenceStore`.
@MainActor
enum AddonServiceBridge {
    // MARK: - History (`history@1`)

    static func recordHistoryVisit(
        url: URL,
        title: String,
        tabID: UUID?,
        journeyID: UUID?,
        parentVisitID: Int64?,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> Int64? {
        if runtime.hasProvider(for: "history") {
            let origin = BrowserNavigation.originKey(for: url)
            let payload: AnyJSON = .object([
                "url": .string(url.absoluteString),
                "title": .string(title),
                "tabId": tabID.map { .string($0.uuidString) } ?? .null,
                "journeyId": journeyID.map { .string($0.uuidString) } ?? .null,
                "parentVisitId": parentVisitID.map { .number(Double($0)) } ?? .null,
                "origin": origin.map(AnyJSON.string) ?? .null,
            ])
            do {
                let result = try await runtime.call(contract: "history", method: "recordVisit", args: [payload])
                if let numeric = result["numericId"]?.number { return Int64(numeric) }
                if let idStr = result["id"]?.string { return stableInt64ID(from: idStr) }
                if let idNum = result["id"]?.number { return Int64(idNum) }
            } catch {
                NSLog("history@1 recordVisit fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.recordHistoryVisit(
            url: url, title: title, tabID: tabID, journeyID: journeyID, parentVisitID: parentVisitID
        )
    }

    static func loadHistorySnapshot(
        limit: Int,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> StoredHistorySnapshot {
        if runtime.hasProvider(for: "history") {
            do {
                let result = try await runtime.call(
                    contract: "history",
                    method: "loadSnapshot",
                    args: [.object(["limit": AnyJSON(limit)])]
                )
                if let parsed = decodeHistorySnapshot(result) { return parsed }
            } catch {
                NSLog("history@1 loadSnapshot fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loadHistorySnapshot(limit: limit)
    }

    // MARK: - Bookmarks (`bookmarks@1`)

    static func loadBookmarks(
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> [StoredBrowserBookmark] {
        if runtime.hasProvider(for: "bookmarks") {
            do {
                let result = try await runtime.call(contract: "bookmarks", method: "list", args: [])
                if let parsed = decodeBookmarks(result) { return parsed }
            } catch {
                NSLog("bookmarks@1 list fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loadBookmarks()
    }

    static func saveBookmark(
        _ bookmark: StoredBrowserBookmark,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "bookmarks") {
            do {
                _ = try await runtime.call(contract: "bookmarks", method: "save", args: [encodeBookmark(bookmark)])
                return
            } catch {
                NSLog("bookmarks@1 save fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveBookmark(bookmark)
    }

    static func deleteBookmarkAndReindex(
        id: UUID,
        remainingBookmarks: [StoredBrowserBookmark],
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "bookmarks") {
            do {
                let payload: AnyJSON = .object([
                    "id": .string(id.uuidString),
                    "remaining": .array(remainingBookmarks.map(encodeBookmark)),
                ])
                _ = try await runtime.call(contract: "bookmarks", method: "remove", args: [payload])
                return
            } catch {
                NSLog("bookmarks@1 remove fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.deleteBookmarkAndReindex(id: id, remainingBookmarks: remainingBookmarks)
    }

    // MARK: - Favicons (`storage@1`)

    static func saveFavicon(
        origin: String,
        pageURL: URL,
        imageData: Data,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "storage") {
            do {
                let doc: AnyJSON = .object([
                    "id": .string(origin),
                    "origin": .string(origin),
                    "pageUrl": .string(pageURL.absoluteString),
                    "imageData": .string(imageData.base64EncodedString()),
                    "updatedAt": .number(Date().timeIntervalSince1970),
                ])
                _ = try await runtime.call(contract: "storage", method: "put", args: [.string("favicons"), doc])
                return
            } catch {
                NSLog("storage@1 favicons put fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveFavicon(origin: origin, pageURL: pageURL, imageData: imageData)
    }

    // MARK: - Downloads (`downloads@1`)

    static func loadDownloads(
        limit: Int = 50,
        liveDownloadIDs: Set<UUID> = [],
        recoverInterrupted: Bool = false,
        runtime: AddonRuntime = .shared
    ) async -> [BrowserDownload]? {
        guard runtime.hasProvider(for: "downloads") else { return nil }
        do {
            let payload: AnyJSON = .object([
                "limit": AnyJSON(limit),
                "liveIds": .array(liveDownloadIDs.map { .string($0.uuidString) }),
                "recoverInterrupted": .bool(recoverInterrupted),
            ])
            let result = try await runtime.call(contract: "downloads", method: "list", args: [payload])
            return decodeDownloads(result)
        } catch {
            NSLog("downloads@1 list fell back to native store: \(error.localizedDescription)")
            return nil
        }
    }

    static func saveDownload(
        _ download: BrowserDownload,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "downloads") {
            do {
                let payload: AnyJSON = .object([
                    "id": .string(download.id.uuidString),
                    "sourceUrl": download.sourceURL.map { .string($0.absoluteString) } ?? .null,
                    "destinationPath": download.destinationURL.map { .string($0.path) } ?? .null,
                    "suggestedFilename": .string(download.suggestedFilename),
                    "receivedBytes": .number(Double(download.receivedBytes)),
                    "expectedBytes": download.expectedBytes.map { .number(Double($0)) } ?? .null,
                    "startedAt": .number(download.startedAt.timeIntervalSince1970),
                    "finishedAt": download.finishedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                    "status": .string(download.status.storageValue),
                    "errorMessage": download.errorMessage.map(AnyJSON.string) ?? .null,
                ])
                _ = try await runtime.call(contract: "downloads", method: "save", args: [payload])
                return
            } catch {
                NSLog("downloads@1 save fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveDownload(download)
    }

    // MARK: - Settings & Media Permissions (`settings@1`)

    static func loadSettings(runtime: AddonRuntime = .shared) async -> [String: String]? {
        guard runtime.hasProvider(for: "settings") else { return nil }
        do {
            let result = try await runtime.call(contract: "settings", method: "getAll", args: [])
            guard let obj = result.object else { return nil }
            var out: [String: String] = [:]
            for (k, v) in obj {
                if let str = v.string { out[k] = str }
            }
            return out
        } catch {
            NSLog("settings@1 getAll fell back to native store: \(error.localizedDescription)")
            return nil
        }
    }

    static func saveSetting(
        key: String,
        value: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "settings") {
            do {
                _ = try await runtime.call(
                    contract: "settings",
                    method: "set",
                    args: [.object(["key": .string(key), "value": .string(value)])]
                )
                return
            } catch {
                NSLog("settings@1 set fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveSetting(key: key, value: value)
    }

    static func loadMediaPermissions(runtime: AddonRuntime = .shared) async -> [StoredMediaPermissionDecision]? {
        guard runtime.hasProvider(for: "settings") else { return nil }
        do {
            let result = try await runtime.call(contract: "settings", method: "getMediaPermissions", args: [])
            guard let list = result.array else { return nil }
            return list.compactMap { item in
                guard let origin = item["origin"]?.string,
                      let deviceKind = item["deviceKind"]?.string else { return nil }
                return StoredMediaPermissionDecision(
                    origin: origin,
                    deviceKind: deviceKind,
                    isAllowed: item["isAllowed"]?.bool ?? false
                )
            }
        } catch {
            NSLog("settings@1 getMediaPermissions fell back to native store: \(error.localizedDescription)")
            return nil
        }
    }

    static func saveMediaPermissionDecision(
        origin: String,
        deviceKind: String,
        isAllowed: Bool,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "settings") {
            do {
                _ = try await runtime.call(
                    contract: "settings",
                    method: "setMediaPermission",
                    args: [.object([
                        "origin": .string(origin),
                        "deviceKind": .string(deviceKind),
                        "isAllowed": .bool(isAllowed),
                    ])]
                )
                return
            } catch {
                NSLog("settings@1 setMediaPermission fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveMediaPermissionDecision(origin: origin, deviceKind: deviceKind, isAllowed: isAllowed)
    }

    // MARK: - Session & Tabs (`session@1` / `tabs@1`)

    static func loadSession(
        sessionID: String = BrowserDatabase.defaultSessionID,
        runtime: AddonRuntime = .shared
    ) async -> StoredBrowserSession?? {
        let contract = runtime.hasProvider(for: "tabs") ? "tabs" : (runtime.hasProvider(for: "session") ? "session" : nil)
        guard let contract else { return nil }
        let method = contract == "tabs" ? "loadSession" : "load"
        do {
            let result = try await runtime.call(
                contract: contract,
                method: method,
                args: [.object(["sessionId": .string(sessionID)])]
            )
            if result == .null { return .some(nil) }
            guard let obj = result.object else { return nil }
            let selectedID = obj["selectedTabId"]?.string.flatMap(UUID.init(uuidString:))
            let rawTabs = obj["tabs"]?.array ?? []
            let tabs: [StoredBrowserTab] = rawTabs.compactMap { item in
                guard let rawID = item["id"]?.string, let id = UUID(uuidString: rawID) else { return nil }
                let position = item["position"]?.number.map(Int.init) ?? 0
                let title = item["title"]?.string ?? "New Tab"
                let url = item["url"]?.string.flatMap(URL.init(string:))
                let faviconData = item["faviconBase64"]?.string.flatMap { Data(base64Encoded: $0) }
                return StoredBrowserTab(id: id, position: position, title: title, url: url, faviconData: faviconData)
            }
            return .some(StoredBrowserSession(selectedTabID: selectedID, tabs: tabs))
        } catch {
            NSLog("\(contract)@1 \(method) fell back to native store: \(error.localizedDescription)")
            return nil
        }
    }

    static func saveSession(
        sessionID: String = BrowserDatabase.defaultSessionID,
        tabs: [BrowserTabSnapshot],
        selectedTabID: UUID?,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        let contract = runtime.hasProvider(for: "tabs") ? "tabs" : (runtime.hasProvider(for: "session") ? "session" : nil)
        if let contract {
            let method = contract == "tabs" ? "saveSession" : "save"
            do {
                let payload: AnyJSON = .object([
                    "sessionId": .string(sessionID),
                    "selectedTabId": selectedTabID.map { .string($0.uuidString) } ?? .null,
                    "tabs": .array(tabs.map { tab in
                        .object([
                            "id": .string(tab.id.uuidString),
                            "position": AnyJSON(tab.position),
                            "title": .string(tab.title),
                            "url": tab.url.map { .string($0.absoluteString) } ?? .null,
                        ])
                    }),
                ])
                _ = try await runtime.call(contract: contract, method: method, args: [payload])
                return
            } catch {
                NSLog("\(contract)@1 \(method) fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.saveSession(sessionID: sessionID, tabs: tabs, selectedTabID: selectedTabID)
    }

    static func deleteSession(
        sessionID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        guard sessionID != BrowserDatabase.defaultSessionID else { return }
        let contract = runtime.hasProvider(for: "tabs") ? "tabs" : (runtime.hasProvider(for: "session") ? "session" : nil)
        if let contract {
            let method = contract == "tabs" ? "removeSession" : "remove"
            do {
                _ = try await runtime.call(contract: contract, method: method, args: [.object(["sessionId": .string(sessionID)])])
                return
            } catch {
                NSLog("\(contract)@1 \(method) fell back to native store: \(error.localizedDescription)")
            }
        }
        await fallback.deleteSession(sessionID: sessionID)
    }

    static func pruneSessions(
        keeping liveSessionIDs: Set<String>,
        runtime: AddonRuntime = .shared
    ) async {
        let contract = runtime.hasProvider(for: "tabs") ? "tabs" : (runtime.hasProvider(for: "session") ? "session" : nil)
        guard let contract else { return }
        let method = contract == "tabs" ? "pruneSessions" : "prune"
        _ = try? await runtime.call(
            contract: contract,
            method: method,
            args: [.object(["keepIds": .array(liveSessionIDs.map(AnyJSON.string))])]
        )
    }

    // MARK: - Sealed Passwords (`passwords@1` — sealing/unsealing stays in Swift kernel)

    static func loadLoginCredentials(
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> [StoredLoginCredential] {
        if runtime.hasProvider(for: "passwords") {
            do {
                let result = try await runtime.call(contract: "passwords", method: "list", args: [])
                if let decoded = decodeLoginCredentials(result) { return decoded }
            } catch {
                NSLog("passwords@1 list fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loadLoginCredentials()
    }

    static func loadLoginCredentials(
        forOrigin origin: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> [StoredLoginCredential] {
        if runtime.hasProvider(for: "passwords") {
            do {
                let result = try await runtime.call(
                    contract: "passwords",
                    method: "listForOrigin",
                    args: [.object(["origin": .string(origin)])]
                )
                if let decoded = decodeLoginCredentials(result) { return decoded }
            } catch {
                NSLog("passwords@1 listForOrigin fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loadLoginCredentials(forOrigin: origin)
    }

    static func saveLoginCredential(
        _ credential: StoredLoginCredential,
        password: String,
        replacing staleIDs: Set<UUID> = [],
        profileID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> String? {
        if runtime.hasProvider(for: "passwords") {
            do {
                let sealed = try BrowserSecretBox.seal(password, profileID: profileID)
                let payload: AnyJSON = .object([
                    "credential": encodeLoginCredential(credential),
                    "sealedPassword": .string(sealed.base64EncodedString()),
                    "replacingIds": .array(staleIDs.map { .string($0.uuidString) }),
                ])
                _ = try await runtime.call(contract: "passwords", method: "save", args: [payload])
                return nil
            } catch {
                NSLog("passwords@1 save fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.saveLoginCredential(credential, password: password, replacing: staleIDs)
    }

    static func saveLoginCredentialsBatch(
        _ entries: [(credential: StoredLoginCredential, password: String)],
        profileID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> Int {
        guard !entries.isEmpty else { return 0 }
        if runtime.hasProvider(for: "passwords") {
            do {
                let encoded: [AnyJSON] = try entries.map { entry in
                    let sealed = try BrowserSecretBox.seal(entry.password, profileID: profileID)
                    return .object([
                        "credential": encodeLoginCredential(entry.credential),
                        "sealedPassword": .string(sealed.base64EncodedString()),
                    ])
                }
                let result = try await runtime.call(contract: "passwords", method: "saveBatch", args: [.array(encoded)])
                if let count = result.number { return Int(count) }
            } catch {
                NSLog("passwords@1 saveBatch fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.saveLoginCredentialsBatch(entries)
    }

    static func loginPassword(
        id: UUID,
        profileID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> String? {
        if runtime.hasProvider(for: "passwords") {
            do {
                let result = try await runtime.call(
                    contract: "passwords",
                    method: "getSealedSecret",
                    args: [.object(["id": .string(id.uuidString)])]
                )
                if let b64 = result.string, let sealed = Data(base64Encoded: b64),
                   let opened = try? BrowserSecretBox.openString(sealed, profileID: profileID) {
                    return opened
                }
            } catch {
                NSLog("passwords@1 getSealedSecret fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loginPassword(id: id)
    }

    static func markLoginCredentialUsed(
        id: UUID,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "passwords") {
            do {
                _ = try await runtime.call(contract: "passwords", method: "markUsed", args: [.object(["id": .string(id.uuidString)])])
                return
            } catch {}
        }
        await fallback.markLoginCredentialUsed(id: id)
    }

    static func deleteLoginCredential(
        id: UUID,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> Bool {
        if runtime.hasProvider(for: "passwords") {
            do {
                let res = try await runtime.call(contract: "passwords", method: "remove", args: [.object(["id": .string(id.uuidString)])])
                return res.bool ?? true
            } catch {
                NSLog("passwords@1 remove fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.deleteLoginCredential(id: id)
    }

    static func loadNeverSaveOrigins(
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> [String] {
        if runtime.hasProvider(for: "passwords") {
            do {
                let res = try await runtime.call(contract: "passwords", method: "listNeverSave", args: [])
                if let arr = res.array { return arr.compactMap(\.string) }
            } catch {}
        }
        return await fallback.loadNeverSaveOrigins()
    }

    static func setNeverSave(
        origin: String,
        _ isNeverSaved: Bool,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "passwords") {
            do {
                _ = try await runtime.call(
                    contract: "passwords",
                    method: "setNeverSave",
                    args: [.object(["origin": .string(origin), "neverSave": .bool(isNeverSaved)])]
                )
                return
            } catch {}
        }
        await fallback.setNeverSave(origin: origin, isNeverSaved)
    }

    // MARK: - Sealed Passkeys (`passkeys@1` — WebAuthn verification, Touch ID & CryptoKit stay in Swift kernel)

    static func loadPasskeys(
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> [StoredPasskey] {
        if runtime.hasProvider(for: "passkeys") {
            do {
                let res = try await runtime.call(contract: "passkeys", method: "list", args: [])
                if let decoded = decodePasskeys(res) { return decoded }
            } catch {
                NSLog("passkeys@1 list fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.loadPasskeys()
    }

    static func savePasskey(
        _ passkey: StoredPasskey,
        privateKey: Data,
        profileID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> String? {
        if runtime.hasProvider(for: "passkeys") {
            do {
                let sealed = try BrowserSecretBox.seal(privateKey, profileID: profileID)
                let payload: AnyJSON = .object([
                    "passkey": .object([
                        "id": .string(passkey.id),
                        "rpId": .string(passkey.rpID),
                        "userHandleBase64": .string(passkey.userHandle.base64EncodedString()),
                        "userName": .string(passkey.userName),
                        "displayName": .string(passkey.displayName),
                        "signCount": .number(Double(passkey.signCount)),
                        "createdAt": .number(passkey.createdAt.timeIntervalSince1970),
                        "lastUsedAt": passkey.lastUsedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                    ]),
                    "sealedPrivateKey": .string(sealed.base64EncodedString()),
                ])
                _ = try await runtime.call(contract: "passkeys", method: "save", args: [payload])
                return nil
            } catch {
                NSLog("passkeys@1 save fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.savePasskey(passkey, privateKey: privateKey)
    }

    static func passkeyPrivateKey(
        id: String,
        profileID: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async -> Data? {
        if runtime.hasProvider(for: "passkeys") {
            do {
                let res = try await runtime.call(contract: "passkeys", method: "getSealedPrivateKey", args: [.object(["id": .string(id)])])
                if let b64 = res.string, let sealed = Data(base64Encoded: b64),
                   let opened = try? BrowserSecretBox.open(sealed, profileID: profileID) {
                    return opened
                }
            } catch {
                NSLog("passkeys@1 getSealedPrivateKey fell back to native store: \(error.localizedDescription)")
            }
        }
        return await fallback.passkeyPrivateKey(id: id)
    }

    static func markPasskeyUsed(
        id: String,
        signCount: UInt32,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "passkeys") {
            do {
                _ = try await runtime.call(
                    contract: "passkeys",
                    method: "markUsed",
                    args: [.object(["id": .string(id), "signCount": .number(Double(signCount))])]
                )
                return
            } catch {}
        }
        await fallback.markPasskeyUsed(id: id, signCount: signCount)
    }

    static func deletePasskey(
        id: String,
        runtime: AddonRuntime = .shared,
        fallback: BrowserPersistenceStore
    ) async {
        if runtime.hasProvider(for: "passkeys") {
            do {
                _ = try await runtime.call(contract: "passkeys", method: "remove", args: [.object(["id": .string(id)])])
                return
            } catch {}
        }
        await fallback.deletePasskey(id: id)
    }

    // MARK: - Encoding & Decoding

    private static func encodeBookmark(_ bookmark: StoredBrowserBookmark) -> AnyJSON {
        .object([
            "id": .string(bookmark.id.uuidString),
            "position": AnyJSON(bookmark.position),
            "title": .string(bookmark.title),
            "url": .string(bookmark.url.absoluteString),
        ])
    }

    private static func encodeLoginCredential(_ item: StoredLoginCredential) -> AnyJSON {
        .object([
            "id": .string(item.id.uuidString),
            "origin": .string(item.normalizedOrigin),
            "scheme": .string(item.scheme),
            "host": .string(item.host),
            "port": item.port.map { .number(Double($0)) } ?? .null,
            "username": .string(item.username),
            "usernameFieldName": item.usernameFieldName.map(AnyJSON.string) ?? .null,
            "passwordFieldName": item.passwordFieldName.map(AnyJSON.string) ?? .null,
            "createdAt": .number(item.createdAt.timeIntervalSince1970),
            "updatedAt": .number(item.updatedAt.timeIntervalSince1970),
            "lastUsedAt": item.lastUsedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
        ])
    }

    static func decodeBookmarks(_ json: AnyJSON) -> [StoredBrowserBookmark]? {
        guard let list = json.array else { return nil }
        var out: [StoredBrowserBookmark] = []
        out.reserveCapacity(list.count)
        for item in list {
            guard let rawID = item["id"]?.string,
                  let id = UUID(uuidString: rawID),
                  let rawURL = item["url"]?.string,
                  let url = URL(string: rawURL) else { continue }
            let position = item["position"]?.number.map(Int.init) ?? out.count
            let title = item["title"]?.string ?? url.host() ?? rawURL
            out.append(StoredBrowserBookmark(id: id, position: position, title: title, url: url))
        }
        return out.sorted { $0.position < $1.position }
    }

    static func decodeDownloads(_ json: AnyJSON) -> [BrowserDownload]? {
        guard let list = json.array else { return nil }
        return list.compactMap { item in
            guard let rawID = item["id"]?.string, let id = UUID(uuidString: rawID) else { return nil }
            let sourceURL = item["sourceUrl"]?.string.flatMap(URL.init(string:))
            let destinationURL = item["destinationPath"]?.string.map(URL.init(fileURLWithPath:))
            let suggestedFilename = item["suggestedFilename"]?.string ?? "Download"
            let receivedBytes = Int64(item["receivedBytes"]?.number ?? 0)
            let expectedBytes = item["expectedBytes"]?.number.map(Int64.init)
            let startedAt = Date(timeIntervalSince1970: item["startedAt"]?.number ?? 0)
            let finishedAt = item["finishedAt"]?.number.map(Date.init(timeIntervalSince1970:))
            let status = BrowserDownloadStatus(storageValue: item["status"]?.string ?? BrowserDownloadStatus.failed.storageValue)
            let errorMessage = item["errorMessage"]?.string
            return BrowserDownload(
                id: id, sourceURL: sourceURL, destinationURL: destinationURL, suggestedFilename: suggestedFilename,
                receivedBytes: receivedBytes, expectedBytes: expectedBytes, startedAt: startedAt,
                finishedAt: finishedAt, status: status, errorMessage: errorMessage
            )
        }
    }

    static func decodeLoginCredentials(_ json: AnyJSON) -> [StoredLoginCredential]? {
        guard let list = json.array else { return nil }
        return list.compactMap { item in
            guard let rawID = item["id"]?.string, let id = UUID(uuidString: rawID),
                  let origin = item["origin"]?.string,
                  let scheme = item["scheme"]?.string,
                  let host = item["host"]?.string else { return nil }
            return StoredLoginCredential(
                id: id,
                origin: origin,
                scheme: scheme,
                host: host,
                port: item["port"]?.number.map(Int.init),
                username: item["username"]?.string ?? "",
                usernameFieldName: item["usernameFieldName"]?.string,
                passwordFieldName: item["passwordFieldName"]?.string,
                createdAt: Date(timeIntervalSince1970: item["createdAt"]?.number ?? 0),
                updatedAt: Date(timeIntervalSince1970: item["updatedAt"]?.number ?? 0),
                lastUsedAt: item["lastUsedAt"]?.number.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    static func decodePasskeys(_ json: AnyJSON) -> [StoredPasskey]? {
        guard let list = json.array else { return nil }
        return list.compactMap { item in
            guard let id = item["id"]?.string, let rpID = item["rpId"]?.string else { return nil }
            let userHandle = item["userHandleBase64"]?.string.flatMap { Data(base64Encoded: $0) } ?? Data()
            return StoredPasskey(
                id: id,
                rpID: rpID,
                userHandle: userHandle,
                userName: item["userName"]?.string ?? "",
                displayName: item["displayName"]?.string ?? "",
                signCount: UInt32(clamping: Int64(item["signCount"]?.number ?? 0)),
                createdAt: Date(timeIntervalSince1970: item["createdAt"]?.number ?? 0),
                lastUsedAt: item["lastUsedAt"]?.number.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    static func decodeHistorySnapshot(_ json: AnyJSON) -> StoredHistorySnapshot? {
        guard let obj = json.object,
              let rawVisits = obj["visits"]?.array,
              let rawNodes = obj["treeNodes"]?.array else { return nil }

        var visits: [StoredHistoryVisit] = []
        visits.reserveCapacity(rawVisits.count)
        for item in rawVisits {
            guard let rawURL = item["url"]?.string, let url = URL(string: rawURL) else { continue }
            let id = parseInt64ID(item["id"])
            let title = item["title"]?.string ?? url.host() ?? rawURL
            let visitedAt = Date(timeIntervalSince1970: item["visitedAt"]?.number ?? 0)
            visits.append(StoredHistoryVisit(id: id, title: title, url: url, visitedAt: visitedAt, faviconData: nil))
        }

        var treeNodes: [StoredHistoryTreeNode] = []
        treeNodes.reserveCapacity(rawNodes.count)
        for item in rawNodes {
            guard let rawJourneyID = item["journeyId"]?.string,
                  let journeyID = UUID(uuidString: rawJourneyID),
                  let rawURL = item["url"]?.string,
                  let url = URL(string: rawURL) else { continue }
            let id = parseInt64ID(item["id"])
            let parentID: Int64? = {
                guard let rawParent = item["parentId"], rawParent != .null else { return nil }
                return parseInt64ID(rawParent)
            }()
            let title = item["title"]?.string ?? url.host() ?? rawURL
            let visitedAt = Date(timeIntervalSince1970: item["visitedAt"]?.number ?? 0)
            treeNodes.append(
                StoredHistoryTreeNode(id: id, journeyID: journeyID, parentID: parentID, title: title, url: url, visitedAt: visitedAt, faviconData: nil)
            )
        }

        var faviconsByOrigin: [String: Data] = [:]
        if let rawFavicons = obj["faviconsByOrigin"]?.object {
            for (origin, val) in rawFavicons {
                if let b64 = val.string, let data = Data(base64Encoded: b64), !data.isEmpty {
                    faviconsByOrigin[origin] = data
                }
            }
        }

        return StoredHistorySnapshot(visits: visits, treeNodes: treeNodes, faviconsByOrigin: faviconsByOrigin)
    }

    private static func parseInt64ID(_ value: AnyJSON?) -> Int64 {
        guard let value else { return 0 }
        switch value {
        case .number(let n): return Int64(n)
        case .string(let s): return stableInt64ID(from: s)
        default: return 0
        }
    }

    static func stableInt64ID(from raw: String) -> Int64 {
        if let direct = Int64(raw) { return direct }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int64(hash & 0x7FFF_FFFF_FFFF_FFFF)
    }
}
