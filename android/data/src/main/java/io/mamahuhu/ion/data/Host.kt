package io.mamahuhu.ion.data

import java.util.UUID
import org.json.JSONObject

data class Host(
    val id: String = UUID.randomUUID().toString().uppercase(),
    val name: String = "",
    val hostname: String = "",
    val username: String = "",
    val port: Int = 22,
    val group: String = "",
    val tags: String = "",
    val favorite: Boolean = false,
    val authentication: String = "password",
    val lastConnected: Long = 0,
    val alias: String = "ion-" + id.lowercase(),
    val proxyJump: String = "",
    val shareCredentials: Boolean = false,
) {
    val title
        get() = name.ifBlank { hostname }

    val endpoint
        get() = "[${hostname.lowercase()}]:$port"

    val credentialAccount
        get() =
            "$id:$endpoint:$username:$authentication" +
                if (proxyJump.isEmpty()) "" else ":$proxyJump"

    fun validate() {
        require(isSafeAlias(alias)) { "请输入有效且唯一的连接别名" }
        require(hostname.isNotBlank() && hostname.none { it.isWhitespace() || it.isISOControl() }) {
            "请输入有效的主机地址"
        }
        require(username.isNotBlank() && username.none { it.isISOControl() }) { "请输入有效的用户名" }
        require(port in 1..65535) { "端口必须在 1–65535 之间" }
        require(authentication in listOf("password", "privateKey")) { "此认证方式暂不支持" }
    }

    fun json() =
        JSONObject()
            .put("id", id)
            .put("name", name)
            .put("hostname", hostname)
            .put("username", username)
            .put("port", port)
            .put("group", group)
            .put("tags", tags)
            .put("favorite", favorite)
            .put("authentication", authentication)
            .put("lastConnected", lastConnected)
            .put("alias", alias)
            .put("proxyJump", proxyJump)
            .put("shareCredentials", shareCredentials)

    companion object {
        fun isSafeAlias(value: String): Boolean =
            value.isNotEmpty() &&
                value.toByteArray().size <= 1024 &&
                !value.startsWith("-") &&
                value.codePoints().allMatch {
                    Character.isLetterOrDigit(it) ||
                        it.toChar() in "._-" ||
                        Character.getType(it) in
                            setOf(
                                Character.LETTER_NUMBER.toInt(),
                                Character.OTHER_NUMBER.toInt(),
                                Character.NON_SPACING_MARK.toInt(),
                                Character.COMBINING_SPACING_MARK.toInt(),
                                Character.ENCLOSING_MARK.toInt(),
                            )
                }

        fun read(j: JSONObject) =
            Host(
                j.getString("id"),
                j.optString("name"),
                j.getString("hostname"),
                j.getString("username"),
                j.optInt("port", 22),
                j.optString("group"),
                j.optString("tags"),
                j.optBoolean("favorite"),
                j.optString("authentication", "password"),
                j.optLong("lastConnected"),
                j.optString("alias", "ion-" + j.getString("id").lowercase()),
                j.optString("proxyJump"),
                j.optBoolean("shareCredentials"),
            )
    }
}
