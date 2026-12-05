import AppKit
import SwiftUI

extension CACornerMask {
    static let all: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
}

enum BrowserChromeGlassStyle {
    case clear
    case regular

    @available(macOS 26.0, *)
    var nsGlassEffectStyle: NSGlassEffectView.Style {
        switch self {
        case .clear: .clear
        case .regular: .regular
        }
    }
}

@available(macOS 26.0, *)
struct LiquidGlassView: NSViewRepresentable {
    var style: BrowserChromeGlassStyle = .clear
    let cornerRadius: CGFloat
    var maskedCorners: CACornerMask = .all
    var tintColor: NSColor?

    final class Coordinator {
        var style: BrowserChromeGlassStyle?
        var cornerRadius: CGFloat?
        var maskedCorners: CACornerMask?
        var tintColor: NSColor?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        configure(nsView, coordinator: context.coordinator)
    }

    private func configure(_ view: NSGlassEffectView, coordinator: Coordinator) {
        if coordinator.style == style, coordinator.cornerRadius == cornerRadius,
           coordinator.maskedCorners == maskedCorners, coordinator.tintColor == tintColor {
            return
        }
        coordinator.style = style
        coordinator.cornerRadius = cornerRadius
        coordinator.maskedCorners = maskedCorners
        coordinator.tintColor = tintColor

        view.wantsLayer = true
        view.style = style.nsGlassEffectStyle
        view.cornerRadius = maskedCorners == .all ? cornerRadius : 0
        view.tintColor = tintColor
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.maskedCorners = maskedCorners
        view.layer?.masksToBounds = true
    }
}

struct BrowserChromeBackground: View {
    enum Effect {
        case liquidGlass(style: BrowserChromeGlassStyle, tintColor: NSColor? = nil)
        case material
    }

    let bezelStyle: BrowserBezelStyle
    let cornerRadius: CGFloat
    var maskedCorners: CACornerMask = .all
    let effect: Effect
    var accentColor: NSColor?
    var accentTintAlpha: CGFloat = 0.44

    var body: some View {
        if bezelStyle.resolvedForCurrentOS == .simple {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(nsColor: accentColor ?? .black))
        } else {
            switch effect {
            case .liquidGlass(let style, let tintColor):
                if #available(macOS 26.0, *) {
                    LiquidGlassView(
                        style: style,
                        cornerRadius: cornerRadius,
                        maskedCorners: maskedCorners,
                        tintColor: accentColor?.withAlphaComponent(accentTintAlpha) ?? tintColor
                    )
                } else {
                    materialFallback
                }
            case .material:
                materialFallback
            }
        }
    }

    @ViewBuilder
    private var materialFallback: some View {
        let fill = accentColor ?? .windowBackgroundColor
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if fill.alphaComponent >= 0.999 {
            shape.fill(Color(nsColor: fill))
        } else {
            shape.fill(Color(nsColor: fill)).background { shape.fill(.regularMaterial) }
        }
    }
}
