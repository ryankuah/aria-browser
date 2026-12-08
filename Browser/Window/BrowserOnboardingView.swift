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
                    ForEach(features) { feature in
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
        let isOn = selectedFeatures.contains(feature.id)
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
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Step 2: layout

    private var styleCards: some View {
        HStack(alignment: .top, spacing: 20) {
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
        switch style.id {
        case "sidebar": sidebarMiniature(selectedFeatures)
        case "topbar": topBarMiniature(selectedFeatures)
        default:
            ZStack {
                accentColor.opacity(0.14)
                Image(systemName: style.icon)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(accentColor)
            }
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

    // MARK: Miniatures

    private func sidebarMiniature(_ features: Set<String>) -> some View {
        ZStack {
            LinearGradient(
                colors: [accentColor.opacity(0.32), accentColor.opacity(0.16)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(spacing: 6) {
                // Left sidebar
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red.opacity(0.85)).frame(width: 6, height: 6)
                        Circle().fill(Color.yellow.opacity(0.85)).frame(width: 6, height: 6)
                        Circle().fill(Color.green.opacity(0.85)).frame(width: 6, height: 6)
                        Spacer()
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 7))
                            .foregroundStyle(.secondary)
                    }

                    // Address pill
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(height: 14)
                        .overlay(
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill").font(.system(size: 6))
                                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.28)).frame(width: 34, height: 4)
                                Spacer()
                            }
                            .padding(.horizontal, 5)
                            .foregroundStyle(.secondary)
                        )

                    // Pinned bookmarks grid
                    if features.contains("bookmarks") {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                            RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                        }
                    }

                    // Vertical tabs
                    if features.contains("tabs") {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.primary.opacity(0.18))
                            .frame(height: 15)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 13)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 13)
                    }
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Circle().fill(Color.primary.opacity(0.16)).frame(width: 10, height: 10)
                        Circle().fill(Color.primary.opacity(0.16)).frame(width: 10, height: 10)
                        Spacer()
                        Circle().fill(Color.primary.opacity(0.16)).frame(width: 10, height: 10)
                    }
                }
                .padding(8)
                .frame(width: 96)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                // Web content canvas
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(accentColor.opacity(0.22))
                                .frame(width: 86, height: 12)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 8)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: 130, height: 8)
                            Spacer()
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)).frame(height: 52)
                                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)).frame(height: 52)
                            }
                        }
                        .padding(14)
                    }
            }
            .padding(8)
        }
    }

    private func topBarMiniature(_ features: Set<String>) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color.primary.opacity(0.10), Color.primary.opacity(0.04)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 4) {
                // Top tab strip
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red.opacity(0.85)).frame(width: 6, height: 6)
                        Circle().fill(Color.yellow.opacity(0.85)).frame(width: 6, height: 6)
                        Circle().fill(Color.green.opacity(0.85)).frame(width: 6, height: 6)
                    }
                    .padding(.leading, 4)

                    if features.contains("tabs") {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.92))
                        .frame(width: 78, height: 17)
                        .overlay(
                            HStack(spacing: 4) {
                                Circle().fill(accentColor.opacity(0.7)).frame(width: 6, height: 6)
                                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.35)).frame(width: 40, height: 4)
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                        )

                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 68, height: 16)

                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 6)
                .padding(.top, 5)

                // Toolbar
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 7))
                        Image(systemName: "chevron.right").font(.system(size: 7))
                        Image(systemName: "arrow.clockwise").font(.system(size: 7))
                    }
                    .foregroundStyle(.secondary)

                    Capsule()
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.9))
                        .frame(height: 16)
                        .overlay(
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill").font(.system(size: 6)).foregroundStyle(.secondary)
                                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.24)).frame(width: 74, height: 4)
                                Spacer()
                            }
                            .padding(.horizontal, 7)
                        )

                    Circle().fill(accentColor.opacity(0.3)).frame(width: 12, height: 12)
                }
                .padding(.horizontal, 8)

                // Bookmarks bar
                if features.contains("bookmarks") {
                HStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.primary.opacity(0.10))
                            .frame(width: 34, height: 7)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
                }

                // Web content canvas
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 7) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(accentColor.opacity(0.22))
                                .frame(width: 100, height: 11)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 7)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: 155, height: 7)
                            Spacer()
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)).frame(height: 32)
                                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)).frame(height: 32)
                                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)).frame(height: 32)
                            }
                        }
                        .padding(12)
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
            }
        }
    }

}
