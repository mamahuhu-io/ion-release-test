package io.mamahuhu.ion.data

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ModelTest {
    @Test
    fun aliasesMatchPortableSshConfigurationRules() {
        assertTrue(Host.isSafeAlias("prod-cn_01.example"))
        assertTrue(Host.isSafeAlias("生产-01"))
        for (invalid in
            listOf(
                "",
                "-option",
                "host name",
                "host#comment",
                "host\ncommand",
                "wild*",
            )) assertFalse(Host.isSafeAlias(invalid))
    }

    @Test
    fun sharedCredentialRemovalDoesNotResurrectLocalSecret() {
        val payload = HostRepository.emptyPayload()
        val id = HostRepository.uuid()
        payload
            .getJSONObject("catalog")
            .getJSONArray("hosts")
            .put(
                JSONObject()
                    .put("id", id)
                    .put("alias", "shared-test")
                    .put("origin", "managed")
                    .put("displayName", "Shared")
                    .put("favorite", false)
                    .put("tags", org.json.JSONArray())
            )
        payload
            .getJSONArray("hosts")
            .put(
                JSONObject()
                    .put(
                        "connection",
                        JSONObject()
                            .put("alias", "shared-test")
                            .put("hostname", "example.test")
                            .put("user", "deploy")
                            .put("port", 22)
                            .put("identityFile", "")
                            .put("proxyJump", ""),
                    )
                    .put("authentication", "password")
                    .put("syncCredentials", true)
                    .put("password", "old-shared-secret")
                    .put("keyPassphrase", "old-phrase")
            )
        val body =
            JSONObject(SyncCodec.project(payload).getValue("host:$id").toString(Charsets.UTF_8))
        body.remove("password")
        body.remove("keyPassphrase")
        fun document() =
            SyncCodec.emptyDocument().apply {
                getJSONObject("entries")
                    .put(
                        "host:$id",
                        JSONObject()
                            .put("revision", HostRepository.uuid())
                            .put("body", VaultCrypto.encode(body.toString().toByteArray())),
                    )
            }
        val cleared = SyncCodec.apply(document(), payload).getJSONArray("hosts").getJSONObject(0)
        assertFalse(cleared.has("password"))
        assertFalse(cleared.has("keyPassphrase"))
        body.put("shareCredentials", false)
        val private = SyncCodec.apply(document(), payload).getJSONArray("hosts").getJSONObject(0)
        assertEquals("old-shared-secret", private.getString("password"))
    }

    @Test
    fun groupProjectionOmitsUnknownLocalFields() {
        val payload = HostRepository.emptyPayload()
        val id = HostRepository.uuid()
        payload
            .getJSONObject("catalog")
            .getJSONArray("groups")
            .put(
                JSONObject()
                    .put("id", id)
                    .put("name", "Production")
                    .put("localPrivateNote", "never-sync")
            )
        val projected = SyncCodec.project(payload).getValue("group:$id").toString(Charsets.UTF_8)
        assertFalse(projected.contains("never-sync"))
        assertFalse(projected.contains("localPrivateNote"))
    }

    @Test
    fun syncRetainsDeviceOwnedExternalMetadata() {
        val payload = HostRepository.emptyPayload()
        val external =
            JSONObject()
                .put("id", HostRepository.uuid())
                .put("alias", "local-external")
                .put("origin", "external")
                .put("source", "/local/config")
                .put("groupID", HostRepository.uuid())
        payload.getJSONObject("catalog").getJSONArray("hosts").put(external)
        val applied = SyncCodec.apply(SyncCodec.emptyDocument(), payload)
        val kept = applied.getJSONObject("catalog").getJSONArray("hosts").getJSONObject(0)
        assertEquals("local-external", kept.getString("alias"))
        assertFalse(kept.has("groupID"))
        assertEquals(0, SyncCodec.project(applied).size)
    }

    @Test
    fun credentialsAreBoundToDestination() {
        val host = Host(hostname = "example.test", username = "deploy")
        assertNotEquals(host.credentialAccount, host.copy(username = "root").credentialAccount)
        assertNotEquals(
            host.credentialAccount,
            host.copy(hostname = "other.test").credentialAccount,
        )
        assertNotEquals(host.credentialAccount, host.copy(port = 2222).credentialAccount)
        assertNotEquals(
            host.credentialAccount,
            host.copy(authentication = "privateKey").credentialAccount,
        )
    }

    @Test
    fun cloudProjectionDoesNotLeakLocalMaterial() {
        val payload = HostRepository.emptyPayload()
        val id = HostRepository.uuid()
        payload
            .getJSONObject("catalog")
            .getJSONArray("hosts")
            .put(
                JSONObject()
                    .put("id", id)
                    .put("alias", "test")
                    .put("source", "/private/local/config")
                    .put("origin", "managed")
                    .put("displayName", "Test")
                    .put("tags", org.json.JSONArray())
                    .put("favorite", false)
                    .put("lastConnected", 123)
            )
        payload
            .getJSONArray("hosts")
            .put(
                JSONObject()
                    .put(
                        "connection",
                        JSONObject()
                            .put("alias", "test")
                            .put("hostname", "example.test")
                            .put("user", "deploy")
                            .put("port", 22)
                            .put("identityFile", "/private/key")
                            .put("proxyJump", ""),
                    )
                    .put("authentication", "privateKey")
                    .put("password", "local-password")
                    .put("keyPassphrase", "local-passphrase")
                    .put("syncCredentials", false)
            )
        val projected = SyncCodec.project(payload).values.single().toString(Charsets.UTF_8)
        for (forbidden in
            listOf(
                "/private",
                "local-password",
                "local-passphrase",
                "lastConnected",
                "source",
            )) assertFalse(projected.contains(forbidden))
        val entry =
            JSONObject()
                .put("revision", HostRepository.uuid())
                .put("body", VaultCrypto.encode(projected.toByteArray()))
        SyncCodec.validate(
            SyncCodec.emptyDocument().apply { getJSONObject("entries").put("host:" + id, entry) }
        )
    }

    @Test
    fun tamperedPayloadFailsAuthentication() {
        val key = ByteArray(32) { it.toByte() }
        val id = "11111111-2222-4333-8444-555555555555"
        val encrypted = VaultCrypto.seal("record".toByteArray(), key, id, "payload")
        assertEquals(
            "record",
            VaultCrypto.open(encrypted, key, id, "payload").toString(Charsets.UTF_8),
        )
        encrypted[20] = (encrypted[20].toInt() xor 1).toByte()
        assertThrows(Exception::class.java) { VaultCrypto.open(encrypted, key, id, "payload") }
        assertThrows(Exception::class.java) { VaultCrypto.open(encrypted, key, id, "cloud-sync") }
    }

    @Test
    fun strictJsonRejectsAmbiguousAndMalformedInput() {
        for (invalid in
            listOf(
                """{"version":1,"version":2}""",
                """{"x":01}""",
                """{"x":true,}""",
                """{'x':1}""",
                """{"x":NaN}""",
            )) {
            assertThrows(Exception::class.java) { JsonInput.read(invalid.toByteArray()) }
        }
        assertEquals(
            1,
            JsonInput.read("""{"version":1,"name":"中文"}""".toByteArray()).getInt("version"),
        )
        assertThrows(Exception::class.java) {
            JsonInput.read(byteArrayOf(123, 34, 120, 34, 58, 34, 0xff.toByte(), 34, 125))
        }
    }
}
