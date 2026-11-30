import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Page Content: what Aria adds to websites — password filling, passkeys and video controls.
struct SettingsPageContentSection: View {
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore
    let profile: BrowserProfile
    let draftStore: LayoutEditorDraftStore
    let runtimeState: RuntimeState
    let previewEnvironment: LayoutEnvironment

    @State private var search = ""
    @State private var editor: LoginEditor?
    @State private var revealed: [UUID: String] = [:]
    @State private var importMessage: String?
    @State private var deletingLogin: StoredLoginCredential?
    @State private var deletingPasskey: StoredPasskey?

    var body: some View {
        SettingsScrollPage(
            title: "Page Content",
            subtitle: "What Aria adds to websites: password filling, passkeys and video controls. Passwords and passkeys are encrypted and kept in this profile's database on this Mac."
        ) {
            passwordsCard
            savedPasswordsCard
            passkeysCard
            videoCard
            layoutCard
        }
        .onAppear { browser.refreshPageContentData() }
        .onChange(of: profile.id) { _, _ in revealed.removeAll(); editor = nil }
        .onDisappear { revealed.removeAll() }
        .sheet(item: $editor) { editor in
            LoginEditorSheet(editor: editor) { site, username, password in
                browser.saveLoginCredential(origin: site, username: username, password: password, replacing: editor.login?.id)
                if let id = editor.login?.id { revealed.removeValue(forKey: id) }
                self.editor = nil
            } onCancel: {
                self.editor = nil
            }
        }
        .alert("Delete this login?", isPresented: Binding(get: { deletingLogin != nil }, set: { if !$0 { deletingLogin = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let login = deletingLogin { browser.deleteLoginCredential(id: login.id) }
            }
        } message: {
            Text("The password for \(deletingLogin?.username.nonEmpty ?? "this account") on \(deletingLogin?.displayHost ?? "") is removed from Aria.")
        }
        .alert("Delete this passkey?", isPresented: Binding(get: { deletingPasskey != nil }, set: { if !$0 { deletingPasskey = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                if let passkey = deletingPasskey { browser.deletePasskey(id: passkey.id) }
            }
        } message: {
            Text("You won't be able to sign in to \(deletingPasskey?.rpID ?? "the site") with it. The site may still list it until you remove it there too.")
        }
    }

    // MARK: Passwords

    private var passwordsCard: some View {
        SettingsCard(title: "Passwords", icon: "key") {
            VStack(spacing: 12) {
                toggleRow("Fill passwords", "Show your saved logins when you click a sign-in field.", \.fillsPasswords)
                Divider().opacity(0.4)
                toggleRow("Offer to save passwords", "Ask to save or update a password after you sign in.", \.offersToSavePasswords)
                Divider().opacity(0.4)
                toggleRow("Suggest strong passwords", "Offer a generated password on sign-up and change-password forms.", \.suggestsStrongPasswords)
            }
        }
    }

    private var filteredLogins: [StoredLoginCredential] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return browser.loginCredentials }
        return browser.loginCredentials.filter {
            $0.displayHost.lowercased().contains(query) || $0.username.lowercased().contains(query)
        }
    }

    private var savedPasswordsCard: some View {
        let logins = filteredLogins
        return SettingsCard(title: "Saved Passwords (\(browser.loginCredentials.count))", icon: "list.bullet.rectangle") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("Search sites and usernames", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Button("Add…") { editor = LoginEditor(login: nil, password: "") }
                    Button("Import…", action: importPasswords)
                        .help("Import a CSV exported from Chrome, Safari, Firefox, Edge or Bitwarden")
                }

                if let error = browser.passwordLastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }
                if let importMessage {
                    Label(importMessage, systemImage: "tray.and.arrow.down")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                if logins.isEmpty {
                    Text(browser.loginCredentials.isEmpty
                         ? "No saved passwords yet. Sign in on a site and Aria offers to save it, or add one here."
                         : "No logins match “\(search)”.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(logins.enumerated()), id: \.element.id) { index, login in
                            if index > 0 { Divider().opacity(0.4) }
                            loginRow(login)
                        }
                    }
                }

                if !browser.neverSaveOrigins.isEmpty {
                    Divider().opacity(0.4)
                    Text("Never Saved")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(browser.neverSaveOrigins, id: \.self) { origin in
                        HStack {
                            Text(origin.replacingOccurrences(of: "https://", with: ""))
                                .font(.system(size: 12.5))
                            Spacer()
                            Button("Allow Saving") { browser.setNeverSave(origin: origin, false) }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func loginRow(_ login: StoredLoginCredential) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: "key.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(login.displayHost)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(login.username.isEmpty ? "No username" : login.username)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let password = revealed[login.id] {
                Text(password)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .trailing)
            }
            Button {
                if revealed[login.id] != nil {
                    revealed.removeValue(forKey: login.id)
                } else {
                    withPassword(for: login) { revealed[login.id] = $0 }
                }
            } label: {
                Image(systemName: revealed[login.id] == nil ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(revealed[login.id] == nil ? "Show Password" : "Hide Password")
            Button {
                browser.copyLoginCredentialPassword(id: login.id)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy Password")
            Menu {
                if !login.username.isEmpty {
                    Button("Copy Username") { browser.copyLoginCredentialUsername(id: login.id) }
                }
                Button("Edit…") {
                    withPassword(for: login) { editor = LoginEditor(login: login, password: $0) }
                }
                Divider()
                Button("Delete…", role: .destructive) { deletingLogin = login }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 7)
    }

    /// Reads a login's password once the person at the Mac has confirmed it's them.
    private func withPassword(for login: StoredLoginCredential, _ use: @escaping (String) -> Void) {
        Task { @MainActor in
            guard let password = await browser.authenticatedPassword(id: login.id, reason: "show your saved password") else { return }
            use(password)
        }
    }

    private func importPasswords() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a passwords CSV exported from another browser or password manager."
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            switch await browser.importPasswords(from: url) {
            case .success(let count):
                importMessage = count == 0
                    ? "No logins were found in \(url.lastPathComponent)."
                    : "Imported \(count) login\(count == 1 ? "" : "s"). The CSV holds your passwords unencrypted, so delete it when you're done."
            case .failure(let error):
                importMessage = error.message
            }
        }
    }

    // MARK: Passkeys

    private var passkeysCard: some View {
        SettingsCard(title: "Passkeys", icon: "person.badge.key") {
            VStack(alignment: .leading, spacing: 12) {
                toggleRow(
                    "Use passkeys",
                    "Sites can save passkeys in Aria and sign in with them. Touch ID or your Mac password confirms each one. They stay on this Mac and don't sync.",
                    \.passkeysEnabled
                )
                if browser.passkeys.isEmpty {
                    Text("No passkeys yet. When a site offers to create one, Aria keeps it here.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Divider().opacity(0.4)
                    VStack(spacing: 0) {
                        ForEach(Array(browser.passkeys.enumerated()), id: \.element.id) { index, passkey in
                            if index > 0 { Divider().opacity(0.4) }
                            passkeyRow(passkey)
                        }
                    }
                }
            }
        }
    }

    private func passkeyRow(_ passkey: StoredPasskey) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.green.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(passkey.rpID)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text([passkey.userName.nonEmpty ?? passkey.displayName.nonEmpty ?? "No account name", lastUsed(passkey)]
                    .joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(role: .destructive) {
                deletingPasskey = passkey
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete Passkey")
        }
        .padding(.vertical, 7)
    }

    private func lastUsed(_ passkey: StoredPasskey) -> String {
        if let used = passkey.lastUsedAt {
            return "Last used " + used.formatted(.relative(presentation: .named))
        }
        return "Created " + passkey.createdAt.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: Video

    private var videoCard: some View {
        let speeds = Set(PageContentSettings.videoSpeeds + [browser.pageContentSettings.defaultVideoSpeed]).sorted()
        return SettingsCard(title: "Video", icon: "play.rectangle") {
            VStack(spacing: 12) {
                toggleRow("Speed control", "A small control over a video while the pointer is on it.", \.showsVideoController)
                Divider().opacity(0.4)
                toggleRow(
                    "Keyboard shortcuts",
                    "S slower, D faster, R switches between 1× and your last speed, Z back 10 seconds, X forward 10 seconds.",
                    \.videoShortcuts
                )
                Divider().opacity(0.4)
                toggleRow("Picture in Picture button", "Adds a button to the speed control that pops the video out.", \.showsPictureInPicture)
                Divider().opacity(0.4)
                SettingsRow(title: "Starting speed", detail: "Videos start playing at this speed.") {
                    Picker("Starting speed", selection: setting(\.defaultVideoSpeed)) {
                        ForEach(speeds, id: \.self) { speed in
                            Text(speed.formatted(.number.precision(.fractionLength(0...2))) + "×").tag(speed)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }
                Divider().opacity(0.4)
                toggleRow("Remember the last speed", "The speed you pick on a video becomes the starting speed.", \.remembersVideoSpeed)
            }
        }
    }

    /// The autofill list and video control, in a smaller layout editor of their own.
    private var layoutCard: some View {
        SettingsCard(title: "Layout", icon: "rectangle.3.group") {
            LayoutEditor(
                store: layoutStore,
                windowSize: PageContentLayout.canvasSize,
                contentBounds: CGRect(origin: .zero, size: PageContentLayout.canvasSize),
                tab: nil,
                initialSnapshot: nil,
                profile: profile,
                draftStore: draftStore,
                state: runtimeState,
                bookmarks: browser.bookmarks,
                environment: previewEnvironment,
                windowBackground: AnyView(PageContentCanvas()),
                scope: .pageContent,
                onBackToSettings: nil
            )
            .frame(height: 520)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
            }
        }
    }

    // MARK: Helpers

    private func setting<Value>(_ keyPath: WritableKeyPath<PageContentSettings, Value>) -> Binding<Value> {
        Binding(
            get: { browser.pageContentSettings[keyPath: keyPath] },
            set: { value in browser.updatePageContentSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private func toggleRow(_ title: String, _ detail: String, _ keyPath: WritableKeyPath<PageContentSettings, Bool>) -> some View {
        SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: setting(keyPath))
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A login being added or edited.
private struct LoginEditor: Identifiable {
    let id = UUID()
    let login: StoredLoginCredential?
    let password: String
}

private struct LoginEditorSheet: View {
    let isNew: Bool
    let onSave: (_ site: String, _ username: String, _ password: String) -> Void
    let onCancel: () -> Void

    @State private var site: String
    @State private var username: String
    @State private var password: String
    @State private var showsPassword = false

    init(editor: LoginEditor, onSave: @escaping (String, String, String) -> Void, onCancel: @escaping () -> Void) {
        isNew = editor.login == nil
        self.onSave = onSave
        self.onCancel = onCancel
        _site = State(initialValue: editor.login?.normalizedOrigin ?? "")
        _username = State(initialValue: editor.login?.username ?? "")
        _password = State(initialValue: editor.password)
    }

    private var canSave: Bool {
        StoredLoginCredential.parseOrigin(from: site) != nil && !password.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add Login" : "Edit Login")
                .font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                TextField("Site (e.g. https://github.com)", text: $site)
                TextField("Username or email", text: $username)
                HStack(spacing: 6) {
                    Group {
                        if showsPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    Button {
                        showsPassword.toggle()
                    } label: {
                        Image(systemName: showsPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showsPassword ? "Hide Password" : "Show Password")
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { onSave(site, username, password) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 400)
    }
}
