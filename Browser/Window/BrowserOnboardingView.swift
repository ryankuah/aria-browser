import SwiftUI

struct FeatureSetupChoice: Equatable, Sendable {
    var features: [String]
    var styleID: String
    var providers: [String: String]
    var openEditor: Bool
}

/// Downloads are per system. The profile's live components and window change only on Apply.
struct BrowserOnboardingView: View {
    let profile: BrowserProfile
    let isSwitchingExisting: Bool
    let catalog: AddonCatalog?
    let styles: [LayoutStyle]
    let onApply: (FeatureSetupChoice) async throws -> Void
    let onStartBlank: () -> Void
    let onDismiss: (() -> Void)?

    @State private var draft: SetupSelection
    @State private var detail: AddonCatalog.System?
    @State private var choosingStart: Bool
    @State private var selectedStyleID: String
    @State private var savedDrafts: [String: SetupSelection] = [:]
    @State private var busy: String?
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var scrollID: String?
    @State private var available: Set<String> = []

    init(
        profile: BrowserProfile, isSwitchingExisting: Bool, catalog: AddonCatalog?, styles: [LayoutStyle],
        initialFeatures: Set<String>? = nil, initialStyleID: String? = nil,
        onApply: @escaping (FeatureSetupChoice) async throws -> Void,
        onStartBlank: @escaping () -> Void, onDismiss: (() -> Void)?
    ) {
        self.profile = profile
        self.isSwitchingExisting = isSwitchingExisting
        self.catalog = catalog
        self.styles = styles
        self.onApply = onApply
        self.onStartBlank = onStartBlank
        self.onDismiss = onDismiss
        _draft = State(initialValue: SetupSelection(catalog: catalog, initial: initialFeatures ?? [],
                                                    providers: AddonRuntime.shared.stateFile.preferredProviders))
        _selectedStyleID = State(initialValue: initialStyleID ?? LayoutStyle.recovery.id)
        _choosingStart = State(initialValue: !isSwitchingExisting)
    }

    private var accent: Color {
        Color(nsColor: NSColor(hexString: profile.accentHex) ?? .controlAccentColor)
    }

    private var chosenStyle: LayoutStyle? {
        styles.first { $0.id == selectedStyleID }
    }

    private var startingPoints: [LayoutStyle] {
        // A retired catalog shell may still back an existing profile. Its saved
        // layout stays editable, but it isn't offered as a new preset.
        styles.filter { style in
            style.layout.isEmpty || catalog?.file(named: style.layout) != nil ||
                AddonRuntime.shared.stateFile.catalogInstalls[style.layout] == nil
        }
    }

    private var isScratch: Bool { selectedStyleID == LayoutStyle.recovery.id }

    private func startingFeatures(for styleID: String) -> Set<String> {
        savedDrafts[styleID]?.selected ?? catalog?.starterFeatureIDs(for: styleID) ?? []
    }

    private var needsStarter: Bool {
        savedDrafts[selectedStyleID] == nil && !startingFeatures(for: selectedStyleID).isEmpty
    }

    private var selectionSummary: String {
        switch draft.enabled.count {
        case 0: "Basic browsing is included."
        case 1: "1 system selected"
        default: "\(draft.enabled.count) systems selected"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if choosingStart {
                startingPoint
            } else if let detail {
                options(detail)
            } else {
                overview
            }
            if detail == nil || busy != nil || errorMessage != nil || notice != nil {
                Divider()
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .tint(accent)
        .disabled(busy != nil)
        .interactiveDismissDisabled(busy != nil)
        .onAppear {
            AddonCatalogStore.shared.rescan(LayoutStore.shared.addonsURL)
            updateAvailability()
        }
    }

    private var startingPoint: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label(profile.name, systemImage: profile.icon).foregroundStyle(.secondary)
                    Text("Choose a starting point")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 198), spacing: 12)], spacing: 12) {
                        ForEach(startingPoints) { style in
                            styleCard(style)
                        }
                    }
                    if let style = chosenStyle, needsStarter {
                        let starters = startingFeatures(for: style.id)
                        let names = draft.systems.filter { system in
                            draft.members(system).contains { starters.contains($0.id) }
                        }.map(\.title)
                        Text("Includes " + names.formatted(.list(type: .and)) + ". Customize on the next screen.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if isScratch && savedDrafts[selectedStyleID] == nil {
                        Text("No add-ons selected. Choose systems on the next screen.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Continue with your previous choices.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 30).padding(.vertical, 40)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button {
                        savedDrafts[selectedStyleID] = draft
                        errorMessage = nil
                        choosingStart = true
                    } label: {
                        Label(isSwitchingExisting ? "Change Layout" : "Starting Point", systemImage: "chevron.left")
                    }
                    Spacer()
                    Label(profile.name, systemImage: profile.icon).foregroundStyle(.secondary)
                }
                Text("Choose add-ons").font(.system(size: 24, weight: .bold, design: .rounded))
                if draft.systems.isEmpty {
                    Text("The catalog is unavailable. You can add systems later in Settings → Add-ons.")
                } else {
                    if isScratch {
                        Text("Custom layout · Place installed controls in the layout editor.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if let chosenStyle {
                        Text(chosenStyle.title + " · " + chosenStyle.summary)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 10) {
                        ForEach(draft.systems) { system in
                            systemCard(system).id(system.id)
                        }
                    }
                    .scrollTargetLayout()
                }
            }
            .frame(maxWidth: 820)
            .padding(.horizontal, 30)
            .padding(.top, 38)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $scrollID)
    }

    private func systemCard(_ system: AddonCatalog.System) -> some View {
        let enabled = draft.enabled.contains(system.id)
        let count = draft.members(system).filter { draft.selected.contains($0.id) }.count
        let installed = available.contains(system.id)
        return Button {
            if enabled {
                errorMessage = nil
                notice = nil
                detail = system
            } else {
                var next = draft
                next.toggle(system)
                change(to: next, id: system.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: system.icon).font(.system(size: 16, weight: .medium))
                    .foregroundStyle(enabled ? accent : .secondary)
                    .frame(width: 33, height: 33)
                    .background((enabled ? accent : Color.secondary).opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 4) {
                    Text(system.title).font(.system(size: 13, weight: .semibold))
                    Text(system.summary).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if busy == system.id {
                    ProgressView().controlSize(.small)
                } else if enabled {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 4) {
                            Text("Options")
                            Image(systemName: "chevron.right").font(.caption2.bold())
                        }.foregroundStyle(accent)
                        Text("\(count) on").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(installed ? "Enable" : "Install").foregroundStyle(accent)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(accent.opacity(0.1), in: Capsule())
                }
            }
            .font(.callout.weight(.medium))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 67, alignment: .leading)
            .background(cardBackground(selected: enabled))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(enabled ? "Open options" : installed ? "Enable this system" : "Install this system")
    }

    private func options(_ system: AddonCatalog.System) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button { back() } label: { Label("All Systems", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if draft.enabled.contains(system.id) {
                    Button("Turn Off System") {
                        var next = draft
                        next.toggle(system)
                        change(to: next, id: system.id)
                        back()
                    }
                }
            }
            .padding(.top, 36).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(system.title, systemImage: system.icon).font(.title2.bold())
                    let members = draft.members(system)
                    VStack(spacing: 0) {
                        ForEach(members) { feature in
                            if feature.id != members.first?.id { Divider() }
                            optionRow(feature, system: system)
                        }
                    }
                    .padding(.horizontal, 16)
                    .background(cardBackground(selected: false))
                }
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: 700)
        .padding(.horizontal, 30)
    }

    private func optionRow(_ feature: AddonCatalog.Feature, system: AddonCatalog.System) -> some View {
        let on = draft.selected.contains(feature.id)
        let dependencies = draft.features.filter { $0.system != nil && feature.dependencies.contains($0.id) }
        let nested = dependencies.contains { $0.system == system.id }
        let dependents = draft.dependents(of: [feature.id])
        let affected = draft.features.filter { dependents.contains($0.id) && $0.system != system.id }.map(\.title)
        let added = dependencies.filter { $0.system != system.id && !draft.selected.contains($0.id) }.map(\.title)
        return Toggle(isOn: Binding(get: { on }, set: { _ in
            var next = draft
            next.toggle(feature)
            change(to: next, id: feature.id)
        })) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: feature.icon).frame(width: 20).foregroundStyle(on ? accent : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(feature.title).fontWeight(.medium)
                    Text(feature.summary).foregroundStyle(.secondary).font(.callout)
                    FeatureUsage(feature: feature, selection: draft.selected)
                    if !on && !added.isEmpty {
                        Text("Also turns on " + added.joined(separator: ", ")).font(.caption).foregroundStyle(accent)
                    } else if on && !affected.isEmpty {
                        Text("Turning off also disables " + affected.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if busy == feature.id { ProgressView().controlSize(.small) }
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .accessibilityElement(children: .combine)
        .padding(.leading, nested ? 28 : 0).padding(.vertical, 13)
    }

    private func styleCard(_ style: LayoutStyle) -> some View {
        let selected = style.id == chosenStyle?.id
        return Button {
            selectedStyleID = style.id
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                let features = startingFeatures(for: style.id)
                LayoutIllustration(style: style, features: features, accent: accent)
                    .frame(height: 134).accessibilityHidden(true)
                HStack {
                    Text(style.title).font(.headline)
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : .secondary)
                }
                Text(style.summary).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).lineLimit(3, reservesSpace: true)
            }
            .padding(12)
            .background(cardBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(style.title)
        .accessibilityHint(style.summary)
    }

    private func cardBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(selected ? accent.opacity(0.75) : Color.primary.opacity(0.1), lineWidth: selected ? 1.5 : 1))
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).lineLimit(3).help(errorMessage)
            }
            HStack(spacing: 14) {
                if detail == nil {
                    if let onDismiss {
                        Button("Cancel", action: onDismiss).keyboardShortcut(.cancelAction)
                    } else {
                        Button("Skip Setup", action: onStartBlank)
                    }
                }
                if busy != nil {
                    ProgressView().controlSize(.small)
                    Text(busy == "apply" ? "Applying setup…" : "Installing…")
                } else if errorMessage == nil && !choosingStart {
                    Text(notice ?? selectionSummary)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if detail == nil, let style = chosenStyle {
                    if choosingStart {
                        Button(needsStarter ? "Install & Continue" : "Continue") { begin(style) }
                            .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    } else {
                        if isScratch && !isSwitchingExisting {
                            Button("Open Layout Editor") { apply(style, openEditor: true) }
                        }
                        Button(isSwitchingExisting ? "Apply Changes" : "Finish Setup") { apply(style) }
                            .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .frame(maxWidth: 820)
        .padding(.horizontal, 30).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func begin(_ style: LayoutStyle) {
        let next = savedDrafts[style.id] ?? SetupSelection(
            catalog: catalog, initial: startingFeatures(for: style.id),
            providers: AddonRuntime.shared.stateFile.preferredProviders
        )
        change(to: next, id: "starter", starting: true)
    }

    private func back() {
        detail = nil
        notice = nil
        errorMessage = nil
    }

    private func updateAvailability() {
        let store = AddonCatalogStore.shared
        available = Set(draft.systems.compactMap { system in
            var next = draft
            guard !draft.enabled.contains(system.id) else { return nil }
            next.toggle(system)
            let files = store.files(for: Array(next.selected.subtracting(draft.selected)))
            return !files.isEmpty && files.allSatisfy { store.localHashes[$0.name] != nil } ? system.id : nil
        })
    }

    private func change(to next: SetupSelection, id: String, starting: Bool = false) {
        let new = starting ? (needsStarter ? next.selected : []) : next.selected.subtracting(draft.selected)
        errorMessage = nil
        notice = nil
        func accept() {
            if let detail {
                let added = next.features.filter { $0.system != nil && $0.system != detail.id && new.contains($0.id) }
                if !added.isEmpty { notice = "Also enabled " + added.map(\.title).joined(separator: ", ") }
            }
            draft = next
            if starting { choosingStart = false }
            updateAvailability()
        }
        guard !new.isEmpty, let catalog else { accept(); return }
        busy = id
        let directory = LayoutStore.shared.addonsURL
        Task { @MainActor in
            defer { busy = nil }
            do {
                let source = AddonCatalogStore.shared
                let files = try source.resolvedFiles(for: new.sorted(), in: catalog)
                let failures = await source.install(files, into: directory)
                guard directory == LayoutStore.shared.addonsURL else { return }
                if failures.isEmpty { accept() }
                else { errorMessage = failures.values.sorted().first }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func apply(_ style: LayoutStyle, openEditor: Bool = false) {
        busy = "apply"
        errorMessage = nil
        let choice = FeatureSetupChoice(features: draft.selected.sorted(), styleID: style.id, providers: draft.providerChanges, openEditor: openEditor)
        Task { @MainActor in
            defer { busy = nil }
            do { try await onApply(choice) }
            catch is CancellationError {}
            catch { errorMessage = error.localizedDescription }
        }
    }
}

/// Setup uses the draft selection. Settings uses the active profile. The same
/// signed hints are available before downloading or running any component.
struct FeatureUsage: View {
    let feature: AddonCatalog.Feature
    let selection: Set<String>
    @ObservedObject private var keybinds = KeybindStore.shared
    @ObservedObject private var layout = LayoutStore.shared

    var body: some View {
        let bindings = keybinds.componentBindings(in: layout.userComponents.filter { component in
            guard let file = component.source?.lastPathComponent else { return false }
            return feature.files.contains(file)
        })
        let tips = feature.usage(for: selection)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(tips.indices, id: \.self) { index in
                let tip = tips[index]
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let keys = tip.keys {
                        Text(Self.shortcutLabel(keys, bindings: bindings))
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: tip.icon ?? "lightbulb")
                            .frame(width: 15).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(tip.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.caption)
        .padding(.top, 2)
    }

    static func shortcutLabel(_ keys: [String], bindings: [ComponentShortcutRow]) -> String {
        let declared = keys.compactMap(KeyShortcut.init)
        let mapped = declared.map { key in bindings.first { $0.original == key }?.shortcut ?? key }
        if mapped == declared, mapped.count > 3, let first = mapped.first, let last = mapped.last,
           mapped.enumerated().allSatisfy({ index, key in
               var expected = first
               expected.key = String(index + 1)
               return key == expected
           }) {
            return first.display + "–" + last.display
        }
        return mapped.map(\.display).joined(separator: "  ")
    }
}

/// A catalog-driven schematic. No shell code runs before the user applies a layout.
private struct LayoutIllustration: View {
    let style: LayoutStyle
    let features: Set<String>
    let accent: Color

    private func has(_ id: String?) -> Bool { id.map(features.contains) ?? false }

    var body: some View {
        if let preview = style.preview {
            VStack(spacing: 0) {
                if preview.position == .top && has(preview.tabs) {
                    HStack(spacing: 3) {
                        pageLabel("Atlas", color: accent)
                        pageLabel("Inbox", color: .orange)
                        Spacer()
                        Image(systemName: "plus")
                    }.padding(4)
                }
                if preview.position != .leading { address(preview) }
                if preview.position == .top && has(preview.bookmarks) {
                    HStack(spacing: 6) {
                        Label("News", systemImage: "bookmark.fill")
                        Label("Music", systemImage: "music.note")
                        Spacer()
                    }.padding(.horizontal, 7).padding(.bottom, 4)
                }
                HStack(spacing: 0) {
                    if preview.position == .leading { rail(preview) }
                    page
                    if preview.position == .trailing {
                        rail(preview)
                    }
                }
            }
            .font(.system(size: 7, weight: .medium))
            .background(accent.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.09)))
        } else if style.id == LayoutStyle.recovery.id {
            VStack(spacing: 0) {
                Capsule().fill(.background).frame(height: 11).padding(5)
                Rectangle().fill(.background)
            }
            .background(accent.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.09)))
        } else {
            Image(systemName: style.icon).font(.largeTitle).foregroundStyle(accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func address(_ preview: LayoutStyle.Preview) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.left")
            Image(systemName: "chevron.right")
            Capsule().fill(.background).frame(height: 11)
            if has(preview.downloads) { Image(systemName: "arrow.down.circle") }
        }.padding(5)
    }

    private func rail(_ preview: LayoutStyle.Preview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if preview.position == .leading { address(preview) }
            if has(preview.bookmarks) {
                HStack {
                    Image(systemName: "bookmark.fill")
                    Image(systemName: "music.note")
                    Image(systemName: "star.fill")
                }.padding(3)
            }
            if has(preview.tabs) {
                pageLabel("Atlas", color: accent)
                pageLabel("Inbox", color: .orange)
            }
            Spacer(minLength: 0)
        }.frame(width: 53).padding(4)
    }

    private func pageLabel(_ title: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(title)
        }.padding(.vertical, 3).padding(.horizontal, 5)
            .background(.background.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: "globe").foregroundStyle(accent)
                Text("Atlas").font(.system(size: 9, weight: .bold))
                Spacer()
                Image(systemName: "line.3.horizontal")
            }
            RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.15))
                .overlay(Image(systemName: "mountain.2.fill").resizable().scaledToFit()
                    .foregroundStyle(accent.opacity(0.7)).frame(maxHeight: 15).padding(2))
            Capsule().fill(.secondary.opacity(0.25)).frame(height: 3)
            Capsule().fill(.secondary.opacity(0.18)).frame(width: 54, height: 3)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
