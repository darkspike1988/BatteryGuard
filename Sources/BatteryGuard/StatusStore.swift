import Foundation
import Observation
#if canImport(notify)
import notify
#endif
import BatteryGuardShared

@Observable
@MainActor
final class StatusStore: Sendable {
    var status: BGStatus = BGStatus.unavailable
    var isDaemonActive: Bool = false
    
    var supportsChargingPlans: Bool {
        isDaemonActive && status.daemonVersion.compare(AppVersion.requiredDaemon, options: .numeric) != .orderedAscending
    }

    var daemonNeedsUpdate: Bool {
        return isDaemonActive && status.daemonVersion.compare(AppVersion.requiredDaemon, options: .numeric) == .orderedAscending
    }

    var onFreshStatus: (@MainActor (BGStatus) -> Void)?

    var configRefresh: (@MainActor () -> Void)?

    var configProvider: (@MainActor () -> BGConfig)?
    
    var powerFlow: BGPowerFlowSample?
    var systemDiagnostics: BGSystemSnapshot?
    private let systemReader = SystemDiagnosticsReader()
    private var diagnosticsVisible = false
    private var isPreview = false
    func beginDiagnostics() { diagnosticsVisible = true; if !isPreview { systemDiagnostics = systemReader.read() } }
    func endDiagnostics() { diagnosticsVisible = false; systemReader.reset(); if !isPreview { systemDiagnostics = nil } }
    private let reader: @MainActor () -> BGPowerFlowSample?
    private let preferences: UserDefaults
    private let postSoCDemand: @MainActor () -> Void
    private var pollingTask: Task<Void, Never>?
    private var statusNotifyToken: Int32 = 0
    /// Sichtbare Fenster (Menü, Übersicht) brauchen schnelle Werte; sonst genügen die
    /// Benachrichtigungen des Dienstes plus eine seltene Sicherheitsabfrage.
    private var foregroundClients = 0
    /// Fenster von Menü und Übersicht, die gerade zu sehen sind. `onDisappear` allein reicht dafür
    /// nicht: Abgelegte und verdeckte Fenster behalten es aus.
    private var visibleWindows: Set<UUID> = []
    static let foregroundInterval: Duration = .seconds(2)
    static let backgroundInterval: Duration = .seconds(60)
    var pollingInterval: Duration { foregroundClients > 0 ? Self.foregroundInterval : Self.backgroundInterval }
    var isForeground: Bool { foregroundClients > 0 }

    init(startImmediately: Bool = true, reader: @escaping @MainActor () -> BGPowerFlowSample? = { PowerFlowReader.read() },
         preferences: UserDefaults = .standard,
         postSoCDemand: @escaping @MainActor () -> Void = StatusStore.postSoCDemandNotification) {
        self.reader = reader
        self.preferences = preferences
        self.postSoCDemand = postSoCDemand
        refreshStatus()
        if startImmediately {
            startPolling()
            observeDaemonNotifications()
        }
    }

    func beginForeground() {
        foregroundClients += 1
        guard foregroundClients == 1, pollingTask != nil else { return }
        refreshStatus()
        startPolling()
    }

    func endForeground() {
        foregroundClients = max(0, foregroundClients - 1)
        guard foregroundClients == 0, pollingTask != nil else { return }
        startPolling()
    }

    /// Der Dienst meldet jede neue status.json per Darwin-Benachrichtigung (notify(3)).
    private func observeDaemonNotifications() {
        #if canImport(notify)
        guard statusNotifyToken == 0 else { return }
        var token: Int32 = 0
        let result = notify_register_dispatch(BGPaths.statusNotification, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStatus() }
        }
        if result == UInt32(NOTIFY_STATUS_OK) { statusNotifyToken = token }
        #endif
    }

    static func postSoCDemandNotification() {
        #if canImport(notify)
        _ = notify_post(BGPaths.socDemandNotification)
        #endif
    }

    func setWindowVisible(_ visible: Bool, for window: UUID) {
        let wasVisible = !visibleWindows.isEmpty
        if visible { visibleWindows.insert(window) } else { visibleWindows.remove(window) }
        // Sofort melden, damit der Wert nicht erst mit der nächsten Abfrage kommt.
        if !wasVisible && visible && isForeground { demandSoCPower() }
    }

    /// Der Dienst misst die SoC-Leistung nur auf Anfrage.
    func demandSoCPower() {
        postSoCDemand()
    }

    /// Sichtbares Menü oder Übersicht, sonst nur als Zusatzwert neben dem sichtbaren Menüleistensymbol.
    private var showsSoCPower: Bool {
        if isForeground && !visibleWindows.isEmpty { return true }
        guard preferences.object(forKey: "bg.showMenuBarIcon") as? Bool ?? true else { return false }
        let extras = preferences.string(forKey: MenuBarExtraItem.appStorageKey) ?? ""
        return MenuBarExtraItem.decode(extras).contains(.socPower)
    }

    /// Für die API: frischen Energiefluss lesen, auch wenn kein Fenster sichtbar ist.
    func refreshPowerFlow() {
        powerFlow = reader()
    }
    
    func startPolling() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.pollingInterval else { break }
                // Toleranz erlaubt macOS, Timer zu bündeln (Energieeffizienz).
                try? await Task.sleep(for: interval, tolerance: interval / 4)
                guard !Task.isCancelled, let self else { break }
                self.refreshStatus()
            }
        }
    }
    
    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }
    
    func refreshStatus() {
        if diagnosticsVisible && !isPreview { systemDiagnostics = systemReader.read() }
        configRefresh?()
        // Bei jeder Aktualisierung erneuern: Der Bedarf verfällt im Dienst nach 90 Sekunden.
        if showsSoCPower { demandSoCPower() }
        // Der Energiefluss liest die IORegistry. Sichtbare Ansichten erneuern ihn laufend; im
        // Hintergrund nur, wenn er veraltet ist, weil die Auffälligkeitsprüfung alte Werte verwirft.
        if isForeground || powerFlow?.isFresh() != true { self.powerFlow = reader() }
        let statusPath = BGPaths.status
        let fileManager = FileManager.default
        
        guard fileManager.fileExists(atPath: statusPath) else {
            if isDaemonActive { self.isDaemonActive = false }
            return
        }
        
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: statusPath))
            let decoded = try BGJSON.decoder().decode(BGStatus.self, from: data)
            if self.status != decoded { self.status = decoded }
            
            let age = Date().timeIntervalSince(decoded.updatedAt)
            let active = age >= -5.0 && age <= 60.0
            if isDaemonActive != active { self.isDaemonActive = active }
            
            if active { onFreshStatus?(decoded) }

            if active, let config = configProvider?() {
                NotificationManager.shared.checkNotifications(status: decoded, config: config)
                NotificationManager.shared.checkAnomalies(status: decoded, config: config, powerFlow: powerFlow)
            }
        } catch {
            if isDaemonActive { self.isDaemonActive = false }
        }
    }
    
    static var preview: StatusStore {
        let store = StatusStore(startImmediately: false, reader: { nil }, postSoCDemand: {})
        store.isPreview = true
        let now = Date()
        store.systemDiagnostics = BGSystemSnapshot(sampledAt: now, thermalState: .nominal,
            measurements: BGBatteryMeasurements(values: [
                BGMeasurement(.cpuLoad, value: 14, source: .machCPU, sampledAt: now, quality: .derived),
                BGMeasurement(.memoryUsed, value: 6_000_000_000, source: .machMemory, sampledAt: now, quality: .derived),
                BGMeasurement(.memoryTotal, value: 16_000_000_000, source: .machMemory, sampledAt: now),
                BGMeasurement(.swapUsed, value: 0, source: .swapUsage, sampledAt: now),
                BGMeasurement(.volumeAvailable, value: 220_000_000_000, source: .volumeCapacity, sampledAt: now),
                BGMeasurement(.volumeTotal, value: 500_000_000_000, source: .volumeCapacity, sampledAt: now)
            ]), modelIdentifier: "MacBookPro18,3")
        store.powerFlow = BGPowerFlowSample(
            inputWatts: 12,
            batteryWatts: 0,
            adapterRatedWatts: 65,
            hardwarePercent: 77.6
        )
        var s = BGStatus()
        s.nativeChargeLimit = 100
        s.effectiveLowerLimit = 75
        s.effectiveUpperLimit = 80
        s.externalDisplayConnected = false
        s.lidClosed = false
        s.adapterDisconnectAllowed = true
        s.desktopProfileActive = false
        s.smcKeysDetected = ["CHTE"]
        s.capabilities = BGCapabilities(smcKeys: ["CHTE", "CHIE", "ACLC"], firmwareVersion: "20457.1.29",
            macOSVersion: "27.0.0", systemChargeLimits: [80, 85, 90, 95, 100], highPowerMode: false)
        s.appleCalibrationActive = false
        s.socPower = BGSoCPower(sampledAt: now, cpuWatts: 2.4, gpuWatts: 0.3, aneWatts: 0)
        s.percent = 78
        s.pluggedIn = true
        s.isChargingHardware = false
        s.state = .holding
        s.temperatureCelsius = 31.4
        s.cycleCount = 142
        s.healthPercent = 96
        s.maxCapacityMah = 4800
        s.designCapacityMah = 5000
        s.watts = 0
        s.daemonVersion = AppVersion.requiredDaemon
        s.updatedAt = Date()
        s.message = L("Dein Akku bleibt im Ladebereich von 75–80 %.")
        store.status = s
        store.isDaemonActive = true
        return store
    }
}

extension BGStatus {
    static var unavailable: BGStatus {
        var s = BGStatus()
        s.daemonVersion = "–"
        s.updatedAt = Date.distantPast
        s.message = L("Keine aktuellen Messwerte verfügbar")
        return s
    }
}
