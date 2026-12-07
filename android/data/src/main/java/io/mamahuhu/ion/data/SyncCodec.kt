package io.mamahuhu.ion.data

import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

/** Wire projection excludes local keys, paths, history and unapproved credentials. */
object SyncCodec {
    fun canonical(value: Any?): String =
        when (value) {
            is JSONObject ->
                value.keys().asSequence().toList().sorted().joinToString(",", "{", "}") {
                    JSONObject.quote(it) + ":" + canonical(value.get(it))
                }
            is JSONArray ->
                (0 until value.length()).joinToString(",", "[", "]") { canonical(value.get(it)) }
            is String -> quote(value)
            null,
            JSONObject.NULL -> "null"
            else -> value.toString()
        }

    private fun quote(value: String): String = buildString {
        append('"')
        for (c in value) when (c) {
            '"' -> append("\\\"")
            '\\' -> append("\\\\")
            '/' -> append("\\/")
            '\b' -> append("\\b")
            '\u000c' -> append("\\f")
            '\n' -> append("\\n")
            '\r' -> append("\\r")
            '\t' -> append("\\t")
            else -> if (c.code < 32) append("\\u%04x".format(c.code)) else append(c)
        }
        append('"')
    }

    fun emptyDocument() = JSONObject().put("version", 1).put("entries", JSONObject())

    private fun hash(bytes: ByteArray) =
        HostRepository.sha(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }

    private fun fingerprint(entry: JSONObject?): JSONObject? =
        entry?.let { original ->
            JSONObject().put("revision", original.getString("revision")).apply {
                for (field in listOf("body", "previous")) if (original.has(field))
                    put(field, hash(VaultCrypto.decode(original.getString(field))))
            }
        }

    fun project(
        payload: JSONObject,
        baseline: JSONObject = emptyDocument(),
    ): Map<String, ByteArray> {
        val result = linkedMapOf<String, ByteArray>()
        val catalog = payload.getJSONObject("catalog")
        val records = catalog.getJSONArray("hosts")
        val profiles = payload.getJSONArray("hosts")
        val groups = catalog.getJSONArray("groups")
        fun add(id: String, value: JSONObject) {
            val encoded = canonical(value).toByteArray()
            val prior =
                baseline
                    .getJSONObject("entries")
                    .optJSONObject(id)
                    ?.optString("body")
                    ?.takeIf { it.isNotBlank() }
                    ?.let(VaultCrypto::decode)
            result[id] =
                if (
                    prior != null &&
                        canonical(JSONObject(prior.toString(Charsets.UTF_8))) == canonical(value)
                )
                    prior
                else encoded
        }
        for (i in 0 until groups.length()) {
            val group = groups.getJSONObject(i)
            val shared =
                JSONObject().put("id", group.getString("id")).put("name", group.getString("name"))
            if (group.has("parentID")) shared.put("parentID", group.getString("parentID"))
            add("group:" + group.getString("id"), shared)
        }
        for (i in 0 until profiles.length()) {
            val profile = profiles.getJSONObject(i)
            val c = profile.getJSONObject("connection")
            val alias = c.getString("alias")
            val record =
                (0 until records.length())
                    .map { records.getJSONObject(it) }
                    .firstOrNull {
                        it.getString("alias") == alias && it.getString("origin") == "managed"
                    } ?: continue
            val share = profile.optBoolean("syncCredentials")
            val connection =
                JSONObject()
                    .put("alias", alias)
                    .put("hostname", c.getString("hostname"))
                    .put("user", c.getString("user"))
                    .put("port", c.getInt("port"))
                    .put("identityFile", "")
                    .put("proxyJump", c.optString("proxyJump"))
            val host =
                JSONObject()
                    .put("id", record.getString("id"))
                    .put("connection", connection)
                    .put("authentication", profile.getString("authentication"))
                    .put("displayName", record.optString("displayName"))
                    .put("tags", record.optJSONArray("tags") ?: JSONArray())
                    .put("favorite", record.optBoolean("favorite"))
                    .put("shareCredentials", share)
            if (record.has("groupID")) host.put("groupID", record.getString("groupID"))
            if (share)
                for (field in listOf("password", "keyPassphrase")) if (profile.has(field))
                    host.put(field, profile.getString(field))
            add("host:" + record.getString("id"), host)
        }
        return result
    }

    fun stage(
        bodies: Map<String, ByteArray>,
        base: JSONObject,
        pending: JSONObject?,
        rules: (Int, ByteArray) -> ByteArray,
    ): JSONObject {
        val entries = JSONArray()
        val b = base.getJSONObject("entries")
        val p = pending?.getJSONObject("entries") ?: JSONObject()
        val ids = b.keys().asSequence().toSet() + bodies.keys
        for (id in ids.sorted()) entries.put(
            JSONObject().put("id", id).apply {
                fingerprint(b.optJSONObject(id))?.let { put("base", it) }
                fingerprint(p.optJSONObject(id))?.let { put("pending", it) }
                bodies[id]?.let { put("body", hash(it)) }
            }
        )
        val decisions =
            JSONObject(
                    rules(
                            1,
                            JSONObject()
                                .put("version", 1)
                                .put("entries", entries)
                                .toString()
                                .toByteArray(),
                        )
                        .toString(Charsets.UTF_8)
                )
                .getJSONArray("decisions")
        val output = JSONObject()
        for (i in 0 until decisions.length()) {
            val decision = decisions.getJSONObject(i)
            val id = decision.getString("id")
            val next =
                when (decision.getString("side")) {
                    "base" -> b.optJSONObject(id)
                    "pending" -> p.optJSONObject(id)
                    "fresh" ->
                        JSONObject().put("revision", HostRepository.uuid()).apply {
                            val bytes = bodies[id]
                            if (bytes != null) put("body", VaultCrypto.encode(bytes))
                            else
                                b.optJSONObject(id)
                                    ?.optString("body")
                                    ?.takeIf { it.isNotEmpty() }
                                    ?.let { put("previous", it) }
                        }
                    else -> error("Invalid staging decision")
                }
            if (next != null) output.put(id, next)
        }
        return JSONObject().put("version", 1).put("entries", output)
    }

    data class Merge(val document: JSONObject, val conflicts: List<String>)

    fun merge(
        base: JSONObject,
        local: JSONObject,
        remote: JSONObject,
        pending: JSONObject?,
        choices: Map<String, Boolean>,
        rules: (Int, ByteArray) -> ByteArray,
    ): Merge {
        val b = base.getJSONObject("entries")
        val l = local.getJSONObject("entries")
        val r = remote.getJSONObject("entries")
        val p = pending?.getJSONObject("entries") ?: JSONObject()
        val entries = JSONArray()
        val ids = (b.keys().asSequence() + l.keys().asSequence() + r.keys().asSequence()).toSet()
        for (id in ids.sorted()) entries.put(
            JSONObject().put("id", id).apply {
                for ((name, values) in
                    listOf("base" to b, "local" to l, "remote" to r, "pending" to p)) fingerprint(
                        values.optJSONObject(id)
                    )
                    ?.let { put(name, it) }
                choices[id]?.let { put("choice", it) }
            }
        )
        val decisions =
            JSONObject(
                    rules(
                            2,
                            JSONObject()
                                .put("version", 1)
                                .put("entries", entries)
                                .toString()
                                .toByteArray(),
                        )
                        .toString(Charsets.UTF_8)
                )
                .getJSONArray("decisions")
        val merged = JSONObject()
        val conflicts = mutableListOf<String>()
        for (i in 0 until decisions.length()) {
            val d = decisions.getJSONObject(i)
            val id = d.getString("id")
            when (d.getString("side")) {
                "local" -> l.optJSONObject(id)?.let { merged.put(id, it) }
                "remote" -> r.optJSONObject(id)?.let { merged.put(id, it) }
                "conflict" -> conflicts.add(id)
                else -> error("Invalid merge decision")
            }
        }
        return Merge(JSONObject().put("version", 1).put("entries", merged), conflicts)
    }

    fun validate(document: JSONObject) {
        require(document.getInt("version") == 1)
        val entries = document.getJSONObject("entries")
        require(entries.length() <= 50_000)
        for (id in entries.keys()) {
            require(id.startsWith("host:") || id.startsWith("group:"))
            UUID.fromString(id.substringAfter(':'))
            val entry = entries.getJSONObject(id)
            UUID.fromString(entry.getString("revision"))
            for (field in listOf("body", "previous")) if (entry.has(field)) {
                val bytes = VaultCrypto.decode(entry.getString(field))
                require(bytes.size <= 32768)
                val body = JsonInput.read(bytes, 32768)
                require(body.getString("id") == id.substringAfter(':'))
                if (id.startsWith("host:")) {
                    val allowed =
                        setOf(
                            "id",
                            "connection",
                            "authentication",
                            "displayName",
                            "groupID",
                            "tags",
                            "favorite",
                            "shareCredentials",
                            "password",
                            "keyPassphrase",
                        )
                    require(body.keys().asSequence().all { it in allowed })
                    val c = body.getJSONObject("connection")
                    require(
                        c.keys().asSequence().all {
                            it in
                                setOf(
                                    "alias",
                                    "hostname",
                                    "user",
                                    "port",
                                    "identityFile",
                                    "proxyJump",
                                )
                        }
                    )
                    require(c.getString("identityFile").isEmpty())
                    require(
                        body.getString("authentication") in
                            setOf("password", "privateKey", "automatic", "agent")
                    )
                    require(
                        body.getBoolean("shareCredentials") ||
                            (!body.has("password") && !body.has("keyPassphrase"))
                    )
                }
            }
        }
    }

    fun apply(document: JSONObject, original: JSONObject): JSONObject {
        validate(document)
        val next = JSONObject(original.toString())
        val catalog = next.getJSONObject("catalog")
        val oldRecords = catalog.getJSONArray("hosts")
        val oldProfiles = next.getJSONArray("hosts")
        val groups = JSONArray()
        val records = JSONArray()
        val profiles = JSONArray()
        for (id in document.getJSONObject("entries").keys().asSequence().sorted()) {
            val entry = document.getJSONObject("entries").getJSONObject(id)
            if (!entry.has("body")) continue
            val body = JsonInput.read(VaultCrypto.decode(entry.getString("body")), 32768)
            if (id.startsWith("group:")) {
                groups.put(body)
                continue
            }
            val old =
                (0 until oldRecords.length())
                    .map { oldRecords.getJSONObject(it) }
                    .firstOrNull { it.getString("id") == body.getString("id") }
            val profile =
                old?.let { record ->
                    (0 until oldProfiles.length())
                        .map { oldProfiles.getJSONObject(it) }
                        .firstOrNull {
                            it.getJSONObject("connection").getString("alias") ==
                                record.getString("alias")
                        }
                }
            val c = body.getJSONObject("connection")
            val oldC = profile?.getJSONObject("connection")
            val same =
                oldC != null &&
                    listOf("hostname", "user", "port", "proxyJump").all {
                        oldC.opt(it) == c.opt(it)
                    } &&
                    profile.getString("authentication") == body.getString("authentication")
            val record =
                JSONObject()
                    .put("id", body.getString("id"))
                    .put("alias", c.getString("alias"))
                    .put("source", "ion-android-managed")
                    .put("origin", "managed")
                    .put("displayName", body.getString("displayName"))
                    .put("tags", body.getJSONArray("tags"))
                    .put("favorite", body.getBoolean("favorite"))
            if (body.has("groupID")) record.put("groupID", body.getString("groupID"))
            if (same && old?.has("lastConnected") == true)
                record.put("lastConnected", old.getDouble("lastConnected"))
            records.put(record)
            c.put("identityFile", if (same) oldC?.optString("identityFile") ?: "" else "")
            val updated =
                JSONObject()
                    .put("connection", c)
                    .put("authentication", body.getString("authentication"))
                    .put("syncCredentials", body.getBoolean("shareCredentials"))
            if (
                body.getString("authentication") == "privateKey" &&
                    c.getString("identityFile").isEmpty()
            )
                updated.put("requiresKeyBinding", true)
            for (field in listOf("password", "keyPassphrase")) {
                if (body.getBoolean("shareCredentials") && body.has(field))
                    updated.put(field, body.getString(field))
                else if (
                    !body.getBoolean("shareCredentials") && same && profile?.has(field) == true
                )
                    updated.put(field, profile.getString(field))
            }
            profiles.put(updated)
        }
        // External SSH configuration records belong to this device and do not sync.
        val syncedAliases =
            (0 until records.length()).map { records.getJSONObject(it).getString("alias") }.toSet()
        val groupIDs =
            (0 until groups.length()).map { groups.getJSONObject(it).getString("id") }.toSet()
        for (i in 0 until oldRecords.length()) {
            val external = oldRecords.getJSONObject(i)
            if (external.optString("origin") != "external") continue
            require(external.getString("alias") !in syncedAliases) { "同步别名与本机外部 SSH 配置冲突，请先重命名" }
            val kept = JSONObject(external.toString())
            if (kept.has("groupID") && kept.getString("groupID") !in groupIDs)
                kept.remove("groupID")
            records.put(kept)
        }
        catalog.put("groups", groups).put("hosts", records)
        next.put("hosts", profiles)
        HostRepository.validatePayload(next)
        return next
    }
}
