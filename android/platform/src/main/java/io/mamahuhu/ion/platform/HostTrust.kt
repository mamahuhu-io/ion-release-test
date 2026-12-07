package io.mamahuhu.ion.platform

import android.content.Context

/** Trust is local to the full SSH endpoint and is never part of the sync projection. */
class HostTrust(context: Context) {
    private val preferences = context.getSharedPreferences("ssh-host-keys-v1", Context.MODE_PRIVATE)

    data class Record(val endpoint: String, val fingerprint: String)

    fun records(): List<Record> =
        preferences.all.entries
            .mapNotNull { (endpoint, value) -> (value as? String)?.let { Record(endpoint, it) } }
            .sortedBy { it.endpoint }

    fun forget(record: Record) {
        check(preferences.getString(record.endpoint, null) == record.fingerprint) {
            "信任记录已变化，请重新检查"
        }
        check(preferences.edit().remove(record.endpoint).commit())
    }
}
