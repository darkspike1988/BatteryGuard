import Foundation
import Observation
import ServiceManagement
import BatteryGuardShared

@MainActor
@Observable
final class ServiceManager {
    var isBusy = false
    var message: String?
    var isError = false
    /// Stand von „Alles auf Normalbetrieb“; hier, damit er einen Seitenwechsel übersteht.
    var normalOperation: NormalOperationState?

    enum NormalOperationState: Equatable {
        case running, confirmed
        case failed(String)
    }

    /// Developer-ID-Builds enthalten die Dienst-Plist im Bundle. Dann registriert macOS den
    /// Dienst über SMAppService (macOS 13+): launchd startet ihn aus dem signierten Bundle
    /// und prüft die Signatur selbst; Freigabe unter Systemeinstellungen → Allgemein →
    /// Anmeldeobjekte. Ad-hoc-Community-Builds verwenden weiterhin das Installationsskript.
    static let daemonPlistName = BGPaths.daemonLabel + ".plist"

    static var bundledDaemon: SMAppService? {
        let plist = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchDaemons/\(daemonPlistName)")
        guard FileManager.default.fileExists(atPath: plist.path) else { return nil }
        return SMAppService.daemon(plistName: daemonPlistName)
    }

    /// Ein früher per Skript installierter Dienst belegt dasselbe Label.
    static var legacyDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: BGPaths.daemonPlist)
    }

    static var isDaemonInstalled: Bool {
        if let service = bundledDaemon, service.status == .enabled { return true }
        return FileManager.default.fileExists(atPath: BGPaths.daemonBinary)
    }

    /// Angemeldet, auch wenn der Dienst nicht läuft oder die Freigabe fehlt: Dann muss er sich
    /// trotzdem entfernen lassen.
    static func isRegistered(bundled: SMAppService.Status?, legacyInstalled: Bool) -> Bool {
        legacyInstalled || bundled == .enabled || bundled == .requiresApproval
    }

    static var isDaemonRegistered: Bool {
        isRegistered(bundled: bundledDaemon?.status, legacyInstalled: legacyDaemonInstalled)
    }

    /// Ohne gebündelte Anmeldung und bei einem Skript-Dienst, den macOS nicht als gebündelten führt,
    /// entfernt das Skript; es stellt selbst alles zurück.
    static func removesViaScript(bundled: SMAppService.Status?, legacyInstalled: Bool) -> Bool {
        guard let bundled else { return true }
        return bundled == .notRegistered || (legacyInstalled && bundled != .enabled)
    }

    func install() {
        guard let service = Self.bundledDaemon else { runScript(named: "install-daemon"); return }
        if Self.legacyDaemonInstalled {
            // Erst den Skript-Dienst entfernen (Administratorfreigabe), dann registrieren.
            runScript(named: "uninstall-daemon") { [weak self] succeeded in
                if succeeded { self?.register(service) }
            }
        } else {
            register(service)
        }
    }

    /// `restore` führt „Alles auf Normalbetrieb“ aus und wartet auf den Dienst (nil bei Erfolg).
    /// Nur dieser Weg braucht das: Das Deinstallationsskript stellt selbst alles zurück.
    func uninstall(policy: BGManagedPolicy? = nil, restore: @escaping @MainActor () async -> String?) {
        guard let service = Self.bundledDaemon,
              !Self.removesViaScript(bundled: service.status, legacyInstalled: Self.legacyDaemonInstalled) else {
            runScript(named: "uninstall-daemon")
            return
        }
        guard !isBusy else { return }
        isBusy = true
        message = nil
        Task {
            // Der SIGTERM-Failsafe setzt nur die SMC-Schalter zurück, nicht macOS-Limit und Energiemodi.
            let refusal = await Self.removeService(daemonEnabled: service.status == .enabled, policy: policy,
                                                   restore: restore) {
                service.unregister { [weak self] error in
                    let failure = error?.localizedDescription
                    Task { @MainActor in
                        self?.isBusy = false
                        self?.isError = failure != nil
                        self?.message = failure.map { L("Vorgang nicht abgeschlossen. %@", $0) }
                            ?? L("Dienst entfernt. macOS übernimmt das Laden.")
                    }
                }
            }
            if let refusal {
                isBusy = false
                isError = true
                message = L("Dienst nicht entfernt. %@", refusal)
            }
        }
    }

    /// Meldet den gebündelten Dienst nur ab, wenn nichts von B-Guard zurückbleibt. Liefert nil, wenn
    /// `unregister` aufgerufen wurde, sonst den Grund. Ohne Freigabe läuft der Dienst nicht und kann
    /// nichts zurückgeben; dann entscheiden allein die Merkdateien.
    static func removeService(daemonEnabled: Bool, policy: BGManagedPolicy? = nil,
                              restore: @MainActor () async -> String?,
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                              unregister: () -> Void) async -> String? {
        if daemonEnabled, let failure = await restore() { return failure }
        // Auch nach einer Bestätigung: nie abmelden, solange eine Rücknahme offen ist.
        if !BGOpenRecord.open(fileExists: fileExists).isEmpty {
            return refusal(daemonEnabled ? nil : L("Der Hintergrunddienst ist ausgeschaltet."),
                           policy: policy, switchedOff: !daemonEnabled, fileExists: fileExists)
        }
        unregister()
        return nil
    }

    func performNormalOperation(_ run: () async -> String?) async {
        guard normalOperation != .running else { return }
        normalOperation = .running
        let failure = await run()
        normalOperation = failure.map { .failed($0) } ?? .confirmed
    }

    /// Wendet „Alles auf Normalbetrieb“ an und wartet, bis der Dienst es bestätigt. nil bei Erfolg.
    static func confirmNormalOperation(daemonOutdated: Bool = false, switchedOff: Bool = false,
                                       apply: () -> String?, status: () -> BGStatus,
                                       fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                       timeout: Duration = .seconds(60),
                                       interval: Duration = .seconds(1)) async -> String? {
        func failed(_ reason: String) -> String {
            refusal(reason, policy: status().managedPolicy, switchedOff: switchedOff, fileExists: fileExists)
        }
        // Ein alter Dienst meldet nie, ob alles zurückgegeben ist.
        if daemonOutdated { return failed(L("Der Hintergrunddienst ist veraltet.")) }
        if let failure = apply() { return failed(failure) }
        let requestedAt = Date()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            switch BGNormalOperation.progress(status(), requestedAt: requestedAt) {
            case .confirmed: return nil
            case .failed(let reason): return failed(reason)
            case .waiting: break
            }
            guard clock.now < deadline, (try? await Task.sleep(for: interval)) != nil else { break }
        }
        return failed(L("Der Dienst hat den Normalbetrieb nicht bestätigt."))
    }

    /// Grund, was noch offen ist und was als Nächstes zu tun ist.
    private static func refusal(_ reason: String?, policy: BGManagedPolicy?, switchedOff: Bool,
                                fileExists: (String) -> Bool) -> String {
        let open = BGOpenRecord.open(fileExists: fileExists).map(\.title).joined(separator: ", ")
        let step: String
        if switchedOff {
            step = L("Schalte den Hintergrunddienst unter Systemeinstellungen → Allgemein → Anmeldeobjekte wieder ein und versuche es dann erneut.")
        } else if policy?.lockSettings == true || policy?.protectionEnabled == true {
            step = L("Deine IT muss die Vorgabe im Konfigurationsprofil aufheben.")
        } else {
            step = L("Starte den Mac neu und versuche es dann erneut.")
        }
        return [reason, open.isEmpty ? nil : L("Noch offen: %@.", open), step]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func register(_ service: SMAppService) {
        do {
            try service.register()
        } catch {
            // Bereits registriert oder wartet auf Freigabe: Status entscheidet unten.
            if service.status != .enabled && service.status != .requiresApproval {
                isError = true
                message = L("Vorgang nicht abgeschlossen. %@", error.localizedDescription)
                return
            }
        }
        switch service.status {
        case .enabled:
            isError = false
            message = L("Dienst installiert und gestartet.")
        case .requiresApproval:
            isError = false
            message = L("Bitte den B-Guard-Dienst unter Systemeinstellungen → Allgemein → Anmeldeobjekte erlauben.")
            SMAppService.openSystemSettingsLoginItems()
        default:
            isError = true
            message = L("Der Dienst konnte nicht registriert werden. Bitte die App aus dem Programme-Ordner öffnen.")
        }
    }

    private func runScript(named name: String, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard !isBusy else { return }
        guard let path = Bundle.main.path(forResource: name, ofType: "sh") else {
            isError = true
            message = L("Installationsdatei fehlt. Bitte die gebaute B-Guard.app verwenden.")
            return
        }
        isBusy = true
        message = nil
        // Zwei getrennte Quoting-Schichten: Shell-Argument und AppleScript-String.
        let quotedPath = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let command = "/bin/bash " + quotedPath
        let escapedCommand = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escapedCommand)\" with administrator privileges"
        Task { [weak self] in
            let result = await Task.detached {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source]
                let pipe = Pipe()
                process.standardError = pipe
                process.standardOutput = FileHandle.nullDevice
                do {
                    try process.run()
                    let errorData = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return (process.terminationStatus == 0, String(data: errorData, encoding: .utf8) ?? "")
                } catch { return (false, error.localizedDescription) }
            }.value
            self?.isBusy = false
            self?.isError = !result.0
            self?.message = result.0 ? (name == "install-daemon" ? L("Dienst installiert und gestartet.") : L("Dienst entfernt. macOS übernimmt das Laden."))
                : L("Vorgang nicht abgeschlossen. %@", result.1.trimmingCharacters(in: .whitespacesAndNewlines))
            completion?(result.0)
        }
    }
}
