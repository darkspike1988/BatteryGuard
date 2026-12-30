import Foundation

/// Andere Programme, die ebenfalls das Laden steuern. Die Kennungen stammen aus den Quellen der
/// jeweiligen Projekte; fehlt eine, bleibt nur die Warnung aus.
public enum BGConflictingTools {
    private struct Tool {
        let name: String
        let bundleIDs: Set<String>
        /// Plists dauerhaft installierter Dienste, die auch ohne laufende App steuern.
        let daemonPlists: [String]
    }

    private static let known = [
        // github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring (Projektdatei, Issues 204, 910, 1875, 1888)
        Tool(name: "AlDente",
             bundleIDs: ["com.apphousekitchen.aldente-pro", "com.apphousekitchen.aldente-pro-setapp",
                         "com.davidwernhart.AlDente"],
             daemonPlists: ["/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist",
                            "/Library/LaunchDaemons/com.davidwernhart.Helper.plist"]),
        // github.com/rurza/BatFi (Config.xcconfig): Der Helfer steckt im App-Bundle, ohne Plist unter /Library.
        Tool(name: "BatFi", bundleIDs: ["software.micropixels.BatFi"], daemonPlists: []),
        // github.com/charlie0129/batt (install.go, docs/faq.md); die letzten beiden gehören zu „brew services“.
        Tool(name: "batt", bundleIDs: ["cc.chlc.batt"],
             daemonPlists: ["/Library/LaunchDaemons/cc.chlc.batt.plist",
                            "/Library/LaunchDaemons/homebrew.mxcl.batt.plist",
                            "/Library/LaunchDaemons/sh.brew.batt.plist"])
    ]

    /// Namen der gefundenen Programme, sortiert.
    public static func detect(runningBundleIDs: Set<String>, fileExists: (String) -> Bool) -> [String] {
        known.filter { !$0.bundleIDs.isDisjoint(with: runningBundleIDs) || $0.daemonPlists.contains(where: fileExists) }
            .map(\.name)
            .sorted()
    }
}
