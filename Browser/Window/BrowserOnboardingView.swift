import SwiftUI

/// What setup applies: the features to install and the layout style to place them in.
struct FeatureSetupChoice: Equatable, Sendable {
    var features: [String]
    var styleID: String
}

/// Sets a profile up in two steps: choose features, then a layout style that places them.
struct BrowserOnboardingView: View {
    let profile: BrowserProfile
    let isSwitchingExisting: Bool
    let features: [AddonCatalog.Feature]
    let styles: [LayoutStyle]
    let initialFeatures: Set<String>?
    let initialStyleID: String?
    let onApply: (FeatureSetupChoice) async throws -> Void
    let onStartBlank: () -> Void
    let onDismiss: (() -> Void)?

    private enum Step { case features, layout }

    @State private var step: Step = .features
    @State private var selectedFeatures: Set<String> = []
    @State private var selectedStyleID: String?
    @State private var styleWasChosen = false
    @State private var hoveredStyleID: String?
    @State private var errorMessage: String?
    @State private var isApplying = false
    @Environment(\.colorScheme) private var colorScheme

    init(
        profile: BrowserProfile,
        isSwitchingExisting: Bool,
        features: [AddonCatalog.Feature],
        styles: [LayoutStyle],
        initialFeatures: Set<String>? = nil,
        initialStyleID: String? = nil,
        onApply: @escaping (FeatureSetupChoice) async throws -> Void,
        onStartBlank: @escaping () -> Void,
        onDismiss: (() -> Void)?
    ) {
        self.profile = profile
        self.isSwitchingExisting = isSwitchingExisting
        self.features = features
        self.styles = styles
        self.initialFeatures = initialFeatures
        self.initialStyleID = initialStyleID
        self.onApply = onApply
        self.onStartBlank = onStartBlank
        self.onDismiss = onDismiss
        let preselected = initialFeatures ?? Set(features.filter { $0.recommended ?? false }.map(\.id))
        _selectedFeatures = State(initialValue: preselected)
        _selectedStyleID = State(initialValue: initialStyleID)
        _styleWasChosen = State(initialValue: initialStyleID != nil)
    }

    private var accentColor: Color {
        Color(nsColor: NSColor(hexString: profile.accentHex) ?? .controlAccentColor)
    }

    private var recommendedStyle: LayoutStyle? {
        LayoutStyle.recommended(in: styles, for: selectedFeatures)
    }

    private var chosenStyle: LayoutStyle? {
        styles.first { $0.id == selectedStyleID } ?? recommendedStyle
    }

    var body: some View {
        ZStack {
            // An explicit opaque base: the window behind can be clear glass, which would show through.
            backdropBase
                .ignoresSafeArea()
            LinearGradient(
                colors: [.clear, accentColor.opacity(0.10), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // Scrolls when the window is too short for the cards; otherwise stays centered.
            GeometryReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 26) {
                        header
                        switch step {
                        case .features: featureGrid
                        case .layout: styleCards
                        }
                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                        }
                        actions
                    }
                    .padding(.horizontal, 36)
                    .padding(.top, 44)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .overlay(alignment: .topTrailing) {
                if let onDismiss {
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
                    .disabled(isApplying)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.18), value: step)
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: profile.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentColor)
                Text(profile.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(step == .features ? "Step 1 of 2" : "Step 2 of 2")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

            Text(step == .features ? (isSwitchingExisting ? "Choose Your Features" : "Welcome to Aria") : "Choose a Layout")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .tracking(-0.4)

            Text(step == .features
                 ? "Pick what this browser should do. Aria downloads each feature’s add-ons from its catalog on GitHub. You can add or remove features later in Settings → Add-ons."
                 : "Choose where your features go. Afterwards you can move or restyle any part of the window in Settings → Layout.")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)
        }
    }

    // MARK: Step 1: features

    private var featureGrid: some View {
        VStack(spacing: 14) {
            if features.isEmpty {
                Label("Aria couldn’t load its feature catalog. You can still choose a layout, and add features later in Settings → Add-ons.",
                      systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 560)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(features.filter { $0.requiredForSetup != true }) { feature in
                        featureCard(feature)
                    }
                }
                .frame(maxWidth: 680)
            }
            Label("Always included: address bar, back and forward, find in page, zoom, notifications and settings.",
                  systemImage: "checkmark.seal")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }

    private func featureCard(_ feature: AddonCatalog.Feature) -> some View {
        let catalog = AddonCatalogStore.shared
        let needed = catalog.packageIDs(for: Array(selectedFeatures.subtracting([feature.id]))).contains(feature.id)
        let isOn = selectedFeatures.contains(feature.id) || needed
        let dependencies = feature.dependencies.compactMap { id in
            features.first { $0.id == id && $0.requiredForSetup != true }?.title
        }
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                if isOn { selectedFeatures.remove(feature.id) } else { selectedFeatures.insert(feature.id) }
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: feature.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isOn ? accentColor : .secondary)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((isOn ? accentColor : Color.secondary).opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(feature.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if needed { Text("Included with your selection").font(.caption).foregroundStyle(accentColor) }
                    if !dependencies.isEmpty { Text("Includes " + dependencies.joined(separator: ", ")).font(.caption) }
                    Text(feature.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOn ? accentColor : Color.secondary.opacity(0.45))
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(isOn ? 0.95 : 0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isOn ? accentColor : Color.primary.opacity(0.10), lineWidth: isOn ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(needed)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Step 2: layout

    private var styleCards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 20)], spacing: 20) {
            ForEach(styles) { style in
                styleCard(style)
            }
        }
        .frame(maxWidth: 760)
    }

    private func styleCard(_ style: LayoutStyle) -> some View {
        let isSelected = chosenStyle?.id == style.id
        let isHovered = hoveredStyleID == style.id
        let isRecommended = recommendedStyle?.id == style.id && styles.count > 1

        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                selectedStyleID = style.id
                styleWasChosen = true
            }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                miniature(for: style)
                    .frame(height: 164)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )

                HStack(alignment: .center, spacing: 8) {
                    Text(style.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    if isRecommended {
                        Text("Recommended")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(accentColor.opacity(0.14)))
                    }
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isSelected ? accentColor : Color.secondary.opacity(0.45))
                }

                Text(style.summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(style.highlights, id: \.text) { highlight in
                        HStack(spacing: 8) {
                            Image(systemName: highlight.icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isSelected ? accentColor : .secondary)
                                .frame(width: 15)
                            Text(highlight.text)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(isSelected ? 0.95 : 0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentColor : Color.primary.opacity(isHovered ? 0.22 : 0.10),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .shadow(
                color: isSelected ? accentColor.opacity(0.18) : Color.black.opacity(0.08),
                radius: isSelected ? 16 : 8,
                y: isSelected ? 6 : 3
            )
            .scaleEffect(isSelected ? 1.01 : (isHovered ? 1.004 : 1.0))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                hoveredStyleID = hovering ? style.id : (hoveredStyleID == style.id ? nil : hoveredStyleID)
            }
        }
    }

    @ViewBuilder
    private func miniature(for style: LayoutStyle) -> some View {
        ZStack {
            accentColor.opacity(0.14)
            Image(systemName: style.icon)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(accentColor)
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                if step == .layout {
                    Button {
                        step = .features
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                    }
                    .controlSize(.large)
                    .disabled(isApplying)
                }
                Button {
                    if step == .features {
                        if !styleWasChosen { selectedStyleID = recommendedStyle?.id }
                        step = .layout
                    } else {
                        applySelected()
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isApplying {
                            ProgressView().controlSize(.small)
                            Text("Downloading Add-ons…")
                                .font(.system(size: 14, weight: .semibold))
                        } else {
                            Text(step == .features ? "Continue" : "Set Up with \(chosenStyle?.title ?? "This Layout")")
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                    .frame(minWidth: 240)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 20)
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
                .controlSize(.large)
                .disabled(isApplying || (step == .layout && chosenStyle == nil))
                .keyboardShortcut(.defaultAction)
            }

            HStack(spacing: 16) {
                if !isSwitchingExisting {
                    Button("Skip Setup") {
                        onStartBlank()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .disabled(isApplying)
                } else if let onDismiss {
                    Button("Cancel") {
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .disabled(isApplying)
                }
            }
        }
    }

    private var backdropBase: Color {
        colorScheme == .dark ? Color(white: 0.12) : Color(white: 0.96)
    }

    private func applySelected() {
        guard let style = chosenStyle else { return }
        // Keep the catalog's order so the saved list is stable.
        let ordered = features.map(\.id).filter(selectedFeatures.contains)
            + selectedFeatures.subtracting(features.map(\.id)).sorted()
        isApplying = true
        errorMessage = nil
        Task { @MainActor in
            do {
                try await onApply(FeatureSetupChoice(features: ordered, styleID: style.id))
            } catch is CancellationError {
                // The profile changed while downloading; that profile's own setup takes over.
            } catch {
                errorMessage = error.localizedDescription
            }
            isApplying = false
        }
    }
}
