import Foundation
import CryptoKit

/// Optionale Verschlüsselung des lokalen Verlaufs (AES-GCM, 256 Bit). Jede Zeile wird einzeln
/// verschlüsselt („BGENC2:<Base64>“), damit neue Messungen angehängt werden können.
/// Ältere Dateien sind als Ganzes verschlüsselt und beginnen mit „BGENC1“.
public struct BGHistoryCipher: Sendable {
    public static let magic = Data("BGENC1".utf8)
    public static let lineMagic = "BGENC2:"
    private let key: SymmetricKey

    public init(keyData: Data) throws {
        guard keyData.count == 32 else { throw BGChargingActionError.invalidRequest("Ungültiger Verlaufsschlüssel.") }
        key = SymmetricKey(data: keyData)
    }

    public static func newKeyData() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Jede Zeile zählt: Eine beschädigte erste Zeile darf die Datei nicht zu Klartext machen.
    public static func isEncrypted(_ data: Data) -> Bool {
        let prefix = Data(lineMagic.utf8)
        return data.starts(with: magic) || data.split(separator: 0x0A).contains { $0.starts(with: prefix) }
    }

    public func seal(_ plain: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plain, using: key).combined else {
            throw BGChargingActionError.invalidRequest("Verlauf konnte nicht verschlüsselt werden.")
        }
        return Self.magic + combined
    }

    /// Nimmt eine Zeile mit oder ohne Zeilenende; das Ergebnis endet immer mit Zeilenende.
    public func sealLine(_ line: Data) throws -> Data {
        let plain = line.last == 0x0A ? line.dropLast() : line
        guard let combined = try AES.GCM.seal(plain, using: key).combined else {
            throw BGChargingActionError.invalidRequest("Verlauf konnte nicht verschlüsselt werden.")
        }
        return Data(Self.lineMagic.utf8) + combined.base64EncodedData() + Data([0x0A])
    }

    /// Gegenstück zu `sealLine`; liefert den Klartext ohne Zeilenende.
    public func openLine(_ line: Data) throws -> Data {
        let prefix = Data(Self.lineMagic.utf8)
        let body = line.last == 0x0A ? line.dropLast() : line
        guard body.starts(with: prefix), let combined = Data(base64Encoded: Data(body.dropFirst(prefix.count))) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key)
    }

    /// Liest nur das alte Ganzdatei-Format; Zeilendateien werden zeilenweise mit `openLine` gelesen.
    public func open(_ data: Data) throws -> Data {
        guard Self.isEncrypted(data) else { return data }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst(Self.magic.count)), using: key)
    }
}
