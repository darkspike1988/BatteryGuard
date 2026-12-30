/// Die SMC-Zugriffe, die die Ladesteuerung braucht. Tests setzen hier eine Nachbildung ein,
/// damit Schlaf, Aufwachen und Schreibfehler ohne echte Hardware prüfbar sind.
protocol ChargeHardware: AnyObject {
    var hasChargeControl: Bool { get }
    var hasDischargeControl: Bool { get }
    /// Ob AppleSMC erreichbar ist und jede Schalterabfrage eindeutig beantwortet hat. Erst dann heißt
    /// „kein Schalter“, dass es nichts zurückzugeben gibt.
    var switchesKnown: Bool { get }
    func keyExists(_ key: String) -> Bool
    func verifyChargingEnabled(_ expected: Bool) -> SMCClient.ControlReadback
    func verifyAdapterConnected(_ expected: Bool) -> SMCClient.ControlReadback
    @discardableResult func setChargingEnabled(_ enabled: Bool) -> Bool
    @discardableResult func setAdapterConnected(_ connected: Bool) -> Bool
    @discardableResult func setMagSafeLED(_ color: SMCClient.MagSafeColor) -> Bool
    @discardableResult func restoreNormal() -> Bool
}

extension ChargeHardware {
    /// Laden an, Adapter an, LED auf Automatik; Schalter und LED getrennt gemeldet.
    func restoreSwitchesAndLED() -> (switches: Bool, led: Bool) {
        let adapter = !hasDischargeControl || setAdapterConnected(true)
        let charging = !hasChargeControl || setChargingEnabled(true)
        let led = !keyExists("ACLC") || setMagSafeLED(.auto)
        return (adapter && charging, led)
    }
}

extension SMCClient: ChargeHardware {}
