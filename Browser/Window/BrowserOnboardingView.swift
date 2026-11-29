import SwiftUI

struct BrowserOnboardingView: View {
    let profile: BrowserProfile
    let isSwitchingExisting: Bool
    let onApply: (BrowserStylePreset) throws -> Void
    let onStartBlank: () -> Void
    let onDismiss: (() -> Void)?

    @State private var selectedPreset: BrowserStylePreset = .arc
    @State private var hoveredPreset: BrowserStylePreset?
    @State private var errorMessage: String?
    @State private var isApplying = false
    @Environment(\.colorScheme) private var colorScheme

    private var accentColor: Color {
        Color(nsColor: NSColor(hexString: profile.accentHex) ?? .controlAccentColor)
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
                    VStack(spacing: 0) {
                        VStack(spacing: 26) {
                            // Header
                            VStack(spacing: 10) {
                                HStack(spacing: 8) {
                                    Image(systemName: profile.icon)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(accentColor)
                                    Text(profile.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

                                Text(isSwitchingExisting ? "Choose a Starting Style" : "Welcome to Aria")
                                    .font(.system(size: 30, weight: .bold, design: .rounded))
                                    .tracking(-0.4)

                                Text("Pick the browser layout you’d like to start with. Everything is built from editable add-ons — you can customize every panel or switch styles in Settings → Layout.")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 520)
                            }

                            // Style cards
                            HStack(spacing: 20) {
                                styleCard(
                                    preset: .arc,
                                    title: "Arc Style",
                                    subtitle: "Vertical sidebar, pinned bookmarks grid, and an edge-to-edge canvas.",
                                    highlights: [
                                        ("sidebar.left", "Collapsible left sidebar & hover edge"),
                                        ("square.grid.2x2", "Visual pinned bookmarks grid"),
                                        ("sparkles", "Minimal chrome with adaptive page tint"),
                                    ]
                                )

                                styleCard(
                                    preset: .chrome,
                                    title: "Chrome Style",
                                    subtitle: "Classic top tab strip, always-visible address bar, and bookmarks bar.",
                                    highlights: [
                                        ("rectangle.topthird.inset.filled", "Horizontal top tab bar"),
                                        ("magnifyingglass", "Full-width capsule toolbar"),
                                        ("bookmark", "Dedicated bookmarks & status bars"),
                                    ]
                                )
                            }
                            .frame(maxWidth: 760)

                            if let errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                            }

                            // Actions
                            VStack(spacing: 12) {
                                Button {
                                    applySelected()
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("Continue with \(selectedPreset == .arc ? "Arc Style" : "Chrome Style")")
                                            .font(.system(size: 14, weight: .semibold))
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .frame(minWidth: 240)
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 20)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(accentColor)
                                .controlSize(.large)
                                .disabled(isApplying)
                                .keyboardShortcut(.defaultAction)

                                HStack(spacing: 16) {
                                    if !isSwitchingExisting {
                                        Button("Start with a Blank Layout") {
                                            onStartBlank()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    } else if let onDismiss {
                                        Button("Cancel") {
                                            onDismiss()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 36)
                    }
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
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

    }

    private var backdropBase: Color {
        colorScheme == .dark ? Color(white: 0.12) : Color(white: 0.96)
    }

    private func styleCard(
        preset: BrowserStylePreset,
        title: String,
        subtitle: String,
        highlights: [(String, String)]
    ) -> some View {
        let isSelected = selectedPreset == preset
        let isHovered = hoveredPreset == preset

        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                selectedPreset = preset
            }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                // Visual browser miniature
                Group {
                    if preset == .arc {
                        arcMiniature
                    } else {
                        chromeMiniature
                    }
                }
                .frame(height: 164)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )

                HStack(alignment: .center) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isSelected ? accentColor : Color.secondary.opacity(0.45))
                }

                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(highlights, id: \.1) { icon, label in
                        HStack(spacing: 8) {
                            Image(systemName: icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isSelected ? accentColor : .secondary)
                                .frame(width: 15)
                            Text(label)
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
                hoveredPreset = hovering ? preset : (hoveredPreset == preset ? nil : hoveredPreset)
            }
        }
    }

    private var arcMiniature: some View {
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
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)).frame(height: 18)
                    }

                    // Vertical tabs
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

    private var chromeMiniature: some View {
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

    private func applySelected() {
        isApplying = true
        errorMessage = nil
        do {
            try onApply(selectedPreset)
            isApplying = false
        } catch {
            isApplying = false
            errorMessage = error.localizedDescription
        }
    }
}
