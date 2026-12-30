import SwiftUI
import AppKit
import BatteryGuardShared

/// Warnt, wenn neben B-Guard ein weiteres Programm das Laden steuert.
struct ConflictingToolsBanner: View {
    let tools: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(tools, id: \.self) { tool in
                Label(L("%@ steuert ebenfalls das Laden. Bitte nur eines davon verwenden.", tool),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }
}

extension View {
    /// Hält `tools` aktuell, solange die Ansicht besteht. Am Banner selbst ginge das nicht:
    /// Ohne Fund hat er keinen Inhalt und bekäme keine Ereignisse.
    func detectingConflictingTools(_ tools: Binding<[String]>) -> some View {
        // Beobachtet die Liste der laufenden Programme: Start-Benachrichtigungen verschickt macOS
        // für reine Menüleisten-Apps wie AlDente nicht.
        onReceive(NSWorkspace.shared.publisher(for: \.runningApplications).receive(on: RunLoop.main)) { apps in
            guard !DesignPreview.isRendering else { return }
            let found = BGConflictingTools.detect(runningBundleIDs: Set(apps.compactMap(\.bundleIdentifier)),
                                                  fileExists: { FileManager.default.fileExists(atPath: $0) })
            // Nur echte Änderungen schreiben, sonst löst jede Aktualisierung die nächste aus.
            if found != tools.wrappedValue { tools.wrappedValue = found }
        }
    }
}
