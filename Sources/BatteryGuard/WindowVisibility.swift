import SwiftUI
import AppKit

/// Meldet, ob das Fenster der Ansicht zu sehen ist: nicht geschlossen, abgelegt oder vollständig verdeckt.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.onChange = onChange }

    /// Eine abgebaute Ansicht darf nicht als sichtbar stehen bleiben.
    static func dismantleNSView(_ probe: Probe, coordinator: ()) {
        NotificationCenter.default.removeObserver(probe)
        let onChange = probe.onChange
        probe.onChange = nil
        Task { @MainActor in onChange?(false) }
    }

    final class Probe: NSView {
        var onChange: (@MainActor (Bool) -> Void)?

        /// Liegt nur im Hintergrund und nimmt keine Klicks an.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(report),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            // Erst nach dem laufenden Aufbau melden: SwiftUI verbietet Zustandsänderungen währenddessen.
            Task { @MainActor in self.report() }
        }

        @objc private func report() {
            onChange?(window?.occlusionState.contains(.visible) == true)
        }
    }
}

extension View {
    /// Menü und Übersicht fragen die SoC-Leistung nur nach, solange ihr Fenster zu sehen ist.
    func reportingWindowVisibility(to store: StatusStore) -> some View {
        modifier(WindowVisibilityReport(store: store))
    }
}

private struct WindowVisibilityReport: ViewModifier {
    let store: StatusStore
    @State private var window = UUID()

    func body(content: Content) -> some View {
        let id = window
        return content.background(WindowVisibilityReader { store.setWindowVisible($0, for: id) })
    }
}
