/// Die SMC-Zugriffe, die die Ladesteuerung braucht. Tests setzen hier eine Nachbildung ein,
/// damit Schlaf, Aufwachen und Schreibfehler ohne echte Hardware prüfbar sind.
protocol ChargeHardware: AnyObject {
    var hasChargeControl: Bool { get }
    var hasDischargeControl: Bool { get }
    func keyExists(_ key: String) -> Bool
    func verifyChargingEnabled(_ expected: Bool) -> SMCClient.ControlReadback
    func verifyAdapterConnected(_ expected: Bool) -> SMCClient.ControlReadback
    @discardableResult func setChargingEnabled(_ enabled: Bool) -> Bool
    @discardableResult func setAdapterConnected(_ connected: Bool) -> Bool
    @discardableResult func setMagSafeLED(_ color: SMCClient.MagSafeColor) -> Bool
    @discardableResult func restoreNormal() -> Bool
}

extension SMCClient: ChargeHardware {}
