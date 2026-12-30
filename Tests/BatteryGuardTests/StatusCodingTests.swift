import Foundation
import Testing
import BatteryGuardShared

/// Die App liest status.json über `BGStatus.init(from:)`; was dort fehlt, sieht sie nie.
struct StatusCodingTests {
    // Ganze Sekunden: ISO 8601 überträgt keine Bruchteile.
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    /// Jedes Feld abweichend vom Standardwert.
    private var fullStatus: BGStatus {
        var s = BGStatus()
        s.measurements = BGBatteryMeasurements(values: [BGMeasurement(.cpuLoad, value: 14, source: .machCPU, sampledAt: date)])
        s.configurationNotice = "Hinweis"
        s.nativeChargeLimit = 80
        s.effectiveLowerLimit = 70
        s.effectiveUpperLimit = 80
        s.externalDisplayConnected = true
        s.lidClosed = true
        s.adapterDisconnectAllowed = true
        s.desktopProfileActive = true
        s.percent = 78
        s.percentAvailable = true
        s.externalPowerAvailable = true
        s.awakeUntilLimitActive = true
        s.highPowerModeSupported = true
        s.systemChargeLimits = [80, 90, 100]
        s.systemChargeLimit = 80
        s.socPower = BGSoCPower(sampledAt: date, cpuWatts: 1, gpuWatts: 0.5, aneWatts: 0.25)
        s.capabilities = BGCapabilities(smcKeys: ["CHTE", "CHIE"], firmwareVersion: "1.0", macOSVersion: "27.0",
                                        systemChargeLimits: [80, 100], highPowerMode: true)
        s.capabilityChange = BGCapabilityChange(detectedAt: date, changes: ["SMC-Ladesperre verfügbar"])
        s.appleCalibrationActive = true
        s.managedPolicy = BGManagedPolicy(lockSettings: true, upperLimit: 80, lowerLimit: 70, mode: .auto,
                                          protectionEnabled: true)
        s.pluggedIn = true
        s.isChargingHardware = true
        s.state = .charging
        s.temperatureCelsius = 31
        s.cycleCount = 142
        s.healthPercent = 96
        s.watts = 12
        s.voltage = 12.5
        s.amperage = 1
        s.timeRemainingMinutes = 90
        s.maxCapacityMah = 4800
        s.designCapacityMah = 5000
        s.smcKeysDetected = ["CHTE"]
        s.chargeCapability = BGChargeCapability(keys: ["CHTE": .writable])
        s.adapterReconnectsLastHour = 2
        s.daemonVersion = "9.9.9"
        s.updatedAt = date
        s.message = "Meldung"
        s.releasedAll = true
        return s
    }

    private func fields(_ status: BGStatus) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Mirror(reflecting: status).children.map { ($0.label!, String(describing: $0.value)) })
    }

    @Test func fullyPopulatedStatusSurvivesEncodingAndDecoding() throws {
        let status = fullStatus
        let original = fields(status)
        // Ein neues Feld muss oben belegt werden, sonst fiele fehlendes Decodieren nicht auf.
        let defaults = fields(BGStatus())
        let unset = original.keys.filter { original[$0] == defaults[$0] }.sorted()
        #expect(unset == [], "Im Testwert nicht belegt")
        let decoded = try BGJSON.decoder().decode(BGStatus.self, from: BGJSON.encoder().encode(status))
        let roundtrip = fields(decoded)
        let lost = original.keys.filter { roundtrip[$0] != original[$0] }.sorted()
        #expect(lost == [], "Geht beim Decodieren verloren")
        #expect(decoded == status)
    }

    @Test func unknownShapesFromNewerDaemonsKeepTheStatusReadable() throws {
        let json = """
        {"percent": 55, "daemonVersion": "99.0", "highPowerModeSupported": "ja", "systemChargeLimits": {"min": 80},
         "systemChargeLimit": "80", "socPower": [1], "capabilities": 5, "capabilityChange": "neu",
         "appleCalibrationActive": "vielleicht", "managedPolicy": {"lockSettings": true, "mode": "zukunft"},
         "releasedAll": "ja"}
        """
        let status = try BGJSON.decoder().decode(BGStatus.self, from: Data(json.utf8))
        #expect(status.percent == 55 && status.daemonVersion == "99.0")
        #expect(status.highPowerModeSupported == nil && status.systemChargeLimits == nil)
        #expect(status.systemChargeLimit == nil && status.socPower == nil)
        #expect(status.capabilities == nil && status.capabilityChange == nil)
        #expect(status.appleCalibrationActive == nil && status.managedPolicy == nil)
        #expect(status.releasedAll == nil)
    }
}
