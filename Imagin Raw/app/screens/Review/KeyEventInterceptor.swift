//
//  KeyEventInterceptor.swift
//  Imagin Raw
//
//  Invisible NSView that installs a local NSEvent monitor to intercept
//  arrow keys before NSScrollView can consume them.
//

#if os(macOS)
import SwiftUI
import AppKit

struct KeyEventInterceptor: NSViewRepresentable {
    let onLeft: () -> Void
    let onRight: () -> Void
    /// Shift + left/right arrow: previous / next page
    var onShiftLeft: (() -> Void)? = nil
    var onShiftRight: (() -> Void)? = nil

    func makeNSView(context: Context) -> InterceptorNSView {
        let view = InterceptorNSView()
        view.onLeft = onLeft
        view.onRight = onRight
        view.onShiftLeft = onShiftLeft
        view.onShiftRight = onShiftRight
        return view
    }

    func updateNSView(_ nsView: InterceptorNSView, context: Context) {
        nsView.onLeft = onLeft
        nsView.onRight = onRight
        nsView.onShiftLeft = onShiftLeft
        nsView.onShiftRight = onShiftRight
    }
}

class InterceptorNSView: NSView {
    var onLeft: (() -> Void)?
    var onRight: (() -> Void)?
    var onShiftLeft: (() -> Void)?
    var onShiftRight: (() -> Void)?

    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        if let existing = monitor {
            NSEvent.removeMonitor(existing)
            monitor = nil
        }
        guard window != nil else {
            return
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else {
                return event
            }
            let shift = event.modifierFlags.contains(.shift)
            switch event.keyCode {
                case 123: // left arrow
                    (shift ? self.onShiftLeft ?? self.onLeft : self.onLeft)?()
                    return nil
                case 124: // right arrow
                    (shift ? self.onShiftRight ?? self.onRight : self.onRight)?()
                    return nil
                default:
                    return event
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)

        if newWindow == nil, let existing = monitor {
            NSEvent.removeMonitor(existing)
            monitor = nil
        }
    }
}
#endif
