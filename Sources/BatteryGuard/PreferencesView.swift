import SwiftUI
import AppKit
import UserNotifications
import UniformTypeIdentifiers
import BatteryGuardShared

struct PreferencesView: View {
    @Bindable var statusStore: StatusStore
    @Bindable var configStore: ConfigStore
    @Bindable var services: ServiceManager
    var updates: UpdateStore? = nil
    var api: LocalAPIStore? = nil
    @Bindable private var presence = AppPresence.shared
    @Environment(\.openWindow) private var openWindow
    @State private var confirmUninstall = false
    @State private var confirmNormalOperation = false
    @State private var conflictingTools: [String] = []
    @State private var diagnosticsError: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationAuthorization: UNAuthorizationStatus?
    @State private var notificationAlertsEnabled = false
    @State private var requestingNotifications = false
    @State private var notificationError: String?
    @AppStorage("bg.notifyLow") private var notifyLow = true
    @AppStorage(LowBatteryWarningPolicy.userDefaultsKey) private var lowBatteryThreshold = LowBatteryWarningPolicy.defaultThreshold
    @AppStorage("bg.notifyLimit") private var notifyLimit = false
    @AppStorage("bg.notifyHeat") private var notifyHeat = true
    @AppStorage("bg.notifyCalibration") private var notifyCalibration = true
    @AppStorage("bg.notifyWeekly") private var notifyWeekly = false
    @AppStorage("bg.notifyHealth") private var notifyHealth = true
    @AppStorage("bg.notifyAnomalies") private var notifyAnomalies = true
    @AppStorage(SleepReportStore.notifyKey) private var notifySleepDrain = true
    @AppStorage("bg.healthThreshold") private var healthThreshold = 80
    @AppStorage(MenuBarIconStyle.appStorageKey) private var menuBarIconStyle: MenuBarIconStyle = .ring
    @AppStorage("bg.menuBarDisplay") private var menuBarDisplay: MenuBarDisplayMode = .percent
    @AppStorage(MenuBarExtraItem.appStorageKey) private var menuBarExtras = ""
    @AppStorage("bg.menuBarDisplayOnBattery") private var menuBarDisplayOnBattery = ""
    @AppStorage("bg.showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage(AppearancePreference.appStorageKey) private var appearance: AppearancePreference = .system
    @AppStorage(AccentPreference.appStorageKey) private var accent: AccentPreference = .system
    @AppStorage("bg.runtimeWindow") private var runtimeWindow = 15
    @AppStorage(HistoryKeyStore.preferenceKey) private var encryptHistory = false
    @AppStorage(LidLockGuard.appStorageKey) private var lockScreenWhenLidClosed = false
    @State private var chimeMuted = PowerChimeSetting.isMuted
    @AppStorage(GlobalHotKeys.appStorageKey) private var globalHotKeys = false
    @AppStorage(AppDelegate.trustURLCommandsKey) private var trustURLCommands = false

    @AppStorage("bg.menuShowTemperature") private var menuShowTemperature = false
    @AppStorage("bg.menuShowPower") private var menuShowPower = false
    @AppStorage("bg.menuShowHealth") private var menuShowHealth = false
    @AppStorage("bg.menuShowPowerFlow") private var menuShowPowerFlow = false
    @AppStorage("bg.menuCardOrder") private var menuCardOrder = MenuCardLayout.defaultRawOrder
    @AppStorage("bg.menuShowNextTask") private var menuShowNextTask = false
    @AppStorage("bg.menuShowHistory") private var menuShowHistory = false
    @AppStorage("bg.menuCardsCompact") private var menuCardsCompact = false

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "B-Guard-Diagnose.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let report = DiagnosticsExport.build(config: configStore.config, status: statusStore.status,
                daemonActive: statusStore.isDaemonActive, apiEnabled: api?.enabled ?? false,
                controlAllowed: api?.allowsControl ?? false)
            try DiagnosticsExport.write(report, to: url)
            diagnosticsError = nil
        } catch { diagnosticsError = error.localizedDescription }
    }

    private var isManagedLocked: Bool { statusStore.status.managedPolicy?.lockSettings == true }
    private var canConfigure: Bool { configStore.config.mode != .native && configStore.config.mode != .direct && !isManagedLocked }
    private var powerModeRulesOverlap: Bool {
        let low = configStore.config.lowPowerModeRule, high = configStore.config.highPowerModeRule
        return (low.appliesOnBattery && high.appliesOnBattery) || (low.appliesOnAdapter && high.appliesOnAdapter)
    }

    /// Für den Knopf und das Entfernen: speichern und auf die Bestätigung des Dienstes warten.
    private func confirmNormalOperationByDaemon() async -> String? {
        await ServiceManager.confirmNormalOperation(
            daemonOutdated: statusStore.daemonNeedsUpdate,
            switchedOff: ServiceManager.bundledDaemon?.status == .requiresApproval,
            apply: { configStore.restoreNormalOperation(policy: statusStore.status.managedPolicy) },
            status: { statusStore.refreshStatus(); return statusStore.status })
    }

    private var isRestoringNormalOperation: Bool { services.normalOperation == .running }

    var body: some View {
        Form {
            if let policy = statusStore.status.managedPolicy {
                Section { ManagedPolicyBanner(policy: policy) }
            }
            if !conflictingTools.isEmpty {
                Section { ConflictingToolsBanner(tools: conflictingTools) }
            }
            Section {
                Picker("Ladesteuerung", selection: $configStore.config.mode) {
                    Text("Automatisch").tag(BGMode.auto)
                    Text("macOS · nur beobachten").tag(BGMode.native)
                    if !(statusStore.status.systemChargeLimits ?? []).isEmpty || configStore.config.mode == .systemLimit {
                        Text("macOS-Limit · natives Ladelimit setzen").tag(BGMode.systemLimit)
                    }
                    if configStore.config.mode == .direct { Text("Direkt · nicht verfügbar").tag(BGMode.direct) }
                }
                if let limit = statusStore.status.nativeChargeLimit, statusStore.isDaemonActive {
                    LabeledContent("Erkanntes macOS-Limit", value: "\(limit) %")
                }
                Text(configStore.config.mode.localizedDescription).font(.caption).foregroundStyle(.secondary)
                if configStore.config.mode == .auto, !(statusStore.status.systemChargeLimits ?? []).isEmpty,
                   !statusStore.status.smcKeysDetected.contains(where: { ["CHTE", "CH0B", "CH0C"].contains($0) }) {
                    Text("Dieser Mac hat keine separate SMC-Ladesperre. „macOS-Limit“ hält dein Profil auch bei externem Monitor und geschlossenem Deckel ein, allerdings nur in den Stufen 80–100 %.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if configStore.config.mode == .systemLimit {
                    Toggle("Ziele unter 80 % als macOS-Limit setzen (experimentell)", isOn: $configStore.config.allowLimitsBelowSystemMinimum)
                    Text("Setzt zum Beispiel 60 % direkt als macOS-Limit. Die Firmware hält den Wert wie jede Stufe, auch im Schlaf und ohne laufende App; das Netzteil bleibt verbunden. Liegt der Akku darüber, entlädt macOS am Netzteil bis zum Ziel. Hitze- und Kälteschutz halten dann den aktuellen Ladestand. Der Weg ist nicht von Apple dokumentiert; Hardware-Abnahme steht aus.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if configStore.config.mode == .native {
                    Button("macOS-Batterieeinstellungen öffnen") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.battery")!)
                    }
                } else {
                    Toggle("Ladeschutz aktiv", isOn: $configStore.config.enabled)
                    Stepper(L("Laden ab %lld %%", configStore.config.lowerLimit), value: $configStore.config.lowerLimit,
                            in: 5...min(95, configStore.config.upperLimit - 1))
                    Stepper(L("Stoppen bei %lld %%", configStore.config.upperLimit), value: $configStore.config.upperLimit,
                            in: max(20, configStore.config.lowerLimit + 1)...100)
                    Text("Die untere Grenze bestimmt, ab wann wieder geladen wird. Ohne separate Ladesperre hält macOS das Ladelimit.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Ladebereich") }
            .disabled(isManagedLocked)

            Section {
                Button("Alles auf Normalbetrieb …") { confirmNormalOperation = true }
                    .disabled(statusStore.daemonNeedsUpdate || services.isBusy || isRestoringNormalOperation)
                    .confirmationDialog("Alles auf Normalbetrieb?", isPresented: $confirmNormalOperation, titleVisibility: .visible) {
                        Button("Alles auf Normalbetrieb", role: .destructive) {
                            Task { await services.performNormalOperation { await confirmNormalOperationByDaemon() } }
                        }
                        Button("Abbrechen", role: .cancel) {}
                    } message: {
                        Text("Schaltet den Schutz aus, hebt Sonderaktionen und Energiesparregeln auf und deaktiviert alle Zeitpläne. macOS lädt dann wie ohne B-Guard; dein eigenes Ladelimit wird wiederhergestellt.")
                    }
                if statusStore.daemonNeedsUpdate {
                    Text("Bitte zuerst den Hintergrunddienst aktualisieren.").font(.caption).foregroundStyle(.secondary)
                }
                switch services.normalOperation {
                case .running:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Wird übernommen …").font(.caption).foregroundStyle(.secondary)
                    }
                case .confirmed:
                    Text("Normalbetrieb bestätigt: Schutz aus, alle Zeitpläne deaktiviert.")
                        .font(.caption).foregroundStyle(.secondary)
                case .failed(let reason):
                    Text(reason).font(.caption).foregroundStyle(.orange)
                case nil:
                    EmptyView()
                }
            } header: { Text("Normalbetrieb") }

            Section {
                Toggle("Bei Wärme das Laden pausieren", isOn: Binding(
                    get: { configStore.config.heatProtectionCelsius > 0 },
                    set: { configStore.config.heatProtectionCelsius = $0 ? 40 : 0 }
                ))
                if configStore.config.heatProtectionCelsius > 0 {
                    Stepper("Temperaturgrenze \(configStore.config.heatProtectionCelsius) °C",
                            value: $configStore.config.heatProtectionCelsius, in: 30...50)
                }
                Toggle("Oberhalb des Limits aktiv entladen", isOn: $configStore.config.activeDischargeAboveUpper)
                Text("Aktives Entladen trennt das Netzteil softwareseitig, bis das Limit erreicht ist. Hitzeschutz bleibt beim Vollladen aktiv, während einer Schutzpause jedoch ausgesetzt.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("MagSafe-LED", selection: $configStore.config.magsafeLedMode) {
                    Text("macOS steuert").tag(BGMagSafeLEDMode.system)
                    Text("Ladezustand anzeigen").tag(BGMagSafeLEDMode.indicate)
                    Text("Aus").tag(BGMagSafeLEDMode.off)
                }
                .help("Funktioniert nur, wenn die Hardware den LED-Schlüssel unterstützt.")
                Stepper(configStore.config.coldProtectionCelsius == 0 ? L("Kälteschutz: aus")
                        : L("Kälteschutz: Laden unter %lld °C sperren", configStore.config.coldProtectionCelsius),
                        value: $configStore.config.coldProtectionCelsius, in: 0...15)
                if statusStore.isDaemonActive && statusStore.status.temperatureProtectionIneffective(for: configStore.config) {
                    Text("Dieser Mac hat keine separate Ladesperre: Im Modus „Automatisch“ halten Hitze- und Kälteschutz das Laden nicht an. Der Modus „macOS-Limit“ kann bremsen, solange der Mac wach ist; unter 80 % braucht er dafür den Netzteil-Schalter oder die direkten Werte.")
                        .font(.caption).foregroundStyle(.orange)
                    if !(statusStore.status.systemChargeLimits ?? []).isEmpty {
                        Button("macOS-Limit-Modus einschalten") { configStore.config.mode = .systemLimit }
                    }
                }
                Toggle("Laden im Schlaf angehalten lassen", isOn: $configStore.config.stopChargingWhenSleeping)
                Text("Ohne diese Option sperrt B-Guard das Laden im Schlaf erst ab der unteren Grenze; darunter lädt der Mac frei weiter, auch über das Ziel hinaus. Mit dieser Option bleibt die SMC-Ladesperre immer aktiv; im Modus „macOS-Limit“ wird das Limit nahe am aktuellen Ladestand gesetzt, aber nie höher als im Wachzustand. Mit Ladesperre gilt der Temperaturschutz auch im Schlaf, außer der Akku ist fast leer. Vollladen, Reise und Top Up gehen dieser Option vor. Hardware-Abnahme steht aus.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Schutz") }
                .disabled(!canConfigure)

            Section {
                Toggle("Bei externem Monitor das Monitorprofil anwenden", isOn: $configStore.config.desktopProfileEnabled)
                if configStore.config.desktopProfileEnabled {
                    Picker("Monitorprofil", selection: Binding(
                        get: { configStore.config.desktopProfile ?? .desk },
                        set: { configStore.config.desktopProfile = $0 }
                    )) {
                        ForEach(BGProfile.allCases) { Text($0.localizedTitle).tag($0) }
                    }
                    Text("Ändert nur die Ladegrenzen, solange ein externer Monitor verbunden ist. Pause, Reise- und Sonderpläne bleiben vorrangig; dein gespeichertes Profil wird nicht überschrieben.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Low Power Mode", selection: $configStore.config.lowPowerModeRule) {
                    ForEach(BGPowerModeRule.allCases) { Text($0.localizedTitle).tag($0) }
                }
                if statusStore.status.highPowerModeSupported == true {
                    Picker("High Power Mode", selection: $configStore.config.highPowerModeRule) {
                        ForEach(BGPowerModeRule.allCases) { Text($0.localizedTitle).tag($0) }
                    }
                    if powerModeRulesOverlap {
                        Text("Gelten beide Modi für dieselbe Stromquelle, hat Low Power Mode Vorrang.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text("Nutzt die öffentliche macOS-Einstellung über pmset getrennt für Akku und Netzteil; macOS wechselt dann selbst. Die jeweils andere Stromquelle steht auf Automatisch. B-Guard schreibt dafür keine privaten SMC-Schlüssel.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Beim Wachhalten bis zum Limit auch zugeklappt nicht schlafen", isOn: $configStore.config.keepAwakeWhenLidClosed)
                Text("Nur am Netzteil. Wird das Netzteil bei geschlossenem Deckel getrennt, schläft der Mac sofort. Die Sperre endet mit dem Wachhalten, spätestens nach zwei Stunden.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Bildschirm sperren, wenn der Deckel beim Wachhalten geschlossen wird", isOn: $lockScreenWhenLidClosed)
                Text("Gilt nur, während „Bis zum Ladelimit wachhalten“ aktiv ist und die App läuft. Sonst schläft der Mac beim Zuklappen und macOS sperrt selbst.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Systemschlaf beim aktiven Entladen bis zu 30 Minuten verhindern", isOn: $configStore.config.preventSleepWhileDischarging)
                Text("Gilt nur, solange B-Guard den Adapter selbst getrennt hat. Bewusster Schlaf und Deckelschließen bleiben möglich; die Sperre endet spätestens nach 30 Minuten.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Automatik") }

            Section {
                Toggle("Globale Tastenkürzel", isOn: $globalHotKeys)
                    .onChange(of: globalHotKeys) { _, enabled in GlobalHotKeys.shared.update(enabled: enabled) }
                ForEach(GlobalHotKeys.Command.allCases, id: \.rawValue) { command in
                    Text(command.title).font(.caption).foregroundStyle(.secondary)
                }
                Text("Befehle für Skripte und andere Apps: bguard://profile/desk, bguard://limit/60, bguard://pause?minutes=60, bguard://resume, bguard://top-up, bguard://led/off. Im Terminal: B-Guard.app/Contents/MacOS/BatteryGuard --run \"bguard://limit/60\".")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Toggle("bguard://-Befehle ohne Rückfrage ausführen", isOn: $trustURLCommands)
                Text("Standardmäßig fragt B-Guard nach, bevor eine App oder Webseite einen Befehl ausführt. Nur einschalten, wenn du Kurzbefehle oder Skripte ohne Rückfrage nutzen willst.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Tastenkürzel und Befehle") }

            Section {
                NetworkRulesView()
            } header: { Text("Regeln nach WLAN") }

            Section {
                Toggle("Minutenverlauf verschlüsselt speichern", isOn: $encryptHistory)
                Text("AES-256-GCM; der Schlüssel liegt nur im Schlüsselbund dieses Macs. Die nächste Messung wird verschlüsselt gespeichert, beim Ausschalten wieder im Klartext. Ohne Schlüssel (z. B. nach Löschen im Schlüsselbund) bleibt die Datei unlesbar, wird aber nicht gelöscht.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Datenschutz") }

            Section {
                SettingsBackupView(configStore: configStore)
            } header: { Text("Sicherung") }
            .disabled(isManagedLocked)

            Section {
                SavedProfilesView(configStore: configStore)
            } header: { Text("Eigene Profile") }

            Section {
                ScheduledTasksView(configStore: configStore)
            } header: { Text("Zeitpläne") }

            Section {
                SpecialChargeActionsView(configStore: configStore, statusStore: statusStore)
                if let deadline = configStore.config.awakeUntilLimitUntil, deadline > Date() {
                    Text(L("Wachhalten angefordert bis spätestens %@", deadline.formatted(date: .omitted, time: .shortened))).font(.caption)
                    Button("Wachhalten beenden") { configStore.performAction(.init(action: .cancelStayAwake)) }
                } else {
                    Button("Bis zum Ladelimit wachhalten · höchstens 2 Stunden") { configStore.performAction(.init(action: .stayAwakeUntilLimit, minutes: 120)) }
                        .disabled(!statusStore.supportsChargingPlans || !statusStore.status.hasChargeInhibit)
                }
                Text("Verhindert nur automatischen Ruhezustand am Netzteil. Display und bewusst ausgelöster Schlaf bleiben möglich. Bei Abstecken, fehlenden Sensoren, erreichtem Ziel, Frist oder Fehler wird Wachhalten gelöst.").font(.caption).foregroundStyle(.secondary)
            } header: { Text("Sonderaktionen") }

            Section {
                Button("Diagnose exportieren …") { exportDiagnostics() }
                Text("Enthält nur technische Zustände und Fähigkeiten. Keine Tokens, Seriennummern, Profilnamen, persönlichen Pfade oder Reisezeiten.").font(.caption).foregroundStyle(.secondary)
                if let diagnosticsError { Text(diagnosticsError).font(.caption).foregroundStyle(.orange) }
            } header: { Text("Diagnose") }

            Section {
                Toggle("Bei niedrigem Akkustand", isOn: $notifyLow)
                if notifyLow {
                    Stepper(
                        "Warnen bei \(LowBatteryWarningPolicy.clampThreshold(lowBatteryThreshold)) %",
                        value: Binding(
                            get: { LowBatteryWarningPolicy.clampThreshold(lowBatteryThreshold) },
                            set: { lowBatteryThreshold = LowBatteryWarningPolicy.clampThreshold($0) }
                        ),
                        in: LowBatteryWarningPolicy.validRange
                    )
                }
                Text("Die Warnschwelle ist unabhängig von deinem Ladeprofil. Standard: 20 %.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Beim Erreichen des Ladelimits", isOn: $notifyLimit)
                Toggle("Bei hoher Akkutemperatur", isOn: $notifyHeat)
                Toggle("Ladeton beim Anstecken stumm", isOn: $chimeMuted)
                    .onChange(of: chimeMuted) { _, muted in
                        // killall wartet auf den Prozess; nicht auf dem Hauptthread blockieren.
                        Task.detached(priority: .utility) { PowerChimeSetting.setMuted(muted) }
                    }
                Toggle("Bei Auffälligkeiten (über Limit geladen, Apple-Kalibrierung, Netzteil ohne Strom)", isOn: $notifyAnomalies)
                Toggle("Wartungshinweis bei niedriger Akkukapazität", isOn: $notifyHealth)
                    .help("Meldet höchstens alle 30 Tage, wenn die geschätzte Kapazität unter die Grenze fällt. Das ist kein Hardwaretest.")
                if notifyHealth {
                    Stepper(
                        L("Hinweis unter %lld %%", BatteryHealthAlertPolicy.clampThreshold(healthThreshold)),
                        value: Binding(
                            get: { BatteryHealthAlertPolicy.clampThreshold(healthThreshold) },
                            set: { healthThreshold = BatteryHealthAlertPolicy.clampThreshold($0) }
                        ),
                        in: BatteryHealthAlertPolicy.validRange,
                        step: 5
                    )
                }
                Text("Die geschätzte Kapazität stammt aus Design- und Maximalkapazität. Ein Wert unter der Grenze kann auf einen notwendigen Akkutausch oder eine Wartung hindeuten, ist aber keine Diagnose. Unternehmen können den Wert zusätzlich über die lokale API auslesen.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Sechs Wochen ohne Vollladung", isOn: $notifyCalibration)
                    .help("Erinnert höchstens alle zwei Wochen. Eine gelegentliche Vollladung kann die Ladestandsschätzung unterstützen; sie ist kein Gesundheitstest und wird nicht automatisch gestartet.")
                Toggle("Ungewöhnlicher Verbrauch im Schlaf", isOn: $notifySleepDrain)
                    .help("Vergleicht nach dem Aufwachen den Verbrauch der letzten Schlafphase mit den vorherigen. Grundlage ist das Energieprotokoll von macOS.")
                Toggle("Wochenbericht", isOn: $notifyWeekly)
                    .help("Ein lokaler Hinweis pro Woche mit aufgezeichneter Zeit, Ladung über 90 % und Temperatur über 40 °C. Es werden keine Daten gesendet.")
                LabeledContent("macOS-Freigabe", value: notificationPermissionDescription)
                if notificationAuthorization == .notDetermined {
                    Button(L(requestingNotifications ? "Freigabe wird angefragt …" : "Mitteilungen erlauben")) {
                        Task { await requestNotificationPermission() }
                    }.disabled(requestingNotifications)
                }
                if notificationAuthorization == .denied || (notificationAuthorization == .authorized && !notificationAlertsEnabled) {
                    Button("Mitteilungseinstellungen öffnen") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!)
                    }
                }
                if let notificationError { Text(notificationError).font(.caption).foregroundStyle(.orange) }
                Text("Mitteilungen werden nur aus aktuellen Messwerten erzeugt. Die Freigabe verwaltest du auch in den macOS-Systemeinstellungen.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Mitteilungen") }

            Section {
                Toggle("Beim Anmelden starten", isOn: $presence.launchAtLogin)
                Toggle("Im Dock anzeigen", isOn: $presence.showInDock)
                if presence.launchAtLoginNeedsApproval {
                    Button("Autostart in Systemeinstellungen erlauben") { presence.openLoginItemsSettings() }
                }
                if let error = presence.lastError { Text(error).font(.caption).foregroundStyle(.orange) }
            } header: { Text("App") }

            Section {
                Picker("Symbolstil", selection: $menuBarIconStyle) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Text(style.localizedTitle).tag(style)
                    }
                }
                Picker("Menüleistenanzeige", selection: $menuBarDisplay) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                }
                Picker("Anzeige auf Akku", selection: $menuBarDisplayOnBattery) {
                    Text("Wie am Netzteil").tag("")
                    ForEach(MenuBarDisplayMode.allCases) { mode in Text(mode.localizedTitle).tag(mode.rawValue) }
                }
                Text("Wähle das Menüleistensymbol und die Zusatzanzeige. Akku-Leistung ist Lade-/Entladefluss, nicht gesamte Mac-Leistung.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Menüleistensymbol anzeigen", isOn: $showMenuBarIcon)
                    .disabled(showMenuBarIcon && !AppPresence.shared.showInDock)
                Text(AppPresence.shared.showInDock
                     ? "Ohne Symbol erreichst du B-Guard über das Dock. Erneutes Öffnen aus Programme blendet es wieder ein."
                     : "Zum Ausblenden zuerst das Dock-Symbol einschalten, damit B-Guard erreichbar bleibt.")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Weitere Werte in der Menüleiste").font(.subheadline.weight(.medium))
                    ForEach(MenuBarExtraItem.allCases) { MenuBarExtraToggle(item: $0) }
                    Text("Werte erscheinen nur, wenn sie aktuell gemeldet werden. Die SoC-Leistung misst der Dienst etwa alle 30 Sekunden.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Menu("Stil für das Menüfenster") {
                    ForEach(MenuWindowStyle.allCases) { style in
                        Button(style.title) { style.apply() }
                    }
                }
                .fixedSize()
                Picker("Darstellung", selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: appearance) { _, value in value.apply() }
                Picker("Akzentfarbe", selection: $accent) {
                    ForEach(AccentPreference.allCases) { Text($0.title).tag($0) }
                }
                Picker("Restlaufzeit in der Übersicht", selection: $runtimeWindow) {
                    ForEach(BGRuntimeEstimate.windows, id: \.self) { Text(L("Durchschnitt der letzten %lld Minuten", $0)).tag($0) }
                }
                Toggle("Temperatur im Menüfenster", isOn: $menuShowTemperature)
                Toggle("Akku-Leistung im Menüfenster", isOn: $menuShowPower)
                Toggle("Akkugesundheit im Menüfenster", isOn: $menuShowHealth)
                Toggle("Energiefluss im Menüfenster", isOn: $menuShowPowerFlow)
                Toggle("Verlauf im Menüfenster", isOn: $menuShowHistory)
                Toggle("Nächste Aufgabe im Menüfenster", isOn: $menuShowNextTask)
                Toggle("Kompakte Kartendarstellung", isOn: $menuCardsCompact)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Karten-Reihenfolge").font(.subheadline.weight(.medium))
                    let cards = MenuCardLayout.validate(rawOrder: menuCardOrder)
                    ForEach(Array(cards.enumerated()), id: \.element) { _, card in
                        HStack {
                            Text(card.localizedTitle)
                            Spacer()
                            Button {
                                menuCardOrder = MenuCardLayout.moveUp(card: card, in: menuCardOrder)
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(!MenuCardLayout.canMoveUp(card: card, in: cards))
                            .accessibilityLabel(L("%@ nach oben verschieben", card.localizedTitle))

                            Button {
                                menuCardOrder = MenuCardLayout.moveDown(card: card, in: menuCardOrder)
                            } label: {
                                Image(systemName: "arrow.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(!MenuCardLayout.canMoveDown(card: card, in: cards))
                            .accessibilityLabel(L("%@ nach unten verschieben", card.localizedTitle))
                        }
                    }
                }
                .padding(.vertical, 4)

                Button("Darstellung zurücksetzen") {
                    // AppStorage bindings respect an injected preview store.
                    menuBarIconStyle = .ring
                    menuBarDisplay = .percent
                    menuBarExtras = ""
                    menuBarDisplayOnBattery = ""
                    showMenuBarIcon = true
                    appearance = .system
                    accent = .system
                    menuShowTemperature = false
                    menuShowPower = false
                    menuShowHealth = false
                    menuShowPowerFlow = false
                    menuCardOrder = MenuCardLayout.defaultRawOrder
                    menuShowHistory = false
                    menuShowNextTask = false
                    menuCardsCompact = false
                }
            } header: { Text("Menüleiste") }

            if let api { APISettingsView(api: api) }

            Section {
                LabeledContent("Status", value: L(statusStore.isDaemonActive ? "Verbunden" : "Nicht erreichbar"))
                if let notice = statusStore.status.configurationNotice {
                    Label(notice, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                LabeledContent("Dienstversion", value: statusStore.isDaemonActive ? statusStore.status.daemonVersion : "—")
                if statusStore.isDaemonActive {
                    LabeledContent("Ladezyklen", value: statusStore.status.cycleCount.map(String.init) ?? "—")
                    LabeledContent("SMC-Unterstützung", value: statusStore.status.smcKeysDetected.joined(separator: ", "))
                    if let capability = statusStore.status.chargeCapability {
                        LabeledContent("Ladesperre", value: L(capability.chargeInhibitAvailable ? "verfügbar"
                            : capability.chargeInhibitBlockedByFirmware ? "von der Firmware gesperrt" : "nicht vorhanden"))
                        LabeledContent("Netzteil-Schalter", value: L(capability.adapterSwitchAvailable ? "verfügbar" : "nicht verfügbar"))
                    }
                }
                HStack {
                    Button(L(statusStore.isDaemonActive ? "Dienst aktualisieren" : "Dienst installieren")) { services.install() }
                    // Auch ein nicht laufender, aber angemeldeter Dienst muss sich entfernen lassen.
                    if statusStore.isDaemonActive || ServiceManager.isDaemonRegistered {
                        Button("Dienst entfernen…", role: .destructive) { confirmUninstall = true }
                            .disabled(isRestoringNormalOperation)
                    }
                    if services.isBusy { ProgressView().controlSize(.small) }
                }.disabled(services.isBusy)
                Text("Der Hintergrunddienst benötigt Administratorrechte. Im macOS-Modus überwacht er den Akku, ohne ein eigenes Ladelimit anzuwenden.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = services.message { Text(message).font(.caption).foregroundStyle(services.isError ? Color.orange : Color.secondary) }
                if configStore.hasWriteError {
                    Text(L("Einstellungen nicht gespeichert: %@", configStore.writeErrorMessage ?? L("Unbekannter Fehler")))
                        .font(.caption).foregroundStyle(.orange)
                    Button("Erneut speichern") { configStore.saveConfig() }
                }
            } header: { Text("Hintergrunddienst") }

            Section {
                LabeledContent("Version", value: AppVersion.installed)
                Text("Verlauf und Einstellungen bleiben auf diesem Mac. Keine Anmeldung, keine Cloud. Die Akkugesundheit ist eine Schätzung aus den gemeldeten Kapazitäten.")
                    .font(.caption).foregroundStyle(.secondary)
                if let updates {
                    Toggle("Automatisch nach Updates suchen", isOn: Binding(
                        get: { updates.automaticChecksEnabled },
                        set: { updates.automaticChecksEnabled = $0 }
                    ))
                    Text("Höchstens täglich über GitHub. Neue Versionen werden in der App angezeigt; bei erlaubten Mitteilungen auch als Hinweis. Downloads starten erst nach deinem Klick.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Updates & Changelog …") {
                    openWindow(id: "updates")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                Button("B-Guard beenden") {
                    configStore.flushPendingSave()
                    NSApplication.shared.terminate(nil)
                }
                Text("Der Dienst und geplante Ladeaktionen bleiben nach dem Beenden der App aktiv. Die Verlaufsaufzeichnung endet.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("B-Guard") }
        }
        .formStyle(.grouped)
        .detectingConflictingTools($conflictingTools)
        // Wer den Schutz wieder einschaltet, soll keine veraltete Bestätigung lesen.
        .onChange(of: configStore.config.enabled) { _, enabled in
            if enabled && !isRestoringNormalOperation { services.normalOperation = nil }
        }
        .task { await refreshNotificationPermission() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotificationPermission() } }
        }
        .confirmationDialog("Hintergrunddienst entfernen?", isPresented: $confirmUninstall, titleVisibility: .visible) {
            Button("Dienst entfernen", role: .destructive) {
                services.uninstall(policy: statusStore.status.managedPolicy) {
                    await confirmNormalOperationByDaemon()
                }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Ladesteuerung wird zurückgesetzt. macOS übernimmt wieder. Dein lokaler Verlauf bleibt erhalten.")
        }
    }

    private var notificationPermissionDescription: String {
        guard Bundle.main.bundleIdentifier != nil else { return L("Nur in der installierten App verfügbar") }
        switch notificationAuthorization {
        case .authorized: return L(notificationAlertsEnabled ? "Erlaubt" : "Erlaubt · Hinweise ausgeschaltet")
        case .denied: return L("Nicht erlaubt")
        case .notDetermined: return L("Noch nicht angefragt")
        case .provisional: return L("Still erlaubt")
        case nil: return L("Wird geprüft …")
        @unknown default: return L("Unbekannt")
        }
    }

    @MainActor private func refreshNotificationPermission() async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAuthorization = settings.authorizationStatus
        notificationAlertsEnabled = settings.alertSetting == .enabled
    }

    @MainActor private func requestNotificationPermission() async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        requestingNotifications = true
        defer { requestingNotifications = false }
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            notificationError = nil
        } catch { notificationError = L("Freigabe konnte nicht angefragt werden: %@", error.localizedDescription) }
        await refreshNotificationPermission()
    }
}
