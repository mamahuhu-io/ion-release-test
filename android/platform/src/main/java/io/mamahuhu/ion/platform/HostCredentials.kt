package io.mamahuhu.ion.platform

import io.mamahuhu.ion.data.Host
import io.mamahuhu.ion.data.HostRepository

/** Keep secure storage and host metadata consistent, including endpoint changes. */
class HostCredentials(private val repository: HostRepository, private val secrets: DeviceSecrets) {
    fun save(
        host: Host,
        password: String?,
        privateKey: String?,
        passphrase: String?,
        remember: Boolean,
    ) {
        host.validate()
        for (value in listOfNotNull(password, passphrase)) require(
            value.toByteArray().size <= 4096 &&
                value.none { it == '\n' || it == '\r' || it == '\u0000' }
        ) {
            "凭据不能超过 4096 字节，且不能包含换行或空字符"
        }
        val prior = repository.hosts().firstOrNull { it.id == host.id }
        val changed = prior != null && prior.credentialAccount != host.credentialAccount
        val updates = linkedMapOf<String, String?>()
        if (password != null || !remember || repository.exists || changed)
            updates[host.credentialAccount] = if (remember && !repository.exists) password else null
        if (privateKey != null || host.authentication == "password" || changed)
            updates[host.credentialAccount + ":key"] =
                if (host.authentication == "password") null else privateKey
        if (passphrase != null || repository.exists || host.authentication == "password" || changed)
            updates[host.credentialAccount + ":passphrase"] =
                if (!repository.exists && host.authentication != "password") passphrase else null
        if (changed)
            for (suffix in listOf("", ":key", ":passphrase")) updates[
                checkNotNull(prior).credentialAccount + suffix] = null
        secrets.transaction(updates) {
            repository.save(
                host,
                if (remember) password else "",
                if (host.authentication == "password") "" else passphrase,
            )
        }
    }

    fun delete(host: Host) {
        secrets.transaction(
            listOf("", ":key", ":passphrase").associate { host.credentialAccount + it to null }
        ) {
            repository.delete(host.id)
        }
    }
}
