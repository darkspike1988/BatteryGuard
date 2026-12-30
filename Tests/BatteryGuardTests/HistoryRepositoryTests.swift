import Foundation
import Testing
import BatteryGuardShared
@testable import BatteryGuard

struct HistoryRepositoryTests {
    private func fixture() throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("history.jsonl"))
    }

    private func status(at date: Date) -> BGStatus {
        var status = BGStatus()
        status.updatedAt = date
        status.percent = 65
        return status
    }

    @Test func corruptHistoryIsPreservedAndRecordingRecovers() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Data("{broken history".utf8)
        try original.write(to: url)
        let repository = HistoryRepository(url: url)
        #expect(try await repository.load().isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: backups[0]) == original)
        let notice = await repository.recoveryNotice
        #expect(notice?.contains(backups[0].lastPathComponent) == true)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        #expect(try await repository.record(status(at: now), now: now).count == 1)
        #expect(try await repository.record(status(at: now.addingTimeInterval(60)), now: now.addingTimeInterval(60)).count == 2)
        #expect(await repository.recoveryNotice == notice)
        #expect(try Data(contentsOf: backups[0]) == original)
        #expect(BGHistory.decodeLines(try Data(contentsOf: url)).samples.count == 2)
    }

    @Test func futureHistoryDoesNotBlockCurrentRecording() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let future = BGHistorySample(status: status(at: now.addingTimeInterval(3600)))
        try BGHistory.encodeLines([future]).write(to: url)
        let repository = HistoryRepository(url: url)
        #expect(try await repository.load(now: now).isEmpty)
        let recorded = try await repository.record(status(at: now), now: now)
        #expect(recorded.count == 1)
        #expect(recorded.first?.timestamp == now)
    }

    @Test func clockCorrectionAlsoRepairsAlreadyCachedHistory() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let repository = HistoryRepository(url: url)
        let wrongTime = now.addingTimeInterval(7200)
        #expect(try await repository.record(status(at: wrongTime), now: wrongTime).count == 1)
        let recorded = try await repository.record(status(at: now), now: now)
        #expect(recorded.count == 1)
        #expect(recorded.first?.timestamp == now)
        #expect(BGHistory.decodeLines(try Data(contentsOf: url)).samples == recorded)
    }

    @Test func legacyArrayIsMigratedOnceToLines() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("history.json")
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let old = BGHistorySample(status: status(at: now.addingTimeInterval(-120)))
        try BGJSON.encoder().encode([old]).write(to: legacy)
        let repository = HistoryRepository(url: url, legacyURL: legacy)
        #expect(try await repository.load(now: now) == [old])
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(BGHistory.decodeLines(try Data(contentsOf: url)).samples == [old])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func recordingAppendsOneLineAndSkipsTruncatedTail() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let repository = HistoryRepository(url: url)
        _ = try await repository.record(status(at: now), now: now)
        let first = try Data(contentsOf: url)
        _ = try await repository.record(status(at: now.addingTimeInterval(60)), now: now.addingTimeInterval(60))
        let second = try Data(contentsOf: url)
        // The first line stays byte-identical; only one line was appended.
        #expect(second.prefix(first.count) == first)
        #expect(BGHistory.decodeLines(second).lineCount == 2)

        // A crash mid-write leaves a partial line; the next load drops it.
        var damaged = second; damaged.append(Data("{\"percent\":".utf8))
        try damaged.write(to: url)
        let reloaded = HistoryRepository(url: url)
        #expect(try await reloaded.load(now: now.addingTimeInterval(60)).count == 2)
        #expect(BGHistory.decodeLines(try Data(contentsOf: url)).endsCleanly)
    }

    private func makeCipher() throws -> BGHistoryCipher {
        try BGHistoryCipher(keyData: BGHistoryCipher.newKeyData())
    }

    private func wholeSecondNow() -> Date {
        Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }

    private func samples(before now: Date, count: Int) -> [BGHistorySample] {
        (1...count).reversed().map { BGHistorySample(status: status(at: now.addingTimeInterval(Double(-60 * $0)))) }
    }

    private func sealedLines(_ samples: [BGHistorySample], with cipher: BGHistoryCipher) throws -> Data {
        try samples.reduce(into: Data()) { $0.append(try cipher.sealLine(BGHistory.encodeLine($1))) }
    }

    private func lines(_ data: Data) -> [Data] { data.split(separator: 0x0A).map { Data($0) } }

    private func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private final class KeyBox: @unchecked Sendable {
        var cipher: BGHistoryCipher?
        init(_ cipher: BGHistoryCipher?) { self.cipher = cipher }
    }

    @Test func encryptedHistoryAppendsInsteadOfRewriting() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        _ = try await repository.record(status(at: now), now: now)
        let first = try Data(contentsOf: url)
        _ = try await repository.record(status(at: now.addingTimeInterval(60)), now: now.addingTimeInterval(60))
        let second = try Data(contentsOf: url)
        #expect(second.prefix(first.count) == first)
        #expect(second.count > first.count)
        #expect(second.starts(with: Data(BGHistoryCipher.lineMagic.utf8)))
        #expect(BGHistoryCipher.isEncrypted(second))
        #expect(second.range(of: Data("\"percent\"".utf8)) == nil)

        // Auch nach einem Neustart wird weiter angehängt.
        let restarted = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        let later = now.addingTimeInterval(120)
        #expect(try await restarted.record(status(at: later), now: later).count == 3)
        let third = try Data(contentsOf: url)
        #expect(third.prefix(second.count) == second)
        #expect(lines(third).count == 3)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func legacyWholeFileEncryptionIsMigratedWithoutLoss() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let expected = samples(before: now, count: 3)
        // Zeilen im alten Ganzdatei-Format sowie das JSON-Array noch älterer Versionen.
        for content in [try BGHistory.encodeLines(expected), try BGJSON.encoder().encode(expected)] {
            try cipher.seal(content).write(to: url)
            let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
            #expect(try await repository.load(now: now) == expected)
            let migrated = try Data(contentsOf: url)
            #expect(migrated.starts(with: Data(BGHistoryCipher.lineMagic.utf8)))
            #expect(lines(migrated).count == 3)
            let reloaded = HistoryRepository(url: url, readCipher: { cipher })
            #expect(try await reloaded.load(now: now) == expected)
            #expect(try names(in: directory) == ["history.jsonl"])
        }
    }

    @Test func legacyEncryptedFileIsNotRewrittenOnLoadWithoutWriteCipher() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let expected = samples(before: now, count: 3)
        for content in [try BGHistory.encodeLines(expected), try BGJSON.encoder().encode(expected)] {
            let original = try cipher.seal(content)
            try original.write(to: url)
            let repository = HistoryRepository(url: url, readCipher: { cipher })
            #expect(try await repository.load(now: now) == expected)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func missingKeyLeavesEncryptedLinesUntouched() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let other = try makeCipher()
        let now = wholeSecondNow()
        let original = try sealedLines(samples(before: now, count: 3), with: cipher)
        try original.write(to: url)
        for repository in [HistoryRepository(url: url),
                           HistoryRepository(url: url, readCipher: { other }, writeCipher: { other })] {
            await #expect(throws: (any Error).self) { try await repository.load(now: now) }
            await #expect(throws: (any Error).self) { try await repository.record(status(at: now), now: now) }
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try names(in: directory) == ["history.jsonl"])
    }

    /// Index 0 trifft zusätzlich die Zeilenkennung am Dateianfang, sonst das Chiffrat.
    @Test(arguments: [0, 1, 2])
    func damagedEncryptedLineDoesNotLoseTheOthers(index: Int) async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        var expected = samples(before: now, count: 3)
        var parts = lines(try sealedLines(expected, with: cipher))
        let position = index == 0 ? 0 : 20
        parts[index][position] = parts[index][position] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        let original = parts.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
        try original.write(to: url)
        expected.remove(at: index)

        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.load(now: now) == expected)
        // Vor dem Umschreiben wird das Original gesichert.
        let backups = try names(in: directory).filter { $0.hasPrefix("history-recovery-") }
        #expect(backups.count == 1)
        let backup = try #require(backups.first)
        let saved = try Data(contentsOf: directory.appendingPathComponent(backup))
        if index == 0 {
            // Ohne Zeilenkennung wird die Zeile versiegelt; ihr Inhalt bleibt Byte für Byte erhalten.
            #expect(try cipher.openLine(lines(saved)[0]) == parts[0])
            #expect(Array(lines(saved).dropFirst()) == Array(parts.dropFirst()))
        } else {
            #expect(saved == original)
        }
        #expect(await repository.recoveryNotice?.contains(backup) == true)
        #expect(lines(try Data(contentsOf: url)).count == 2)
        let reloaded = HistoryRepository(url: url, readCipher: { cipher })
        #expect(try await reloaded.load(now: now) == expected)
    }

    @Test func unfinishedEncryptedTailIsRepairedBeforeAppending() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let complete = try sealedLines(stored, with: cipher)
        // Abgebrochener Schreibvorgang: halbe Zeile bzw. nur das Zeilenende fehlt.
        for original in [complete + complete.prefix(30), Data(complete.dropLast())] {
            try original.write(to: url)
            let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
            #expect(try await repository.record(status(at: now), now: now).count == 3)
            let reloaded = HistoryRepository(url: url, readCipher: { cipher })
            #expect(try await reloaded.load(now: now).count == 3)
        }
    }

    @Test func encryptedFileIsCompactedByItsLineCount() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let expired = (0...HistoryRepository.compactionSlack).map {
            BGHistorySample(status: status(at: now.addingTimeInterval(-BGHistory.retention - Double(60 * ($0 + 1)))))
        }
        try sealedLines(expired + samples(before: now, count: 1), with: cipher).write(to: url)
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.record(status(at: now), now: now).count == 2)
        #expect(lines(try Data(contentsOf: url)).count == 2)
    }

    @Test func switchingEncryptionRewritesTheFile() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let box = KeyBox(nil)
        let now = wholeSecondNow()
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { box.cipher })
        func record(minute: Int) async throws -> Data {
            let time = now.addingTimeInterval(Double(60 * minute))
            _ = try await repository.record(status(at: time), now: time)
            return try Data(contentsOf: url)
        }
        let plain = try await record(minute: 0)
        #expect(!BGHistoryCipher.isEncrypted(plain))

        box.cipher = cipher
        let sealed = try await record(minute: 1)
        #expect(sealed.starts(with: Data(BGHistoryCipher.lineMagic.utf8)))
        #expect(sealed.range(of: Data("\"percent\"".utf8)) == nil)
        #expect(lines(sealed).count == 2)

        box.cipher = nil
        let opened = try await record(minute: 2)
        #expect(!BGHistoryCipher.isEncrypted(opened))
        #expect(BGHistory.decodeLines(opened).samples.count == 3)
        #expect(BGHistory.decodeLines(opened).invalidLines == 0)
        #expect(try await record(minute: 3).prefix(opened.count) == opened)
    }

    @Test func keyChangeWhileRunningKeepsAllSamples() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = KeyBox(try makeCipher())
        let now = wholeSecondNow()
        let repository = HistoryRepository(url: url, readCipher: { box.cipher }, writeCipher: { box.cipher })
        func time(_ minute: Int) -> Date { now.addingTimeInterval(Double(60 * minute)) }
        _ = try await repository.record(status(at: time(0)), now: time(0))
        _ = try await repository.record(status(at: time(1)), now: time(1))

        // Schlüssel im Schlüsselbund gelöscht, ein neuer angelegt.
        let second = try makeCipher()
        box.cipher = second
        let recorded = try await repository.record(status(at: time(2)), now: time(2))
        #expect(recorded.count == 3)
        let reloaded = HistoryRepository(url: url, readCipher: { second }, writeCipher: { box.cipher })
        #expect(try await reloaded.load(now: time(2)) == recorded)

        // Gilt auch für den Schlüssel, mit dem nur gelesen wurde.
        let third = try makeCipher()
        box.cipher = third
        _ = try await reloaded.record(status(at: time(3)), now: time(3))
        let final = HistoryRepository(url: url, readCipher: { third })
        #expect(try await final.load(now: time(3)).count == 4)
        #expect(try names(in: directory) == ["history.jsonl"])
    }

    @Test func refusedKeyNeverWritesPlaintext() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Verdrahtung der App: Verschlüsselung an, aber kein Schlüssel ergibt einen Fehler, nie „Klartext“.
        let refused: @Sendable () throws -> BGHistoryCipher? = {
            try HistoryKeyStore.writeCipher(enabled: true, key: { nil })
        }
        #expect(throws: (any Error).self) { try refused() }
        let disabled = try HistoryKeyStore.writeCipher(enabled: false, key: { nil })
        let writesPlain = disabled == nil
        #expect(writesPlain)

        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let plain = try BGHistory.encodeLines(stored)
        for original in [try sealedLines(stored, with: cipher), plain, plain + Data("{\"percent\":".utf8)] {
            try original.write(to: url)
            let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: refused)
            #expect(try await repository.load(now: now) == stored)
            await #expect(throws: (any Error).self) { try await repository.record(status(at: now), now: now) }
            #expect(try Data(contentsOf: url) == original)
        }

        try FileManager.default.removeItem(at: url)
        let repository = HistoryRepository(url: url, writeCipher: refused)
        await #expect(throws: (any Error).self) { try await repository.record(status(at: now), now: now) }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // Auch die Übernahme der alten history.json schreibt dann nichts und behält das Original.
        let legacy = directory.appendingPathComponent("history.json")
        let array = try BGJSON.encoder().encode(stored)
        try array.write(to: legacy)
        let migrating = HistoryRepository(url: url, legacyURL: legacy, writeCipher: refused)
        await #expect(throws: (any Error).self) { try await migrating.load(now: now) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: legacy) == array)
    }

    private func recoveryCopies(in directory: URL) throws -> [URL] {
        try names(in: directory).filter { $0.hasPrefix("history-recovery-") }
            .map { directory.appendingPathComponent($0) }
    }

    /// Klartext mit einer abgeschnittenen Messung zwischen zwei lesbaren.
    private func damagedPlaintext(_ samples: [BGHistorySample]) throws -> Data {
        try BGHistory.encodeLine(samples[0]) + Data("{\"percent\":41,\"plug\n".utf8)
            + BGHistory.encodeLine(samples[1])
    }

    @Test func damagedPlaintextLineIsCopiedBeforeItIsDropped() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let original = try damagedPlaintext(stored)
        try original.write(to: url)
        let repository = HistoryRepository(url: url)
        #expect(try await repository.load(now: now) == stored)
        let copy = try #require(try recoveryCopies(in: directory).first)
        #expect(try Data(contentsOf: copy) == original)
        #expect(await repository.recoveryNotice?.contains(copy.lastPathComponent) == true)
        #expect(BGHistory.decodeLines(try Data(contentsOf: url)).invalidLines == 0)

        // Weder ein neuer Start noch die nächste Messung legen eine weitere Kopie an.
        let restarted = HistoryRepository(url: url)
        _ = try await restarted.record(status(at: now), now: now)
        #expect(try recoveryCopies(in: directory).count == 1)
    }

    @Test func copyOfDamagedPlaintextIsSealedWhenEncryptionIsOn() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let original = try damagedPlaintext(stored)
        try original.write(to: url)
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.load(now: now) == stored)
        let copies = try recoveryCopies(in: directory)
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        let content = try Data(contentsOf: copy)
        #expect(content.range(of: Data("percent".utf8)) == nil)
        #expect(try lines(content).map { try cipher.openLine($0) } == lines(original))
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func copyOfEncryptedFileSealsStrayPlaintextLines() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let sealed = try sealedLines(stored, with: cipher)
        try (sealed + BGHistory.encodeLine(stored[1])).write(to: url)
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.load(now: now) == stored)
        let content = try Data(contentsOf: try #require(try recoveryCopies(in: directory).first))
        #expect(content.range(of: Data("percent".utf8)) == nil)
        #expect(content.prefix(sealed.count) == sealed)
        #expect(lines(content).count == 3)
    }

    /// Auch ein Bruchstück ohne „{“ kann Messwerte enthalten.
    @Test func copyOfEncryptedFileSealsEveryForeignLine() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let sealed = try sealedLines(stored, with: cipher)
        let fragment = Data("\"percent\":41,\"plug".utf8)
        try (sealed + fragment + Data([0x0A])).write(to: url)
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.load(now: now) == stored)
        let content = try Data(contentsOf: try #require(try recoveryCopies(in: directory).first))
        #expect(content.range(of: Data("percent".utf8)) == nil)
        #expect(content.prefix(sealed.count) == sealed)
        #expect(try cipher.openLine(try #require(lines(content).last)) == fragment)
    }

    @Test func aRefusedKeyNamesTheKeychainInsteadOfAFilePermission() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        func message(_ body: () async throws -> Void) async -> String {
            do { try await body(); return "" } catch { return error.localizedDescription }
        }
        let cipher = try makeCipher()
        let other = try makeCipher()
        let now = wholeSecondNow()
        let writing = await message { _ = try HistoryKeyStore.writeCipher(enabled: true, key: { nil }) }
        #expect(writing.contains("Schlüsselbund"))
        try sealedLines(samples(before: now, count: 2), with: cipher).write(to: url)
        for repository in [HistoryRepository(url: url), HistoryRepository(url: url, readCipher: { other })] {
            let reading = await message { _ = try await repository.load(now: now) }
            #expect(reading == writing)
        }
        try cipher.seal(Data("[]".utf8)).write(to: url)
        let oldFormat = HistoryRepository(url: url)
        let reading = await message { _ = try await oldFormat.load(now: now) }
        #expect(reading == writing)
    }

    @Test(arguments: [false, true])
    func refusedKeyDefersCopyAndRewriteOfDamagedHistory(sealedOriginal: Bool) async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = try makeCipher()
        let box = KeyBox(nil)
        // Leere Box: Verschlüsselung ist an, der Schlüsselbund verweigert.
        let writer: @Sendable () throws -> BGHistoryCipher? = {
            guard let cipher = box.cipher else { throw CocoaError(.fileWriteNoPermission) }
            return cipher
        }
        let now = wholeSecondNow()
        let stored = samples(before: now, count: 2)
        let original = sealedOriginal
            ? try sealedLines(stored, with: cipher) + Data("BGENC2:kaputt\n".utf8)
            : try damagedPlaintext(stored)
        try original.write(to: url)
        var repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: writer)
        for _ in 0..<2 {
            let started = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: writer)
            #expect(try await started.load(now: now) == stored)
            await #expect(throws: (any Error).self) { try await started.record(status(at: now), now: now) }
            repository = started
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try names(in: directory) == ["history.jsonl"])

        box.cipher = cipher
        #expect(try await repository.record(status(at: now), now: now).count == 3)
        let copies = try recoveryCopies(in: directory)
        #expect(copies.count == 1)
        let content = try Data(contentsOf: try #require(copies.first))
        #expect(content.range(of: Data("percent".utf8)) == nil)
        if sealedOriginal {
            #expect(content == original)
        } else {
            #expect(try lines(content).map { try cipher.openLine($0) } == lines(original))
        }
        let later = now.addingTimeInterval(60)
        _ = try await repository.record(status(at: later), now: later)
        #expect(try recoveryCopies(in: directory).count == 1)
    }

    @Test(arguments: [false, true])
    func failedRewriteDoesNotPileUpCopies(encrypted: Bool) async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cipher = encrypted ? try makeCipher() : nil
        let now = wholeSecondNow()
        let original = try damagedPlaintext(samples(before: now, count: 2))
        try original.write(to: url)
        // Gesperrte Datei: Sichern gelingt, das Ersetzen nicht.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path) }
        for _ in 0..<2 {
            let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
            await #expect(throws: (any Error).self) { try await repository.load(now: now) }
            await #expect(throws: (any Error).self) { try await repository.record(status(at: now), now: now) }
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try names(in: directory) == ["history.jsonl"])

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
        let repository = HistoryRepository(url: url, readCipher: { cipher }, writeCipher: { cipher })
        #expect(try await repository.record(status(at: now), now: now).count == 3)
        #expect(try recoveryCopies(in: directory).count == 1)
    }

    @Test func removedDamagedFileDoesNotBlockRecording() async throws {
        let (directory, url) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = KeyBox(nil)
        let now = wholeSecondNow()
        try damagedPlaintext(samples(before: now, count: 2)).write(to: url)
        let repository = HistoryRepository(url: url, writeCipher: {
            guard let cipher = box.cipher else { throw CocoaError(.fileWriteNoPermission) }
            return cipher
        })
        #expect(try await repository.load(now: now).count == 2)
        try FileManager.default.removeItem(at: url)
        box.cipher = try makeCipher()
        #expect(try await repository.record(status(at: now), now: now).count == 3)
        #expect(try names(in: directory) == ["history.jsonl"])
    }

    @Test func pruningPrecedesIntervalCheckWithoutAdmittingStaleStatus() {
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let old = BGHistorySample(status: status(at: now.addingTimeInterval(-BGHistory.retention - 60)))
        let future = BGHistorySample(status: status(at: now.addingTimeInterval(3600)))
        #expect(BGHistory.recording(status(at: now.addingTimeInterval(-120)), in: [old, future], now: now).isEmpty)
        #expect(BGHistory.recording(status(at: now), in: [old, future], now: now).count == 1)
    }
}
