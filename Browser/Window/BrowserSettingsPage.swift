import AppKit
import SwiftUI

/// Native tabbed Settings hub at `browser://settings[/<section>]`.
struct BrowserSettingsPage: View {
    static let sidebarWidth: CGFloat = 214
    /// Comes from the tab's `browser://settings/<section>` URL; picking a section loads that URL.
    let section: BrowserSettingsSection
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore
    let layoutHistory: LayoutEditorHistory
    @ObservedObject var keybindStore: KeybindStore
    @ObservedObject var profileStore: ProfileStore
    @ObservedObject var defaultBrowser: DefaultBrowserController
    @ObservedObject private var addonRuntime = AddonRuntime.shared

    let windowSize: CGSize
    let contentBounds: CGRect
    let runtimeState: RuntimeState
    let previewEnvironment: LayoutEnvironment
    let windowBackground: AnyView
    let onSectionChange: (BrowserSettingsSection) -> Void

    @State private var showsPageListInLayout = false

    var body: some View {
        HStack(spacing: 0) {
            if section != .layout || showsPageListInLayout {
                settingsSidebar
                    .frame(width: Self.sidebarWidth)
                    .background(Color(nsColor: .underPageBackgroundColor))
                Divider()
            }

            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: section) { showsPageListInLayout = false }
        .onAppear {
            defaultBrowser.refresh()
            if browser.databasePath.isEmpty {
                browser.refreshDatabaseState()
            }
        }
    }

    private func selectSection(_ newSection: BrowserSettingsSection) {
        showsPageListInLayout = false
        if newSection != section { onSectionChange(newSection) }
    }

    private var settingsSidebar: some View {
        let profile = profileStore.activeProfile
        let profileTint = Color(nsColor: NSColor(hexString: profile.accentHex) ?? .controlAccentColor)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(profileTint.opacity(0.18))
                        .frame(width: 32, height: 32)
                    Image(systemName: profile.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(profileTint)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Settings")
                        .font(.system(size: 14, weight: .bold))
                    Text(profile.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider().opacity(0.5)

            VStack(spacing: 3) {
                ForEach(BrowserSettingsSection.allCases) { section in
                    sidebarRow(for: section)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)

            Spacer()


        }
    }

    private func sidebarRow(for section: BrowserSettingsSection) -> some View {
        let isSelected = self.section == section
        return Button {
            selectSection(section)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.iconSystemName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .frame(width: 18)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)

                Spacer()

                if section == .layout && layoutStore.hasConfigReadError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? .white : .orange)
                } else if section == .addons {
                    let hasAddonIssue = addonRuntime.safeMode
                        || addonRuntime.records.contains { !$0.status.isHealthy && $0.status != .disabled && $0.status != .standby($0.status.detail ?? "") }
                        || !layoutStore.componentErrors.isEmpty
                    if hasAddonIssue {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? .white : .orange)
                    } else {
                        Text("\(addonRuntime.records.count + layoutStore.userComponents.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07)))
                    }
                } else if section == .profiles {
                    if profileStore.isManifestReadOnly {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? .white : .orange)
                    } else {
                        Text("\(profileStore.profiles.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07)))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cursor(.pointingHand)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch section {
        case .general:
            SettingsGeneralSection(
                browser: browser,
                layoutStore: layoutStore,
                profileStore: profileStore,
                defaultBrowser: defaultBrowser,
                onSelectSection: selectSection
            )
        case .addons:
            SettingsAddonsSection(
                layoutStore: layoutStore,
                addonRuntime: addonRuntime
            )
        case .layout:
            LayoutEditor(
                store: layoutStore,
                windowSize: windowSize,
                contentBounds: contentBounds,
                profile: profileStore.activeProfile,
                history: layoutHistory,
                state: runtimeState,
                environment: previewEnvironment,
                windowBackground: windowBackground,
                onOpenPasswords: { browser.openInternalPage(.passwords) },
                onOpenGeneralSettings: { selectSection(.general) },
                onBackToSettings: showsPageListInLayout ? nil : { showsPageListInLayout = true }
            )
        case .pages:
            pagesSection
        case .keybinds:
            SettingsKeybindsSection(keybindStore: keybindStore, layoutStore: layoutStore)
        case .profiles:
            SettingsProfilesSection(profileStore: profileStore, layoutStore: layoutStore)
        }
    }

    private var pagesSection: some View {
        let pageComponents = layoutStore.userComponents
            .filter { $0.opensAs == .page }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        return SettingsScrollPage(title: "Pages", subtitle: "Built-in pages and the pages your components add. Open one in a tab.") {
        } content: {
            VStack(spacing: 0) {
                pageLink(.settings)
                Divider()
                pageLink(.passwords)
                ForEach(pageComponents) { component in
                    Divider()
                    HStack(spacing: 0) {
                        pageLink(.component(route: component.pageRoute))
                        if let source = component.source {
                            ComponentFileMenu(store: layoutStore, source: source)
                                .padding(.trailing, 14)
                        }
                    }
                }
            }
            .settingsCardBackground()
        }
    }

    private func pageLink(_ page: BrowserInternalPage) -> some View {
        Button {
            browser.openInternalPage(page)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: page.iconSystemName)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.title).font(.body.weight(.semibold))
                    Text(page.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cursor(.pointingHand)
        .accessibilityLabel("Open \(page.title)")
        .accessibilityValue(page.url.absoluteString)
    }
}

// MARK: - General

private struct SettingsGeneralSection: View {
    @EnvironmentObject private var updater: AppUpdater
    @ObservedObject var browser: BrowserState
    @ObservedObject var layoutStore: LayoutStore
    @ObservedObject var profileStore: ProfileStore
    @ObservedObject var defaultBrowser: DefaultBrowserController
    let onSelectSection: (BrowserSettingsSection) -> Void

    @State private var resetError: String?

    var body: some View {
        SettingsScrollPage(title: "General", subtitle: "Core browser behavior, appearance, downloads, and storage for the active profile.") {
            if let layoutError = layoutStore.fileError {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Layout configuration issue")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(layoutError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Layout Editor") {
                        onSelectSection(.layout)
                    }
                    .controlSize(.small)
                    Button("Reset Layout") {
                        do {
                            try layoutStore.resetToDefaultLayout()
                            LayoutEditorHistory.shared.clear(for: profileStore.activeProfileID)
                            resetError = nil
                        } catch {
                            resetError = error.localizedDescription
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            }

            if let notice = layoutStore.migrationNotice {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Open Folder") { NSWorkspace.shared.open(layoutStore.directory) }
                        .controlSize(.small)
                    Button("Dismiss") { layoutStore.migrationNotice = nil }
                        .controlSize(.small)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.1)))
            }

            if let resetError {
                Label(resetError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }

            SettingsCard(title: "Default Browser", icon: "globe") {
                SettingsRow(
                    title: defaultBrowser.isDefaultBrowser ? "Aria is your default web browser" : "Aria is not your default web browser",
                    detail: "HTTP and HTTPS links opened from other apps will open in Aria."
                ) {
                    if defaultBrowser.isDefaultBrowser {
                        Label("Default", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("Set as Default") { defaultBrowser.setAsDefaultBrowser() }
                            .buttonStyle(.borderedProminent)
                            .disabled(defaultBrowser.isUpdating)
                    }
                }
            }

            SettingsCard(title: "Software Updates", icon: "arrow.triangle.2.circlepath") {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsRow(title: "Aria", detail: "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")") {
                        Button("Check for Updates…", action: updater.checkForUpdates)
                            .disabled(!updater.canCheck)
                    }
                    Divider().opacity(0.4)
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: updater.setAutomaticallyChecks
                    ))
                }
            }

            SettingsCard(title: "Search & Window Style", icon: "magnifyingglass") {
                VStack(spacing: 12) {
                    SettingsRow(title: "Search Engine", detail: "Used when typing search queries in the address bar.") {
                        Picker("Search Engine", selection: Binding(get: { browser.searchEngine }, set: { browser.setSearchEngine($0) })) {
                            ForEach(BrowserSearchEngine.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }
                    if BrowserBezelStyle.availableCases.count > 1 {
                        Divider().opacity(0.4)
                        SettingsRow(title: "Window Chrome Style", detail: "Choose the window frame material.") {
                            Picker("Window Chrome Style", selection: Binding(get: { browser.bezelStyle }, set: { browser.setBezelStyle($0) })) {
                                ForEach(BrowserBezelStyle.availableCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 160)
                        }
                    }
                }
            }

            SettingsCard(title: "Passwords & Page Controls", icon: "key") {
                let speeds = Set(PageContentSettings.videoSpeeds + [browser.pageContentSettings.defaultVideoSpeed]).sorted()
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Fill saved passwords under sign-in fields", isOn: Binding(
                        get: { browser.pageContentSettings.fillsPasswords },
                        set: { on in browser.updatePageContentSettings { $0.fillsPasswords = on } }
                    ))
                    Toggle("Offer to save or update passwords after signing in", isOn: Binding(
                        get: { browser.pageContentSettings.offersToSavePasswords },
                        set: { on in browser.updatePageContentSettings { $0.offersToSavePasswords = on } }
                    ))
                    Toggle("Suggest strong passwords on sign-up forms", isOn: Binding(
                        get: { browser.pageContentSettings.suggestsStrongPasswords },
                        set: { on in browser.updatePageContentSettings { $0.suggestsStrongPasswords = on } }
                    ))
                    Toggle("Use profile-local passkeys", isOn: Binding(
                        get: { browser.pageContentSettings.passkeysEnabled },
                        set: { on in browser.updatePageContentSettings { $0.passkeysEnabled = on } }
                    ))
                    Divider().opacity(0.4)
                    Toggle("Show video speed control on hover", isOn: Binding(
                        get: { browser.pageContentSettings.showsVideoController },
                        set: { on in browser.updatePageContentSettings { $0.showsVideoController = on } }
                    ))
                    Toggle("Video keyboard shortcuts (S/D speed, R toggle 1×, Z/X skip 10s)", isOn: Binding(
                        get: { browser.pageContentSettings.videoShortcuts },
                        set: { on in browser.updatePageContentSettings { $0.videoShortcuts = on } }
                    ))
                    Toggle("Show Picture in Picture button on video control", isOn: Binding(
                        get: { browser.pageContentSettings.showsPictureInPicture },
                        set: { on in browser.updatePageContentSettings { $0.showsPictureInPicture = on } }
                    ))
                    SettingsRow(title: "Starting video speed", detail: "Applied automatically when videos start playing.") {
                        Picker("Starting video speed", selection: Binding(
                            get: { browser.pageContentSettings.defaultVideoSpeed },
                            set: { speed in browser.updatePageContentSettings { $0.defaultVideoSpeed = speed } }
                        )) {
                            ForEach(speeds, id: \.self) { speed in
                                Text(speed.formatted(.number.precision(.fractionLength(0...2))) + "×").tag(speed)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 100)
                    }
                    Toggle("Remember last video speed as starting speed", isOn: Binding(
                        get: { browser.pageContentSettings.remembersVideoSpeed },
                        set: { on in browser.updatePageContentSettings { $0.remembersVideoSpeed = on } }
                    ))
                    Divider().opacity(0.4)
                    HStack(spacing: 10) {
                        Button("Saved Passwords…") { browser.openInternalPage(.passwords) }
                        Button("Customize Page Overlays…") { onSelectSection(.layout) }
                    }
                }
            }

            SettingsCard(title: "Downloads", icon: "arrow.down.circle") {
                SettingsRow(title: "Downloads Folder", detail: browser.downloadsDirectoryDisplayPath, monospaced: true) {
                    Button("Copy Path") { browser.copyDownloadsDirectoryPath() }
                    Button("Reveal") { browser.openDownloadsFolder() }
                }
            }

            SettingsCard(title: "Profile Data & Storage", icon: "internaldrive") {
                VStack(spacing: 12) {
                    SettingsRow(title: "Profile Directory (\(profileStore.activeProfile.name))", detail: layoutStore.directory.path, monospaced: true) {
                        Button("Open Folder") { NSWorkspace.shared.open(layoutStore.directory) }
                    }
                    Divider().opacity(0.4)
                    SettingsRow(
                        title: "SQLite Database",
                        detail: browser.databasePath.isEmpty ? "Loading…" : "\(browser.databaseTables.count) tables • \(browser.databasePath)",
                        monospaced: true
                    ) {
                        Button("Reveal Database") { browser.openDatabaseFolder() }
                            .disabled(browser.databasePath.isEmpty)
                    }
                }
            }
        }
    }
}

// MARK: - Component and page creation

struct ComponentFileMenu: View {
    let store: LayoutStore
    let source: URL
    @State private var confirmingReset = false
    @State private var confirmingRemoval = false
    @State private var fileError: String?

    var body: some View {
        Menu("Source File") {
            Button("Edit Source…") { NSWorkspace.shared.open(source) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
            Divider()
            if AddonCatalogStore.shared.catalog?.file(named: source.lastPathComponent) != nil {
                Button("Replace with Catalog Version…") { confirmingReset = true }
            }
            Button("Move File to Trash…", role: .destructive) { confirmingRemoval = true }
        }
        .fixedSize()
        .accessibilityLabel("Source file for \(source.deletingPathExtension().lastPathComponent)")
        .alert("Replace \(source.lastPathComponent) with the catalog version?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Replace", role: .destructive) {
                let name = source.lastPathComponent
                guard let entry = AddonCatalogStore.shared.catalog?.file(named: name) else { return }
                Task {
                    let failures = await AddonCatalogStore.shared.install([entry], into: store.addonsURL, replacingExisting: true)
                    fileError = failures[name]
                    store.reloadComponents()
                }
            }
        } message: { Text("This replaces your edits in this profile.") }
        .alert("Move \(source.lastPathComponent) to the Trash?", isPresented: $confirmingRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                do { try store.removeComponentFile(named: source.lastPathComponent) }
                catch { fileError = error.localizedDescription }
            }
        }
        .alert("File operation failed", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("OK") {}
        } message: { Text(fileError ?? "") }
    }
}

// MARK: - Keybinds

private struct SettingsKeybindsSection: View {
    @ObservedObject var keybindStore: KeybindStore
    @ObservedObject var layoutStore: LayoutStore

    var body: some View {
        SettingsScrollPage(title: "Keybinds", subtitle: "Browser shortcuts and the shortcuts your components use, grouped by what they do.") {
            KeybindsEditorContent(store: keybindStore, componentShortcuts: keybindStore.componentBindings(in: layoutStore.activeDefinitions),
                                  document: layoutStore.document)
        }
    }
}

// MARK: - Profiles

private struct SettingsProfilesSection: View {
    @ObservedObject var profileStore: ProfileStore
    @ObservedObject var layoutStore: LayoutStore

    @State private var isCreatingProfile = false
    @State private var editingProfile: BrowserProfile?
    @State private var deletingProfile: BrowserProfile?
    @State private var actionError: String?
    @State private var isDeleting = false
    @State private var isConfirmingResetManifest = false
    @State private var pendingDownloadSwitchAction: (() -> Void)?

    private func performProfileSwitchAction(_ action: @escaping () -> Void) {
        if BrowserWindowCoordinator.shared.hasActiveDownloads(in: profileStore.activeProfileID) {
            pendingDownloadSwitchAction = action
        } else {
            action()
        }
    }

    var body: some View {
        SettingsScrollPage(
            title: "Profiles",
            subtitle: "Separate work, personal, and testing environments. Each profile keeps its own cookies, history, bookmarks, passwords, layout, components, and keybinds."
        ) {
            Button("New Profile", systemImage: "plus") { isCreatingProfile = true }
                .buttonStyle(.borderedProminent)
                .disabled(profileStore.isManifestReadOnly || isDeleting)
        } content: {
            if let manifestError = profileStore.manifestError {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(manifestError)
                            .font(.system(size: 12, weight: .medium))
                    }
                    if profileStore.isManifestReadOnly {
                        HStack(spacing: 8) {
                            Button("Open Data Folder") {
                                NSWorkspace.shared.open(profileStore.rootDirectory)
                            }
                            .controlSize(.small)
                            Button("Reset Manifest to Default", role: .destructive) {
                                isConfirmingResetManifest = true
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
            }

            if let actionError {
                Label(actionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            SettingsCard(title: "Your Profiles (\(profileStore.profiles.count))", icon: "person.2") {
                VStack(spacing: 10) {
                    ForEach(profileStore.profiles) { profile in
                        profileRow(profile)
                    }
                }
            }
        }
        .sheet(isPresented: $isCreatingProfile) {
            ProfileEditorSheet(
                mode: .create,
                initialName: "",
                initialIcon: BrowserProfile.presetIcons[profileStore.profiles.count % BrowserProfile.presetIcons.count],
                initialAccentHex: BrowserProfile.presetAccentHexes[profileStore.profiles.count % BrowserProfile.presetAccentHexes.count],
                onSave: { name, icon, accentHex, copyCurrent in
                    isCreatingProfile = false
                    performProfileSwitchAction {
                        do {
                            try profileStore.createProfile(
                                name: name,
                                icon: icon,
                                accentHex: accentHex,
                                copyConfigurationFrom: copyCurrent ? profileStore.activeProfile : nil,
                                switchToNew: true
                            )
                            actionError = nil
                        } catch {
                            actionError = error.localizedDescription
                        }
                    }
                },
                onCancel: {
                    isCreatingProfile = false
                }
            )
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditorSheet(
                mode: .edit,
                initialName: profile.name,
                initialIcon: profile.icon,
                initialAccentHex: profile.accentHex,
                onSave: { name, icon, accentHex, _ in
                    profileStore.updateProfile(id: profile.id, name: name, icon: icon, accentHex: accentHex)
                    editingProfile = nil
                },
                onCancel: {
                    editingProfile = nil
                }
            )
        }
        .alert("Delete Profile?", isPresented: Binding(
            get: { deletingProfile != nil },
            set: { if !$0 { deletingProfile = nil } }
        )) {
            Button("Cancel", role: .cancel) { deletingProfile = nil }
            Button("Delete Profile", role: .destructive) {
                guard let target = deletingProfile else { return }
                deletingProfile = nil
                isDeleting = true
                Task { @MainActor in
                    defer { isDeleting = false }
                    do {
                        try await profileStore.deleteProfile(id: target.id)
                        actionError = nil
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("Deleting “\(deletingProfile?.name ?? "")” permanently removes its cookies, site data, history, bookmarks, saved passwords, layout, and add-ons.")
        }
        .alert("Active Downloads in Progress", isPresented: Binding(
            get: { pendingDownloadSwitchAction != nil },
            set: { if !$0 { pendingDownloadSwitchAction = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingDownloadSwitchAction = nil }
            Button("Switch Anyway", role: .destructive) {
                let action = pendingDownloadSwitchAction
                pendingDownloadSwitchAction = nil
                action?()
            }
        } message: {
            Text("Switching profiles will cancel in-progress downloads in the current profile.")
        }
        .alert("Reset Profiles Manifest?", isPresented: $isConfirmingResetManifest) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Manifest", role: .destructive) {
                do {
                    try profileStore.resetCorruptManifest()
                    actionError = nil
                } catch {
                    actionError = error.localizedDescription
                }
            }
        } message: {
            Text("This archives the unreadable profiles.json file and creates a clean manifest containing the Default profile. Existing profile folders on disk are not deleted.")
        }
    }

    private func profileRow(_ profile: BrowserProfile) -> some View {
        let isActive = profile.id == profileStore.activeProfileID
        let tint = Color(nsColor: NSColor(hexString: profile.accentHex) ?? .controlAccentColor)

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: profile.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(profile.name)
                        .font(.system(size: 13.5, weight: .semibold))
                    if isActive {
                        SettingsPill(label: "Active", tint: .green)
                    }
                    if profile.isDefault {
                        SettingsPill(label: "Default", tint: .secondary)
                    }
                }
                Text(profileStore.directory(for: profile).path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if !isActive {
                    Button("Switch") {
                        performProfileSwitchAction {
                            profileStore.switchProfile(to: profile.id)
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(isDeleting)
                }

                Button("Edit") {
                    editingProfile = profile
                }
                .controlSize(.small)
                .disabled(profileStore.isManifestReadOnly || isDeleting)

                Button("Duplicate") {
                    performProfileSwitchAction {
                        do {
                            try profileStore.createProfile(
                                name: "\(profile.name) Copy",
                                icon: profile.icon,
                                accentHex: profile.accentHex,
                                copyConfigurationFrom: profile,
                                switchToNew: true
                            )
                            actionError = nil
                        } catch {
                            actionError = error.localizedDescription
                        }
                    }
                }
                .controlSize(.small)
                .disabled(profileStore.isManifestReadOnly || isDeleting)

                Button {
                    NSWorkspace.shared.open(profileStore.directory(for: profile))
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .help("Open Profile Folder")

                if !profile.isDefault {
                    Button(role: .destructive) {
                        deletingProfile = profile
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("Delete Profile")
                    .disabled(profileStore.isManifestReadOnly || isDeleting)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isActive ? tint.opacity(0.08) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isActive ? tint.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct ProfileEditorSheet: View {
    enum Mode { case create, edit }

    let mode: Mode
    let onSave: (_ name: String, _ icon: String, _ accentHex: String, _ copyCurrent: Bool) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var icon: String
    @State private var accentHex: String
    @State private var copyCurrent = false

    init(
        mode: Mode,
        initialName: String,
        initialIcon: String,
        initialAccentHex: String,
        onSave: @escaping (_ name: String, _ icon: String, _ accentHex: String, _ copyCurrent: Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.mode = mode
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: initialName)
        _icon = State(initialValue: initialIcon)
        _accentHex = State(initialValue: initialAccentHex)
    }

    private var accentColor: Color {
        Color(nsColor: NSColor(hexString: accentHex) ?? .controlAccentColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accentColor.opacity(0.18))
                        .frame(width: 44, height: 44)
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode == .create ? "New Profile" : "Edit Profile")
                        .font(.headline)
                    Text(mode == .create
                         ? "A new profile asks which features and layout it should have the first time you open it."
                         : "Update this profile’s display name, icon, and accent color.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Profile Name (e.g. Work, Testing)", text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 8) {
                Text("Icon")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(BrowserProfile.presetIcons, id: \.self) { symbol in
                        Button {
                            icon = symbol
                        } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 34, height: 32)
                                .foregroundStyle(icon == symbol ? Color.white : Color.primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(icon == symbol ? accentColor : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Accent Color")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(BrowserProfile.presetAccentHexes, id: \.self) { hex in
                        let swatch = Color(nsColor: NSColor(hexString: hex) ?? .controlAccentColor)
                        Button {
                            accentHex = hex
                        } label: {
                            Circle()
                                .fill(swatch)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: accentHex == hex ? 2.5 : 0)
                                        .padding(2)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(accentHex == hex ? 0.5 : 0.15), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if mode == .create {
                Toggle("Copy current profile’s layout, add-ons, and keybinds", isOn: $copyCurrent)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(mode == .create ? "Create Profile" : "Save Changes") {
                    onSave(name, icon, accentHex, copyCurrent)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}

// MARK: - Shared UI Helpers

/// A title and detail on the left, controls on the right.
struct SettingsRow<Controls: View>: View {
    let title: String
    let detail: String
    var monospaced = false
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if monospaced {
                    Text(detail).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                } else {
                    Text(detail).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) { controls }
        }
    }
}

/// A scrolling settings section with a title, a subtitle and optional buttons beside them.
struct SettingsScrollPage<Accessory: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    init(title: String, subtitle: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
        self.content = content()
    }

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) where Accessory == EmptyView {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 24, weight: .bold))
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    accessory
                }
                content
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
        }
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCardBackground()
    }
}

extension View {
    func settingsCardBackground() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return background(shape.fill(Color(nsColor: .controlBackgroundColor).opacity(0.7)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct SettingsPill: View {
    let label: String
    let tint: Color

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.13)))
    }
}
