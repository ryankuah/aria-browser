import AppKit
import SwiftUI

@MainActor
final class WindowReference: ObservableObject {
    @Published private var generation = 0

    private(set) weak var window: NSWindow?

    func update(_ window: NSWindow) {
        guard self.window !== window else {
            return
        }

        self.window = window
        generation += 1
    }
}

struct WindowAccessor: NSViewRepresentable {
    var trigger: AnyHashable = 0
    let configure: (NSWindow) -> Void

    final class Coordinator {
        weak var lastWindow: NSWindow?
        var lastTrigger: AnyHashable?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let currentTrigger = trigger
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            if let window = view.window,
               coordinator.lastWindow !== window || coordinator.lastTrigger != currentTrigger {
                coordinator.lastWindow = window
                coordinator.lastTrigger = currentTrigger
                configure(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let currentTrigger = trigger
        let coordinator = context.coordinator
        if let window = nsView.window {
            guard coordinator.lastWindow !== window || coordinator.lastTrigger != currentTrigger else {
                return
            }
            coordinator.lastWindow = window
            coordinator.lastTrigger = currentTrigger
            DispatchQueue.main.async {
                configure(window)
            }
        } else {
            DispatchQueue.main.async {
                if let window = nsView.window,
                   coordinator.lastWindow !== window || coordinator.lastTrigger != currentTrigger {
                    coordinator.lastWindow = window
                    coordinator.lastTrigger = currentTrigger
                    configure(window)
                }
            }
        }
    }

    static func configureBrowserWindow(
        _ window: NSWindow,
        bezelStyle: BrowserBezelStyle,
        hidesStandardWindowButtons: Bool = false
    ) {
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if !window.hasShadow {
            window.hasShadow = true
        }
        if window.contentView?.wantsLayer != true {
            window.contentView?.wantsLayer = true
        }

        switch bezelStyle.resolvedForCurrentOS {
        case .liquidGlass:
            if window.backgroundColor != .clear {
                window.backgroundColor = .clear
            }
            if window.isOpaque {
                window.isOpaque = false
            }
            window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        case .simple:
            // The system's window color, which follows light and dark mode by itself.
            if window.backgroundColor != .windowBackgroundColor {
                window.backgroundColor = .windowBackgroundColor
            }
            if !window.isOpaque {
                window.isOpaque = true
            }
            window.contentView?.layer?.backgroundColor = nil
        }

        for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(buttonType), button.isHidden != hidesStandardWindowButtons {
                button.isHidden = hidesStandardWindowButtons
            }
        }
    }
}

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DragHandleView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DragHandleView: NSView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.zoom(nil)
        } else {
            window?.performDrag(with: event)
        }
    }
}

/// Runs `action` once, when the left mouse button comes up, Aria stops being active, or two seconds
/// pass, so the monitor it sets never outlives a click that ends outside Aria.
@MainActor
func whenMouseUp(_ action: @escaping @MainActor () -> Void) {
    @MainActor
    final class Guard {
        var monitor: Any?
        var resignObserver: NSObjectProtocol?
        var timeout: Task<Void, Never>?
        var finished = false
        func fire(_ action: @MainActor () -> Void) {
            guard !finished else { return }
            finished = true
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            timeout?.cancel()
            monitor = nil
            resignObserver = nil
            timeout = nil
            action()
        }
    }
    let box = Guard()
    box.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
        MainActor.assumeIsolated { box.fire(action) }
        return event
    }
    box.resignObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { _ in
        Task { @MainActor in box.fire(action) }
    }
    box.timeout = Task { @MainActor in
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        box.fire(action)
    }
}
