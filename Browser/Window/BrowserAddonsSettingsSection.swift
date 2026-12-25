import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// Settings -> Add-ons (`browser://settings/addons`).
/// Unified management view for service add-ons (`defineAddon`), UI components (`defineComponent`),
/// contract providers, Safe Mode, and kernel logs.
struct SettingsAddonsSection: View {
    @ObservedObject var layoutStore: LayoutStore
    @ObservedObject var addonRuntime: AddonRuntime

    @ObservedObject private var catalog = AddonCatalogStore.shared
    @ObservedObject private var profileStore = ProfileStore.shared

    @State private var actionError: String?
    @State private var showLogs = false
    @State private var showsSetup = false
    @State private var replacingFeature: AddonCatalog.Feature?
    @State private var removingFeature: AddonCatalog.Feature?

    var body: some View {
        SettingsScrollPage(
            title: "Add-ons",
            subtitle: "Features are downloaded from Aria’s add-on catalog into your profile’s Addons folder, next to any add-ons you write. Aria never updates or overwrites your add-on files automatically."
        ) {
            HStack(spacing: 8) {
                Menu("Setups") {
                    Button("Export Setup…") { shareSetup() }
                    Button("Import into New Profile…") { openSetup() }
                }.fixedSize()
                Button {
                    NSWorkspace.shared.open(layoutStore.addonsURL)
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
                .controlSize(.regular)

                Button {
                    layoutStore.reloadComponents()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .controlSize(.regular)

            }
        } content: {
            if let actionError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(actionError)
                        .font(.system(size: 12))
                    Spacer()
                    Button("Dismiss") { self.actionError = nil }
                        .buttonStyle(.borderless)
                }
                .padding(12)
                .settingsCardBackground()
            }

            ForEach(layoutStore.pendingApprovals) { review in
                VStack(alignment: .leading, spacing: 8) {
                    Text("Review \(review.package.title) · \(review.package.version)").font(.headline)
                    Text("Local code can read browser data and run its declared scripts. Review all files before trusting this version.")
                    ForEach(review.files, id: \.self) { file in
                        Button(file) { NSWorkspace.shared.open(layoutStore.addonsURL.appendingPathComponent(file)) }
                    }
                    Text(review.digest).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Trust This Version") { layoutStore.approve(review) }
                        .disabled(addonRuntime.safeMode)
                }.padding(12).settingsCardBackground()
            }
            featuresCard
            safeModeCard
            contractsCard
            serviceAddonsCard
            uiComponentsCard
            logsCard
        }
    }

    // MARK: - Features

    private func shareSetup() {
        do {
            let bytes = try SharedSetup.export(from: layoutStore)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Aria Setup.json"
            panel.message = "The layout includes custom labels, links and field values. Review them before sending this file to someone."
            if panel.runModal() == .OK, let url = panel.url {
                try bytes.write(to: url, options: .atomic)
                actionError = nil
            }
        } catch { actionError = error.localizedDescription }
    }

    private func openSetup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let setup = try SharedSetup.read(try handle.read(upToCount: SharedSetup.limit + 1) ?? Data())
            let files = try setup.validate()
            let review = NSAlert()
            review.messageText = "Install this setup in a new profile?"
            let packages = setup.packages.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            let grants = Set(files.flatMap(\.permissions)).sorted().joined(separator: ", ")
            let providers = setup.providers.sorted { $0.key < $1.key }.map { "\($0.key) → \($0.value)" }.joined(separator: ", ")
            review.informativeText = [
                "Aria will switch to the new profile. Only continue if you trust the layout, links, commands and selected packages.",
                "\(setup.style) · \(setup.layout.allNodes.count) elements", packages,
                providers.isEmpty ? "" : providers,
                grants.isEmpty ? "" : "Service permissions include " + grants,
                "UI packages can use their declared browser data, shortcuts and website scripts."
            ].filter { !$0.isEmpty }.joined(separator: "\n\n")
            review.addButton(withTitle: "Cancel")
            review.addButton(withTitle: "Install and Switch")
            guard review.runModal() == .alertSecondButtonReturn else { return }
            let cache = layoutStore.addonsURL
            Task {
                do {
                    _ = try await setup.install(name: url.deletingPathExtension().lastPathComponent, cache: cache, activate: true)
                    actionError = nil
                } catch { actionError = error.localizedDescription }
            }
        } catch { actionError = error.localizedDescription }
    }

    private var featuresCard: some View {
        SettingsCard(title: "Features", icon: "square.grid.2x2") {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(catalogStatusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let error = catalog.lastError {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button {
                    Task { await catalog.refresh() }
                } label: {
                    if catalog.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(catalog.isRefreshing)
                Button("Features & Layout…") { showsSetup = true }
                    .disabled(catalog.catalog == nil || layoutStore.styles.isEmpty)
            }

            if let inventory = catalog.catalog {
                Divider().opacity(0.45)
                ForEach(inventory.systems) { system in
                    featureGroup(system.title, icon: system.icon, features: inventory.features.filter { $0.system == system.id })
                }
                featureGroup("Browser components", icon: "shippingbox", features: inventory.features.filter { $0.system == nil })
                Text("Installing a feature adds its add-ons. To place its controls, choose Features & Layout… or drag them in from Settings → Layout.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
        .task { await catalog.refreshIfStale() }
        .task(id: layoutStore.sourcesRevision) { catalog.rescan(layoutStore.addonsURL) }
        .sheet(isPresented: $showsSetup) {
            BrowserOnboardingView(
                profile: profileStore.activeProfile,
                isSwitchingExisting: true,
                catalog: catalog.catalog,
                styles: layoutStore.styles,
                initialFeatures: Set(layoutStore.currentFeatures),
                initialStyleID: layoutStore.currentStyleID,
                onApply: { choice in
                    try await layoutStore.applyFeatureSetup(features: choice.features, styleID: choice.styleID, providers: choice.providers)
                    showsSetup = false
                },
                onStartBlank: {},
                onDismiss: { showsSetup = false }
            )
            .frame(minWidth: 720, idealWidth: 780, minHeight: 560, idealHeight: 620)
        }
        .confirmationDialog(
            "Replace your edited files?",
            isPresented: Binding(get: { replacingFeature != nil }, set: { if !$0 { replacingFeature = nil } }),
            presenting: replacingFeature
        ) { feature in
            Button("Replace with Catalog Version", role: .destructive) {
                let files = catalogFiles(of: feature).filter {
                    [AddonCatalogFileStatus.customized, .updateAvailable].contains(catalog.status(of: $0, state: addonRuntime.stateFile))
                }
                install(files, replacing: true, feature: feature)
            }
        } message: { feature in
            Text("Your changes to \(feature.title)’s add-on files will be lost. Edited files are not backed up.")
        }
        .confirmationDialog(
            "Remove this feature?",
            isPresented: Binding(get: { removingFeature != nil }, set: { if !$0 { removingFeature = nil } }),
            presenting: removingFeature
        ) { feature in
            Button("Move Files to Trash", role: .destructive) { remove(feature) }
        } message: { feature in
            Text("\(feature.title)’s add-on files move to the Trash. Controls placed in your layout stay until you remove them in Settings → Layout.")
        }
    }

    private func featureGroup(_ title: String, icon: String, features: [AddonCatalog.Feature]) -> some View {
        DisclosureGroup {
            ForEach(features) { feature in
                Divider().opacity(0.45)
                featureRow(feature).padding(.vertical, 5)
            }
        } label: {
            HStack {
                Label(title, systemImage: icon).fontWeight(.medium)
                Spacer()
                let enabled = features.filter { layoutStore.currentFeatures.contains($0.id) }.count
                Text("\(enabled) of \(features.count) enabled").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var catalogStatusText: String {
        guard catalog.catalog != nil else { return "The add-on catalog isn’t available." }
        if catalog.isLive, let checked = catalog.lastChecked {
            return "Catalog checked \(checked.formatted(.relative(presentation: .named)))."
        }
        return "Showing the catalog included with Aria \(AddonCatalogStore.appVersion)."
    }

    private func catalogFiles(of feature: AddonCatalog.Feature) -> [AddonCatalog.File] {
        feature.files.compactMap { catalog.catalog?.file(named: $0) }
    }

    private func featureRow(_ feature: AddonCatalog.Feature) -> some View {
        let dependencies = catalog.files(for: [feature.id])
        let permissions = Set(dependencies.flatMap(\.permissions)).sorted()
        let statuses = dependencies.map { catalog.status(of: $0, state: addonRuntime.stateFile) }
        let summary = featureSummary(statuses)
        let busy = feature.files.contains(where: catalog.installing.contains)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: feature.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(summary.tint)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(summary.tint.opacity(0.12)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(feature.title)
                        .font(.system(size: 13, weight: .semibold))
                    SettingsPill(label: summary.label, tint: summary.tint)
                }
                Text(feature.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                FeatureUsage(feature: feature, selection: Set(layoutStore.currentFeatures))
                if !permissions.isEmpty {
                    Text("Requires " + permissions.joined(separator: ", ")).font(.caption).foregroundStyle(.orange)
                }
                Text(feature.files.joined(separator: " · "))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                HStack(spacing: 6) {
                    if !statuses.contains(.notInstalled), let selected = addonRuntime.stateFile.selectedFeatures,
                       !selected.contains(feature.id) {
                        Button("Enable") {
                            addonRuntime.updateState { $0.selectedFeatures = catalog.packageIDs(for: selected + [feature.id]) }
                            layoutStore.reloadComponents(force: true)
                        }
                    } else if statuses.contains(.notInstalled) {
                        Button("Install") {
                            let wanted = catalog.files(for: [feature.id]).filter {
                                catalog.status(of: $0, state: addonRuntime.stateFile) == .notInstalled
                            }
                            install(wanted, replacing: false, feature: feature)
                        }
                    } else if statuses.contains(.updateAvailable) && !statuses.contains(.customized) {
                        Button("Update") {
                            let wanted = dependencies.filter {
                                catalog.status(of: $0, state: addonRuntime.stateFile) == .updateAvailable
                            }
                            install(wanted, replacing: true, feature: feature)
                        }
                    }
                    if feature.files.contains(where: { catalog.localHashes[$0] != nil }) {
                        Menu {
                            if statuses.contains(.customized) || statuses.contains(.updateAvailable) {
                                Button("Replace with Catalog Version…") { replacingFeature = feature }
                            }
                            Button("Remove…", role: .destructive) { removingFeature = feature }
                                .disabled(catalog.catalog?.requiredFeatureIDs(for: layoutStore.currentStyleID).contains(feature.id) == true)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func featureSummary(_ statuses: [AddonCatalogFileStatus]) -> (label: String, tint: Color) {
        for status in statuses {
            if case .incompatible(let version) = status { return ("Needs Aria \(version)", .orange) }
        }
        if statuses.allSatisfy({ $0 == .installed }) { return ("Installed", .green) }
        if statuses.allSatisfy({ $0 == .notInstalled }) { return ("Not installed", .secondary) }
        if statuses.contains(.notInstalled) { return ("Partly installed", .orange) }
        if statuses.contains(.customized) { return ("Customized", .purple) }
        return ("Update available", .blue)
    }

    private func install(_ files: [AddonCatalog.File], replacing: Bool, feature: AddonCatalog.Feature) {
        guard !files.isEmpty else { return }
        // The profile may switch while downloading; only record the result on the one it was for.
        let directory = layoutStore.directory
        let addonsURL = layoutStore.addonsURL
        let current = layoutStore.currentFeatures
        Task {
            let failures = await catalog.install(files, into: addonsURL, replacingExisting: replacing)
            guard layoutStore.directory == directory else { return }
            if failures.isEmpty {
                addonRuntime.updateState { state in
                    var selected = state.selectedFeatures ?? current
                    if !selected.contains(feature.id) { selected.append(feature.id) }
                    state.selectedFeatures = catalog.packageIDs(for: selected)
                }
                actionError = nil
            } else {
                actionError = failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            }
            layoutStore.reloadComponents(force: true)
        }
    }

    /// Trashes the feature's files that no other installed feature uses.
    private func remove(_ feature: AddonCatalog.Feature) {
        let others = (catalog.catalog?.features ?? []).filter { $0.id != feature.id && layoutStore.currentFeatures.contains($0.id) }
        let stillNeeded = Set(catalog.files(for: others.map(\.id)).map(\.name))
        let current = layoutStore.currentFeatures
        guard stillNeeded.isDisjoint(with: feature.files) else {
            actionError = "Disable features that depend on " + feature.title + " before removing it."
            return
        }
        var removed: [String] = []
        performFileAction {
            for file in feature.files where !stillNeeded.contains(file) {
                try layoutStore.removeComponentFile(named: file)
                removed.append(file)
            }
        }
        // Record only what actually went to the Trash.
        addonRuntime.updateState { state in
            if removed.count == feature.files.filter({ !stillNeeded.contains($0) }).count {
                state.selectedFeatures = (state.selectedFeatures ?? current).filter { $0 != feature.id }
            }
            for file in removed { state.catalogInstalls[file] = nil }
        }
        catalog.rescan(layoutStore.addonsURL)
    }

    // MARK: - Safe Mode

    private var safeModeCard: some View {
        SettingsCard(title: "Safe Mode & Updates", icon: "shield.lefthalf.filled") {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Safe Mode")
                            .font(.system(size: 13, weight: .semibold))
                        if addonRuntime.safeMode {
                            SettingsPill(label: "Active", tint: .orange)
                        }
                    }
                    Text("Turns off service and UI add-ons without changing any files in your Addons folder, so Aria’s native versions of storage, history, bookmarks and the rest run instead. Useful if an edited add-on breaks startup.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { addonRuntime.safeMode },
                    set: { addonRuntime.setSafeMode($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            Divider().opacity(0.5)

            HStack(spacing: 10) {
                Image(systemName: "lock.doc")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("Automatic add-on updates are disabled. Files in \(displayPath(layoutStore.addonsURL)) stay yours unless you explicitly update, replace or reset one.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Active Contracts

    private var contractsCard: some View {
        let allContracts = Set(addonRuntime.activeProviders.keys).union(addonRuntime.providersByContract.keys).sorted()

        return SettingsCard(title: "Service Contracts", icon: "point.3.connected.trianglepath.dotted") {
            VStack(spacing: 0) {
                if let issue = addonRuntime.providerError {
                    Text(issue).foregroundStyle(.orange).font(.caption)
                }
                ForEach(Array(allContracts.enumerated()), id: \.element) { idx, contract in
                    if idx > 0 { Divider().opacity(0.45).padding(.vertical, 8) }
                    contractRow(contract)
                }
            }
        }
    }

    private func contractRow(_ contract: String) -> some View {
        let active = addonRuntime.activeProviders[contract]
        let candidates = addonRuntime.providersByContract[contract] ?? []
        let version = addonRuntime.publicContract(contract)?.version ??
            addonRuntime.records.first { $0.manifest.name == active }?.manifest.provides[contract]
        return HStack(spacing: 12) {
            Text(contract + (version.map { "@" + $0 } ?? ""))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .frame(width: 150, alignment: .leading)

            if let active {
                SettingsPill(label: active == ServiceContract.native ? "Aria" : active, tint: .green)
            } else {
                SettingsPill(label: "Unavailable", tint: .secondary)
            }

            Spacer()

            if !candidates.isEmpty && (active == nil || candidates.count > 1) && !addonRuntime.safeMode {
                Picker("Provider", selection: Binding(
                    get: { active ?? "" },
                    set: { addonRuntime.setPreferredProvider($0, forContract: contract) }
                )) {
                    if active == nil { Text("Choose…").tag("") }
                    ForEach(candidates, id: \.self) { name in
                        Text(name == ServiceContract.native ? "Aria" : name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(width: 160)
            }
        }
    }

    // MARK: - Service Add-ons

    private var serviceAddonsCard: some View {
        SettingsCard(title: "Service Add-ons (\(addonRuntime.records.count))", icon: "cpu") {
            if addonRuntime.records.isEmpty {
                Text("No service add-ons loaded. Drop a JS file calling defineAddon(...) into Addons/, or install features from the catalog above.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(addonRuntime.records.enumerated()), id: \.element.id) { idx, record in
                        if idx > 0 { Divider().opacity(0.45).padding(.vertical, 10) }
                        serviceAddonRow(record)
                    }
                }
            }
        }
    }

    private func serviceAddonRow(_ record: AddonRecord) -> some View {
        let m = record.manifest
        let isEnabled = !addonRuntime.stateFile.disabledAddons.contains(m.name)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: m.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(statusColor(record.status))
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(statusColor(record.status).opacity(0.12)))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(m.title)
                            .font(.system(size: 13, weight: .semibold))
                        Text("v\(m.version)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        SettingsPill(label: record.status.label, tint: statusColor(record.status))
                    }

                    Text(m.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let detail = record.status.detail {
                        Text(detail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(record.status == .disabled ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if !addonRuntime.safeMode {
                        Toggle("", isOn: Binding(
                            get: { isEnabled },
                            set: { addonRuntime.setAddonEnabled(m.name, enabled: $0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    addonFileMenu(fileName: m.fileName, sourceURL: m.sourceURL)
                }
            }

            // Contract & permission metadata chips.
            HStack(spacing: 6) {
                ForEach(m.provides.keys.sorted(), id: \.self) { contract in
                    let ver = m.provides[contract] ?? ""
                    SettingsPill(label: "provides \(contract)@\(ver)", tint: .blue)
                }
                ForEach(m.requires.keys.sorted(), id: \.self) { req in
                    let range = m.requires[req] ?? ""
                    SettingsPill(label: "requires \(req) \(range)", tint: .purple)
                }
                ForEach(m.permissions, id: \.self) { perm in
                    SettingsPill(label: perm.description, tint: .secondary)
                }
                ForEach(m.anchors) { anchor in
                    SettingsPill(label: "anchor:\(anchor.id)", tint: .teal)
                }
            }
            .padding(.leading, 34)
        }
    }

    // MARK: - UI Components

    private var uiComponentsCard: some View {
        let components = layoutStore.userComponents.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return SettingsCard(title: "UI Components & Pages (\(components.count))", icon: "square.on.square") {
            if !layoutStore.componentErrors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(layoutStore.componentErrors.sorted(by: { $0.key < $1.key }), id: \.key) { file, err in
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Text("\(file): \(err)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Open") {
                                NSWorkspace.shared.open(layoutStore.addonsURL.appendingPathComponent(file))
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11.5))
                        }
                    }
                }
                .padding(.bottom, 6)
                Divider().opacity(0.45)
            }

            if components.isEmpty {
                Text("No UI components found in Addons/.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(components.enumerated()), id: \.element.id) { idx, comp in
                        if idx > 0 { Divider().opacity(0.45).padding(.vertical, 8) }
                        HStack(spacing: 10) {
                            Image(systemName: comp.icon)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(comp.title).font(.system(size: 12.5, weight: .semibold))
                                    SettingsPill(label: opensAsLabel(comp), tint: .secondary)
                                }
                                Text(comp.summary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let source = comp.source {
                                let fileName = source.lastPathComponent
                                addonFileMenu(fileName: fileName, sourceURL: source)
                            } else if comp.isNative {
                                SettingsPill(label: "Built in", tint: .secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Kernel Logs

    private var logsCard: some View {
        SettingsCard(title: "Runtime Log (\(addonRuntime.logs.count))", icon: "terminal") {
            HStack {
                Text("Recent add-on startup messages, dependency diagnostics, and errors.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if !addonRuntime.logs.isEmpty {
                    Button("Clear") { addonRuntime.clearLogs() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))
                }
                Button(showLogs ? "Hide" : "Show") { showLogs.toggle() }
                    .controlSize(.small)
            }

            if showLogs {
                Divider().opacity(0.45)
                if addonRuntime.logs.isEmpty {
                    Text("No log entries yet.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(addonRuntime.logs.suffix(40).reversed()) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.addonName)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(entry.level == "error" ? .red : (entry.level == "warn" ? .orange : .secondary))
                                    .frame(width: 88, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func addonFileMenu(fileName: String, sourceURL: URL?) -> some View {
        Menu {
            if let sourceURL {
                Button("Edit \(fileName)") { NSWorkspace.shared.open(sourceURL) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([sourceURL]) }
            }
            if let entry = catalog.catalog?.file(named: fileName) {
                Divider()
                Button("Replace with Catalog Version") {
                    Task {
                        let failures = await catalog.install([entry], into: layoutStore.addonsURL, replacingExisting: true)
                        actionError = failures[fileName]
                        layoutStore.reloadComponents()
                    }
                }
            }
            Divider()
            Button("Move to Trash", role: .destructive) {
                performFileAction { try layoutStore.removeComponentFile(named: fileName) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func performFileAction(_ block: () throws -> Void) {
        do {
            actionError = nil
            try block()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func statusColor(_ status: AddonStatus) -> Color {
        switch status {
        case .active: .green
        case .disabled: .secondary
        case .standby: .blue
        case .missingDependency, .error: .orange
        }
    }

    private func opensAsLabel(_ comp: ComponentDefinition) -> String {
        if comp.provider != nil { return "list provider" }
        switch comp.opensAs {
        case .placed: return "component"
        case .overlay: return "overlay"
        case .page: return "browser://\(comp.pageRoute)"
        case .nowhere: return "behavior"
        }
    }

    private func displayPath(_ url: URL) -> String {
        let path = url.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
