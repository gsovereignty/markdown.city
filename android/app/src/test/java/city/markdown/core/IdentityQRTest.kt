package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class IdentityQRTest {
    @Test fun encodeAndParseRoundTripPreservesRolesAndRelays() {
        val priv = SyncEngine.newIdentity()
        val nsec = Bech32.encode("nsec", priv)
        val entries = listOf(
            RelayEntry("wss://relay.one.example", read = true, write = true),
            RelayEntry("wss://relay.two.example:8443/path", read = true, write = false),
            RelayEntry("wss://relay.three.example", read = false, write = true),
        )
        val payload = IdentityQR.encode(entries, nsec)
        assertTrue(payload.startsWith("markdowncity://pair/v1?nsec=nsec1"))
        assertTrue(payload.contains("relay=wss%3A%2F%2Frelay.one.example"))
        assertTrue(payload.contains("relay=wss%3A%2F%2Frelay.two.example%3A8443%2Fpath%20read"))
        val parsed = IdentityQR.parse(payload)
        assertEquals(nsec, parsed.nsec)
        assertTrue(priv.contentEquals(parsed.privKey))
        assertEquals(entries, parsed.relays)
        assertEquals(nsec, Bech32.encode("nsec", parsed.privKey))
    }

    @Test fun parseAcceptsRawKeysNostrPrefixAndUriWithQuery() {
        val priv = SyncEngine.newIdentity()
        val nsec = Bech32.encode("nsec", priv)
        val hex = Hex.encode(priv)
        assertTrue(priv.contentEquals(IdentityQR.parse(nsec).privKey))
        assertTrue(priv.contentEquals(IdentityQR.parse("  $hex\n").privKey))
        assertTrue(priv.contentEquals(IdentityQR.parse("nostr:$nsec").privKey))
        assertEquals(
            listOf(RelayEntry("wss://r.example", read = false, write = true)),
            IdentityQR.parse("nsec=$nsec&relay=wss%3A%2F%2Fr.example%20write").relays,
        )
        assertTrue(priv.contentEquals(IdentityQR.parse("connect $nsec now").privKey))
        var threw = false
        try { IdentityQR.parse("not-a-key") } catch (e: Exception) { threw = true }
        assertTrue(threw)
        threw = false
        try { IdentityQR.parse("markdowncity://pair/v1?nsec=not-a-key") } catch (e: Exception) { threw = true }
        assertTrue(threw)
        assertTrue(IdentityQR.looksLikePairingPayload("markdowncity://pair/v1?nsec=$nsec"))
        assertTrue(IdentityQR.looksLikePairingPayload("nsec=$nsec&relay=wss%3A%2F%2Fr.example"))
        assertTrue(IdentityQR.looksLikePairingPayload("nostr:$nsec"))
        assertTrue(!IdentityQR.looksLikePairingPayload(nsec))
        assertTrue(!IdentityQR.looksLikePairingPayload(hex))
    }

    @Test fun encodeCapsRelayHintsAtTen() {
        val priv = SyncEngine.newIdentity()
        val entries = (0 until 14).map { RelayEntry("wss://relay$it.example") }
        val payload = IdentityQR.encode(entries, Bech32.encode("nsec", priv))
        val parsed = IdentityQR.parse(payload)
        assertEquals(10, parsed.relays.size)
        assertEquals("wss://relay0.example", parsed.relays.first().url)
        assertEquals("wss://relay9.example", parsed.relays.last().url)
    }

    @Test fun engineImportFromQRAppliesIdentityAndRelayHints() {
        val storeA = TestStore()
        val privA = SyncEngine.loadOrCreateIdentity(storeA)
        val engineA = SyncEngine(storeA, privA)
        engineA.setRelayText("wss://a.example read\nwss://b.example write")
        val payload = engineA.identityQRPayload()

        val storeB = TestStore()
        val privB = SyncEngine.loadOrCreateIdentity(storeB)
        val engineB = SyncEngine(storeB, privB)
        assertNotEquals(engineB.identityPubHex, engineA.identityPubHex)
        val imported = engineB.importIdentityFromQR(payload)
        assertTrue(privA.contentEquals(imported.privKey))
        assertEquals(engineA.identityPubHex, engineB.identityPubHex)
        assertEquals(engineA.nsec, engineB.nsec)
        assertEquals(engineA.relayEntries, engineB.relayEntries)
        assertEquals("wss://a.example read\nwss://b.example write", engineB.relayText)
        assertTrue(engineB.relayListDirty)
        // Identity and roles persist across reopen.
        val reopened = SyncEngine(storeB, SyncEngine.loadOrCreateIdentity(storeB))
        assertEquals(engineA.identityPubHex, reopened.identityPubHex)
        assertEquals(engineA.relayEntries, reopened.relayEntries)

        // Bare nsec QR keeps the existing relay list.
        val storeC = TestStore()
        val engineC = SyncEngine(storeC, SyncEngine.newIdentity())
        val before = engineC.relayEntries
        engineC.importIdentityFromQR(engineA.nsec)
        assertEquals(engineA.identityPubHex, engineC.identityPubHex)
        assertEquals(before, engineC.relayEntries)
    }
}
