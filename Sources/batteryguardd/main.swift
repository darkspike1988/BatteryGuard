import Foundation
import BatteryGuardShared
import IOKit.ps
import IOKit.pwr_mgt
import CoreGraphics
#if canImport(notify)
import notify
#endif

final class DaemonRunner: @unchecked Sendable {
    private let controller: BatteryController
    private let dryRun: Bool
    private let isOnce: Bool
    private var detectedSMCKeys: [String] = []
    private var capabilities: BGCapabilities?
    private var capabilityChange: BGCapabilityChange?
    private var appleCalibration: (value: Bool?, readAt: TimeInterval)?
    private var sleeping = false
    private var powerConnection: io_connect_t = 0
    private var powerPort: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private let configServer = ConfigServer()
    private let wakeUntilLimit = WakeUntilLimitGuard()
    private let clamshellSleep = ClamshellSleepGuard()
    private let powerMode = PowerModeController()
    private let socPower = SoCPowerMonitor()
    private let dischargeSleep = DischargeSleepGuard()
    private var configurationNotice: String?
    private var adapterFlaps = BGAdapterFlapCounter()
    private var lastDecisionAdapterConnected = true
    private var watchdog: TickWatchdog?
    private var watchdogTimer: DispatchSourceTimer?

    public init(controller: BatteryController = BatteryController(), dryRun: Bool = false, isOnce: Bool = false) {
        self.controller = controller
        self.dryRun = dryRun
        self.isOnce = isOnce
        controller.smc.allowsWriteProbe = !dryRun
    }

    private let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private func timestamp() -> String {
        timestampFormatter.string(from: Date())
    }

    private func log(_ message: String) {
        if !isOnce {
            print("[\(timestamp())] [batteryguardd] \(message)")
            fflush(stdout)
        }
    }

    private func logStderr(_ message: String) {
        fputs("[\(timestamp())] [batteryguardd] \(message)\n", stderr)
        fflush(stderr)
    }

    func ensureEnvironment() {
        guard !dryRun else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: BGPaths.directory) {
            do {
                try fm.createDirectory(atPath: BGPaths.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
                chmod(BGPaths.directory, 0o755)
                log("Verzeichnis \(BGPaths.directory) erstellt (0755).")
            } catch {
                if !isOnce {
                    logStderr("Hinweis: Konnte Verzeichnis \(BGPaths.directory) nicht anlegen: \(error.localizedDescription)")
                }
            }
        }

        if !fm.fileExists(atPath: BGPaths.config) {
            let defaultConfig = BGConfig().sanitized()
            if let data = try? BGJSON.encoder().encode(defaultConfig) {
                do {
                    try data.write(to: URL(fileURLWithPath: BGPaths.config), options: .atomic)
                    chmod(BGPaths.config, 0o644)
                    log("Standardkonfiguration \(BGPaths.config) angelegt (0644).")
                } catch {
                    if !isOnce {
                        logStderr("Hinweis: Konnte Konfigurationsdatei \(BGPaths.config) nicht schreiben: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func loadConfig() -> BGConfig {
        do { return try BGConfigFile.read(at: URL(fileURLWithPath: BGPaths.config)) }
        catch where BGConfigRecovery.isContentError(error) {
            if !dryRun {
                do {
                    let recovery = try BGConfigRecovery.prepare()
                    configurationNotice = recovery.message
                    if let message = recovery.message { log(message) }
                    return try BGConfigFile.read(at: URL(fileURLWithPath: BGPaths.config))
                } catch { logStderr("Einstellungen konnten nicht wiederhergestellt werden: \(error.localizedDescription)") }
            }
        } catch { logStderr("Einstellungen nicht lesbar: \(error.localizedDescription)") }
            var fallback = BGConfig()
            fallback.enabled = false
            return fallback.sanitized()
    }

    func writeStatus(_ status: BGStatus) {
        guard !dryRun else { return }
        guard let data = try? BGJSON.encoder().encode(status) else { return }
        do {
            try data.write(to: URL(fileURLWithPath: BGPaths.status), options: .atomic)
            chmod(BGPaths.status, 0o644)
            #if canImport(notify)
            // Die App liest den Status sofort statt in kurzen Abständen nachzufragen.
            _ = notify_post(BGPaths.statusNotification)
            #endif
        } catch {
            if !isOnce {
                logStderr("Hinweis: Konnte status.json nicht schreiben: \(error.localizedDescription)")
            }
        }
    }

    func resetChargeToFullOnceInConfig(snapshot: BGConfig, at now: Date) {
        guard !dryRun else { return }
        do {
            try BGConfigFile.update(at: URL(fileURLWithPath: BGPaths.config)) { cfg in
                cfg = BGChargeCompletion.applying(snapshot: snapshot, to: cfg, at: now)
            }
            log("Volllade-Anforderung zurückgesetzt.")
        } catch {
            logStderr("Volllade-Anforderung konnte nicht zurückgesetzt werden: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func tick() -> BGStatus {
        // Jede Rückkehr zählt, auch die im Schlaf: Nur ein hängender Durchlauf darf den Wächter auslösen.
        defer { watchdog?.beat(now: ProcessInfo.processInfo.systemUptime) }
        guard !sleeping else { return BGStatus() }
        if !dryRun {
            do {
                let url = URL(fileURLWithPath: BGPaths.config)
                let snapshot = try BGConfigFile.read(at: url)
                if ScheduleRunner.needsEvaluation(config: snapshot, now: Date()) {
                    try BGConfigFile.update(at: url) { latest in
                        latest = ScheduleRunner.evaluate(config: latest, now: Date(),
                            context: ConfigServer.currentSpecialContext(for: latest))
                    }
                }
            } catch { logStderr("Zeitplan konnte nicht ausgewertet werden: \(error.localizedDescription)") }
        }
        let managedPolicy = BGManagedPolicy.load()
        let storedConfig = managedPolicy.map { $0.apply(to: loadConfig()) } ?? loadConfig()
        let now = Date()
        let desktop = DesktopEnvironment.snapshot()
        let desktopProfile = BGDesktopProfileRule.resolve(config: storedConfig,
                                                          externalDisplay: desktop.externalDisplayConnected,
                                                          now: now)
        let config = desktopProfile.config
        let battery = BatteryReader.read(smcClient: controller.smc)

        let decision = controller.step(
            config: config,
            battery: battery,
            dryRun: dryRun,
            desktop: desktop,
            logger: { [weak self] msg in
                self?.log(msg)
            }
        )

        if !dryRun {
            wakeUntilLimit.reconcile(config: config, battery: battery, now: now,
                controlSupported: (controller.smc.hasChargeControl || decision.systemChargeLimit != nil
                    || decision.releasesSystemLimit) && decision.state != .unsupported)
        }
        dischargeSleep.reconcile(config: config, state: decision.state, now: now, dryRun: dryRun)
        if !isOnce {
            powerMode.reconcile(config: config, dryRun: dryRun,
                                logger: { [weak self] msg in self?.log(msg) })
        }

        if !dryRun, let snapshot = storedConfig.specialChargePlan,
           decision.completedSpecialRequestID != nil || decision.updatedSpecialPlan != nil {
            do {
                try BGConfigFile.update(at: URL(fileURLWithPath: BGPaths.config)) { latest in
                    SpecialControllerPersistence.apply(snapshot: snapshot, decision: decision, to: &latest)
                }
            } catch { logStderr("Sonderaktion konnte nicht aktualisiert werden: \(error.localizedDescription)") }
        }

        if decision.resetChargeToFullOnce {
            resetChargeToFullOnceInConfig(snapshot: storedConfig, at: now)
        }

        // Selbst ausgelöste Trennungen (aktives Entladen) sind keine Wackelkontakte.
        let selfInitiated = !decision.adapterConnected || !lastDecisionAdapterConnected
        lastDecisionAdapterConnected = decision.adapterConnected
        let reconnects = adapterFlaps.observe(pluggedIn: battery.pluggedIn, selfInitiated: selfInitiated, at: now)

        let effective = config.effective(at: now)
        var status = BGStatus()
        status.measurements = battery.measurements
        status.nativeChargeLimit = controller.smc.readNativeChargeLimit()
        status.effectiveLowerLimit = effective.lowerLimit
        // Ist das Limit freigegeben, gilt das eigene macOS-Limit des Nutzers, nicht das Profil.
        status.effectiveUpperLimit = decision.releasesSystemLimit ? controller.systemLimit.currentLimit() ?? 100
            : decision.effectiveTargetPercent ?? decision.systemChargeLimit ?? (effective.chargeToFullOnce ? 100 : effective.upperLimit)
        status.externalDisplayConnected = desktop.externalDisplayConnected
        status.lidClosed = desktop.lidClosed
        status.adapterDisconnectAllowed = desktop.allowsAdapterDisconnect
        status.desktopProfileActive = desktopProfile.active
        status.percent = battery.percent
        status.percentAvailable = battery.percentAvailable
        status.externalPowerAvailable = battery.externalPowerAvailable
        status.awakeUntilLimitActive = wakeUntilLimit.isActive
        if !isOnce {
            clamshellSleep.reconcile(wanted: config.keepAwakeWhenLidClosed && wakeUntilLimit.isActive,
                                     pluggedIn: battery.pluggedIn || decision.adapterConnected == false,
                                     lidClosed: desktop.lidClosed, externalDisplay: desktop.externalDisplayConnected,
                                     dryRun: dryRun, logger: { [weak self] in self?.log($0) })
        }
        status.highPowerModeSupported = powerMode.highPowerModeSupported
        if !isOnce && !dryRun { socPower.refreshIfDue() }
        status.socPower = socPower.fresh()
        status.capabilities = capabilities
        status.managedPolicy = managedPolicy
        status.capabilityChange = capabilityChange
        status.appleCalibrationActive = currentAppleCalibration()
        let systemLimits = controller.systemLimit.availableLimits()
        status.systemChargeLimits = systemLimits
        status.systemChargeLimit = systemLimits.isEmpty ? nil : controller.systemLimit.currentLimit()
        status.pluggedIn = battery.pluggedIn
        status.isChargingHardware = battery.isCharging
        status.state = decision.state
        status.temperatureCelsius = battery.temperatureCelsius
        status.cycleCount = battery.cycleCount
        status.healthPercent = battery.healthPercent
        status.watts = battery.watts
        status.voltage = battery.voltage
        status.amperage = battery.amperage
        status.timeRemainingMinutes = battery.timeRemainingMinutes
        status.maxCapacityMah = battery.maxCapacityMah
        status.designCapacityMah = battery.designCapacityMah
        status.smcKeysDetected = detectedSMCKeys
        status.chargeCapability = controller.smc.chargeCapability()
        status.adapterReconnectsLastHour = reconnects
        status.daemonVersion = BGVersion.current
        status.updatedAt = Date()
        status.configurationNotice = configurationNotice
        status.message = storedConfig.isPaused(at: now) && decision.state != .unsupported
            ? "Schutz pausiert bis " + (storedConfig.pauseUntil?.formatted(date: .omitted, time: .shortened) ?? "")
            : decision.message

        if let wakeError = wakeUntilLimit.message {
            status.message = [status.message, wakeError].compactMap { $0 }.joined(separator: " · ")
        }

        // Erst hier: Energiemodi und Schlafsperre sind oben in diesem Durchlauf abgeglichen.
        status.releasedAll = BGRelease.releasedAll(decision: decision, powerMode: powerMode)

        writeStatus(status)
        return status
    }

    func runOnce() {
        defer { wakeUntilLimit.release() }
        ensureEnvironment()


        detectedSMCKeys = controller.smc.detectSupportedKeys()
        refreshCapabilities()
        let status = tick()

        if let data = try? BGJSON.encoder().encode(status),
           let jsonString = String(data: data, encoding: .utf8) {
            print(jsonString)
        }
    }

    /// Erkennt Firmware- und Fähigkeitsänderungen gegenüber dem letzten Dienststart.
    private func refreshCapabilities() {
        let keys = detectedSMCKeys + (controller.smc.keyExists("ACLC") ? ["ACLC"] : [])
        let current = BGCapabilities(smcKeys: keys, firmwareVersion: PlatformInfo.firmwareVersion(),
            macOSVersion: PlatformInfo.macOSVersion(), systemChargeLimits: controller.systemLimit.availableLimits(),
            highPowerMode: powerMode.highPowerModeSupported)
        capabilities = current
        guard !dryRun && !isOnce, let change = PlatformInfo.recordCapabilities(current) else { return }
        capabilityChange = change
        log("Fähigkeiten geändert: " + change.changes.joined(separator: "; "))
    }

    /// Apples Kalibrierungszustand höchstens alle fünf Minuten abfragen.
    private func currentAppleCalibration() -> Bool? {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let cached = appleCalibration, uptime - cached.readAt < 300 { return cached.value }
        let value = PlatformInfo.appleCalibrationActive()
        if value == true && appleCalibration?.value != true { log("macOS kalibriert den Akku; das Ladelimit ist vorübergehend ausgesetzt.") }
        appleCalibration = (value, uptime)
        return value
    }

    private func registerSleepWakeNotifications() {
        let callback: IOServiceInterestCallback = { context, _, message, argument in
            guard let context else { return }
            let runner = Unmanaged<DaemonRunner>.fromOpaque(context).takeUnretainedValue()
            switch message {
            case 0xe0000270 /* kIOMessageCanSystemSleep, IOMessage.h */:
                IOAllowPowerChange(runner.powerConnection, Int(bitPattern: argument))
            case 0xe0000280 /* kIOMessageSystemWillSleep */:
                runner.sleeping = true
                runner.wakeUntilLimit.release()
                runner.clamshellSleep.release(dryRun: runner.dryRun, logger: { runner.log($0) })
                runner.dischargeSleep.release()
                runner.controller.prepareForSleep(config: (BGManagedPolicy.load().map { $0.apply(to: runner.loadConfig()) } ?? runner.loadConfig()).sanitized(), battery: BatteryReader.read(smcClient: runner.controller.smc),
                                                  dryRun: runner.dryRun, logger: { runner.log($0) })
                IOAllowPowerChange(runner.powerConnection, Int(bitPattern: argument))
            case 0xe0000300 /* kIOMessageSystemHasPoweredOn */:
                // Firmware may have changed SMC registers while asleep. Forget all cached writes.
                runner.controller.invalidateHardwareCache()
                runner.sleeping = false
                runner.log("Aufgewacht: Konfiguration und Hardware werden neu geprüft.")
                runner.tick()
            default: break
            }
        }
        powerConnection = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(),
                                                   &powerPort, callback, &powerNotifier)
        if powerConnection != 0, let port = powerPort,
           let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
            log("Schlaf-/Aufwachbenachrichtigungen registriert.")
        } else {
            logStderr("Schlaf-/Aufwachbenachrichtigungen konnten nicht registriert werden.")
        }
    }

    private func registerDisplayNotifications() {
        let callback: CGDisplayReconfigurationCallBack = { _, flags, context in
            guard !flags.contains(.beginConfigurationFlag), let context else { return }
            let runner = Unmanaged<DaemonRunner>.fromOpaque(context).takeUnretainedValue()
            // CoreGraphics may call from another thread. Serialize with power events
            // and timer ticks, and query displays after reconfiguration has completed.
            DispatchQueue.main.async { [weak runner] in
                guard let runner else { return }
                runner.log("Monitor-Konfiguration geändert – prüfe Netzteil-/Deckelschutz.")
                runner.tick()
            }
        }
        let result = CGDisplayRegisterReconfigurationCallback(callback, Unmanaged.passUnretained(self).toOpaque())
        if result == .success {
            log("Monitor-Benachrichtigungen registriert.")
        } else {
            logStderr("Monitor-Benachrichtigungen nicht verfügbar; regelmäßige Prüfung bleibt aktiv.")
        }
    }

    /// Die App meldet, dass die SoC-Leistung angezeigt wird. Gab es keinen frischen Wert, wird er
    /// gleich nach der Messung veröffentlicht; die 30-Sekunden-Sperre verhindert eine Schleife.
    private func registerSoCDemandNotifications() {
        #if canImport(notify)
        var token: Int32 = 0
        let result = notify_register_dispatch(BGPaths.socDemandNotification, &token, .main) { [weak self] _ in
            guard let self else { return }
            self.socPower.noteDemand()
            self.socPower.refreshIfDue(onFreshValue: { [weak self] in
                DispatchQueue.main.async { _ = self?.tick() }
            })
        }
        if result != UInt32(NOTIFY_STATUS_OK) {
            logStderr("Anfragen zur SoC-Leistung können nicht empfangen werden; sie wird nicht gemessen.")
        }
        #endif
    }

    /// Wächter gegen eine hängende Regelschleife. Er läuft auf einer eigenen Warteschlange, weil der
    /// Hauptthread hängen kann.
    private func startWatchdog() {
        let watchdog = TickWatchdog(now: ProcessInfo.processInfo.systemUptime)
        self.watchdog = watchdog
        let dryRun = self.dryRun
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.batteryguard.watchdog"))
        // `deadline`, nicht `wallDeadline`: Auch der Timer steht im Schlaf still.
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler {
            guard watchdog.isStalled(now: ProcessInfo.processInfo.systemUptime) else { return }
            // `_exit` leert keine Puffer und wartet so auf keine Sperre des hängenden Threads.
            StallRecovery.run(restore: { DaemonRunner.restoreAfterStall(dryRun: dryRun) },
                              deadline: 10, exit: { _exit($0) })
        }
        timer.resume()
        watchdogTimer = timer
    }

    /// Wiederherstellung an allen Sperren des hängenden Threads vorbei: neuer `SMCClient` statt `.shared`,
    /// ohne `BatteryController` und mit eigenem `ClamshellSleepGuard`.
    private static func restoreAfterStall(dryRun: Bool) {
        StallRecovery.restoreHardware(dryRun: dryRun, hardware: {
            let smc = SMCClient()
            return smc.open() ? smc : nil
        }, sleepGuard: ClamshellSleepGuard(), report: { message in
            // `write` statt `fputs`: Die stdio-Sperre kann beim hängenden Thread liegen.
            let line = "[\(ISO8601DateFormatter().string(from: Date()))] [batteryguardd] Wächter: \(message)\n"
            _ = line.withCString { write(STDERR_FILENO, $0, strlen($0)) }
        })
    }

    func startDaemon() {
        // Der Wächter läuft vom Start an: Auch ein Hänger in PowerUI oder pmset vor dem ersten Durchlauf
        // führt zum Neustart. Start und erster Durchlauf teilen sich die 300 s wacher Zeit; üblich sind Sekunden.
        startWatchdog()
        log("batteryguardd gestartet (dryRun: \(dryRun)).")
        // Vor allem, was hängen kann: Die Schlafsperre eines früheren Laufs darf nicht bestehen bleiben.
        if !dryRun { clamshellSleep.recoverAfterCrash(logger: { [weak self] in self?.log($0) }) }
        ensureEnvironment()

        if !dryRun {
            do {
                let recovery = try BGConfigRecovery.prepare()
                configurationNotice = recovery.message
                if let message = recovery.message { log(message) }
                try configServer.start()
                log("Sicherer Einstellungsdienst registriert.")
            } catch {
                configurationNotice = "Einstellungsdienst nicht verfügbar. Bitte den Dienst aktualisieren oder neu einrichten."
                logStderr(configurationNotice! + " " + error.localizedDescription)
            }
        }

        detectedSMCKeys = controller.smc.detectSupportedKeys()
        log("Erkannte SMC-Schlüssel: \(detectedSMCKeys.isEmpty ? "keine" : detectedSMCKeys.joined(separator: ", "))")
        refreshCapabilities()
        let capability = controller.smc.chargeCapability()
        log("Fähigkeitstest: " + capability.keys.sorted { $0.key < $1.key }
            .filter { $0.value != .absent }.map { "\($0.key)=\($0.value.rawValue)" }.joined(separator: ", "))
        if capability.chargeInhibitBlockedByFirmware {
            log("Ladesperre von der Firmware gesperrt (ab macOS 27) – macOS-Ladelimit übernimmt.")
        }
        if !controller.smc.hasChargeControl {
            log(controller.smc.hasDischargeControl
                ? "SMC-Ladesperre nicht vorhanden – macOS hält das Ladelimit; Netzteil-Schalter nur für Sonderaktionen."
                : "WARNUNG: Keine unterstützte Ladesteuerung vorhanden.")
        }

        // Failsafe bei SIGTERM / SIGINT: Normalbetrieb wiederherstellen
        let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigtermSource.setEventHandler { [weak self] in
            guard let self = self else { exit(0) }
            self.log("SIGTERM empfangen - Failsafe: Normalbetrieb wird wiederhergestellt...")
            self.configServer.stop()
            self.wakeUntilLimit.release()
            self.clamshellSleep.release(dryRun: self.dryRun, logger: { self.log($0) })
            if !self.dryRun { self.controller.restoreNormal(logger: { self.log($0) }) }
            exit(0)
        }
        signal(SIGTERM, SIG_IGN)
        sigtermSource.resume()

        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigintSource.setEventHandler { [weak self] in
            guard let self = self else { exit(0) }
            self.log("SIGINT empfangen - Failsafe: Normalbetrieb wird wiederhergestellt...")
            self.configServer.stop()
            self.wakeUntilLimit.release()
            self.clamshellSleep.release(dryRun: self.dryRun, logger: { self.log($0) })
            if !self.dryRun { self.controller.restoreNormal(logger: { self.log($0) }) }
            exit(0)
        }
        signal(SIGINT, SIG_IGN)
        sigintSource.resume()

        registerSleepWakeNotifications()
        registerDisplayNotifications()
        if !dryRun { registerSoCDemandNotifications() }

        // Initialer Tick
        tick()

        // Timer alle 20 Sekunden
        let timer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // Toleranz lässt macOS Aufwachvorgänge bündeln; Netzteil- und Schlafereignisse
        // lösen ohnehin sofort einen Durchlauf aus.
        timer.tolerance = 5
        RunLoop.current.add(timer, forMode: .default)

        // Sofortige Reaktion auf Netzteil-/Akku-Änderung via IOPSNotificationCreateRunLoopSource
        let powerCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
            guard let context = context else { return }
            let runner = Unmanaged<DaemonRunner>.fromOpaque(context).takeUnretainedValue()
            runner.log("Stromquellen-Änderung erkannt - führe sofortigen Tick aus.")
            runner.tick()
        }

        if let runLoopSource = IOPSNotificationCreateRunLoopSource(
            powerCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .defaultMode)
            log("IOPS-Benachrichtigungen erfolgreich registriert.")
        }

        RunLoop.current.run()
    }
}

// MARK: - Entry Point

let args = ProcessInfo.processInfo.arguments

if let option = BGDaemonArguments.unknownOption(in: args) {
    fputs("Unbekannte Option: \(option)\n\(BGDaemonArguments.usage)\n", stderr)
    exit(64)
} else if args.contains("--check-config-service") {
    do {
        _ = try BGConfigClient.read()
        print("Sicherer Einstellungsdienst erreichbar; Benutzerprüfung erfolgreich.")
        exit(0)
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
} else if args.contains("--restore-system-limit") {
    // Für die Deinstallation: Apples ursprüngliches Ladelimit wiederherstellen.
    let restored = SystemChargeLimitController().restoreOriginal(dryRun: false, logger: { print($0) })
    exit(restored ? 0 : 1)
} else if args.contains("--dump-keys") {
    // Diagnose: alle (oder per Präfix gefilterte) SMC-Keys ausgeben, nur lesend.
    let prefixes = args.drop(while: { $0 != "--dump-keys" }).dropFirst().filter { !$0.hasPrefix("--") }
    let smc = SMCClient.shared
    guard smc.open() else { print("AppleSMC nicht erreichbar"); exit(1) }
    for k in smc.listAllKeys(prefixes: Array(prefixes)) {
        let hex = k.bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        print("\(k.key)  \(k.type)  \(k.size)  [\(hex)]")
    }
    exit(0)
} else if args.contains("--once") {

    let runner = DaemonRunner(dryRun: true, isOnce: true)
    runner.runOnce()
    exit(0)
} else if args.contains("--restore") {
    let smc = SMCClient.shared
    let restored = BGDaemonRestore.run(hardware: smc.open() ? smc : nil, sleepGuard: ClamshellSleepGuard(),
        powerMode: PowerModeController(), log: { print($0) }, warn: { fputs("\($0)\n", stderr) })
    guard restored else {
        fputs("Normalbetrieb konnte nicht vollständig wiederhergestellt werden.\n", stderr)
        exit(1)
    }
    let iso = ISO8601DateFormatter().string(from: Date())
    print("[\(iso)] [batteryguardd] Normalbetrieb wiederhergestellt (Laden an, Adapter an).")
    exit(0)
} else {
    let dryRun = args.contains("--dry-run")
    guard dryRun || geteuid() == 0 else {
        fputs("Der Hintergrunddienst benötigt Root-Rechte. Für lesende Diagnose --once verwenden.\n", stderr)
        exit(1)
    }
    let runner = DaemonRunner(dryRun: dryRun, isOnce: false)
    runner.startDaemon()
}
