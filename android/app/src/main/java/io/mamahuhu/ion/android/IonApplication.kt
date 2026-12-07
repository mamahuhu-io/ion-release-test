package io.mamahuhu.ion.android

import android.app.Application
import android.content.Intent
import androidx.compose.runtime.mutableStateListOf
import androidx.core.content.ContextCompat
import io.mamahuhu.ion.platform.SshSession
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first

open class IonApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Localization.configure(this)
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        Localization.configure(this)
    }

    val sessions = mutableStateListOf<SshSession>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    fun watch(session: SshSession) {
        scope.launch {
            session.alive.first { !it }
            runCatching { updateSessionService() }
        }
    }

    private val preferences
        get() = getSharedPreferences("session-policy-v1", MODE_PRIVATE)

    var backgroundEnabled: Boolean
        get() = preferences.getBoolean("background", false)
        set(value) {
            preferences.edit().putBoolean("background", value).apply()
            updateSessionService()
        }

    fun updateSessionService() {
        val intent = Intent(this, SessionService::class.java)
        if (backgroundEnabled && sessions.any { it.alive.value })
            ContextCompat.startForegroundService(this, intent)
        else stopService(intent)
    }
}
