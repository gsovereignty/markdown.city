import XCTest
import CoreImage
import MarkdownCityCore

final class IdentityQRTests: XCTestCase {
    func testEncodeAndParseRoundTripPreservesRolesAndRelays() throws {
        let priv = SyncEngine.newIdentity()
        let nsec = Bech32.encode(hrp: "nsec", data: priv)
        let entries = [
            RelayEntry(url: "wss://relay.one.example", read: true, write: true),
            RelayEntry(url: "wss://relay.two.example:8443/path", read: true, write: false),
            RelayEntry(url: "wss://relay.three.example", read: false, write: true),
        ]
        let payload = IdentityQR.encode(entries: entries, nsec: nsec)
        XCTAssertTrue(payload.hasPrefix("markdowncity://pair/v1?nsec=nsec1"))
        XCTAssertTrue(payload.contains("relay=wss%3A%2F%2Frelay.one.example"))
        XCTAssertTrue(payload.contains("relay=wss%3A%2F%2Frelay.two.example%3A8443%2Fpath%20read"))
        let parsed = try IdentityQR.parse(payload)
        XCTAssertEqual(parsed.nsec, nsec)
        XCTAssertEqual(parsed.privKey, priv)
        XCTAssertEqual(parsed.relays, entries)
        XCTAssertEqual(Bech32.encode(hrp: "nsec", data: parsed.privKey), nsec)
    }

    func testParseAcceptsRawKeysNostrPrefixAndUriWithQuery() throws {
        let priv = SyncEngine.newIdentity()
        let nsec = Bech32.encode(hrp: "nsec", data: priv)
        let hex = Hex.encode(priv)
        XCTAssertEqual(try IdentityQR.parse(nsec).privKey, priv)
        XCTAssertEqual(try IdentityQR.parse("  " + hex + "\n").privKey, priv)
        XCTAssertEqual(try IdentityQR.parse("nostr:" + nsec).privKey, priv)
        XCTAssertEqual(try IdentityQR.parse("nsec=" + nsec + "&relay=wss%3A%2F%2Fr.example%20write").relays, [RelayEntry(url: "wss://r.example", read: false, write: true)])
        XCTAssertEqual(try IdentityQR.parse("connect " + nsec + " now").privKey, priv)
        XCTAssertThrowsError(try IdentityQR.parse("not-a-key"))
        XCTAssertThrowsError(try IdentityQR.parse("markdowncity://pair/v1?nsec=not-a-key"))
        XCTAssertTrue(IdentityQR.looksLikePairingPayload("markdowncity://pair/v1?nsec=" + nsec))
        XCTAssertTrue(IdentityQR.looksLikePairingPayload("nsec=" + nsec + "&relay=wss%3A%2F%2Fr.example"))
        XCTAssertTrue(IdentityQR.looksLikePairingPayload("nostr:" + nsec))
        XCTAssertFalse(IdentityQR.looksLikePairingPayload(nsec))
        XCTAssertFalse(IdentityQR.looksLikePairingPayload(hex))
    }

    func testEncodeCapsRelayHintsAtTen() throws {
        let priv = SyncEngine.newIdentity()
        let entries = (0..<14).map { RelayEntry(url: "wss://relay\($0).example") }
        let payload = IdentityQR.encode(entries: entries, nsec: Bech32.encode(hrp: "nsec", data: priv))
        let parsed = try IdentityQR.parse(payload)
        XCTAssertEqual(parsed.relays.count, 10)
        XCTAssertEqual(parsed.relays.first?.url, "wss://relay0.example")
        XCTAssertEqual(parsed.relays.last?.url, "wss://relay9.example")
    }

    func testEngineImportFromQRAppliesIdentityAndRelayHints() throws {
        let dir = NSTemporaryDirectory() + "/mc-qr-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let storeA = try SQLiteStore(path: dir + "/a.sqlite")
        let privA = try SyncEngine.loadOrCreateIdentity(store: storeA)
        let engineA = try SyncEngine(store: storeA, identityPriv: privA)
        try engineA.setRelayText("wss://a.example read\nwss://b.example write")
        let payload = engineA.identityQRPayload()

        let storeB = try SQLiteStore(path: dir + "/b.sqlite")
        let privB = try SyncEngine.loadOrCreateIdentity(store: storeB)
        let engineB = try SyncEngine(store: storeB, identityPriv: privB)
        XCTAssertNotEqual(engineB.identityPubHex, engineA.identityPubHex)
        let imported = try engineB.importIdentity(fromQR: payload)
        XCTAssertEqual(imported.privKey, privA)
        XCTAssertEqual(engineB.identityPubHex, engineA.identityPubHex)
        XCTAssertEqual(engineB.nsec, engineA.nsec)
        XCTAssertEqual(engineB.relayEntries, engineA.relayEntries)
        XCTAssertEqual(engineB.relayText, "wss://a.example read\nwss://b.example write")
        XCTAssertTrue(engineB.relayListDirty)
        // Identity persisted across reopen.
        let reopened = try SyncEngine(store: try SQLiteStore(path: dir + "/b.sqlite"), identityPriv: SyncEngine.loadOrCreateIdentity(store: try SQLiteStore(path: dir + "/b.sqlite")))
        XCTAssertEqual(reopened.identityPubHex, engineA.identityPubHex)
        XCTAssertEqual(reopened.relayEntries, engineA.relayEntries)

        // Bare nsec QR keeps the existing relay list.
        let engineC = try SyncEngine(store: try SQLiteStore(path: dir + "/c.sqlite"), identityPriv: SyncEngine.newIdentity())
        let before = engineC.relayEntries
        _ = try engineC.importIdentity(fromQR: engineA.nsec)
        XCTAssertEqual(engineC.identityPubHex, engineA.identityPubHex)
        XCTAssertEqual(engineC.relayEntries, before)
    }

    func testQRCodeRendererProducesScannableImage() throws {
        let payload = "markdowncity://pair/v1?nsec=nsec1ree9kn0a3w9dq7h5y5yluxe5n57g7shut632d7vjg7xfsfny7fhqznq5t0"
        let cg = try XCTUnwrap(QRCodeRenderer.makeCGImage(for: payload, scale: 8))
        XCTAssertGreaterThan(cg.width, 100)
        XCTAssertEqual(cg.width, cg.height)
        let ci = CIImage(cgImage: cg)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let features = detector.features(in: ci)
        let messages = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertTrue(messages.contains(payload), "QR did not decode back to payload: \(messages)")
    }
}
