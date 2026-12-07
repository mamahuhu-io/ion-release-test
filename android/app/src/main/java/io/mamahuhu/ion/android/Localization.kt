package io.mamahuhu.ion.android

import android.content.Context
import android.content.res.Configuration
import java.util.Locale

/** Keep only an application context; terminal and host content are never translated. */
internal object Localization {
    private lateinit var resources: android.content.res.Resources

    fun context(base: Context): Context {
        val selection =
            base.getSharedPreferences("appearance-v1", 0).getString("language", "system")
        if (selection == "system" || selection == null) return base
        return base.createConfigurationContext(
            Configuration(base.resources.configuration).apply {
                setLocale(Locale.forLanguageTag(selection))
            }
        )
    }

    fun configure(base: Context) {
        resources = context(base.applicationContext).resources
    }

    private val patterns by lazy {
        localizationKeys
            .filterKeys { it.contains("%1\$s") }
            .map { (key, id) ->
                val parts = key.split(Regex("%[0-9]+\\\$s"))
                Regex(
                    parts.joinToString("(.*?)", "^", "$") { Regex.escape(it) },
                    RegexOption.DOT_MATCHES_ALL,
                ) to id
            }
    }

    fun get(source: String, args: Array<out Any>): String {
        localizationKeys[source]?.let { id ->
            return if (args.isEmpty()) resources.getString(id) else resources.getString(id, *args)
        }
        if (args.isEmpty())
            for ((pattern, id) in patterns) {
                val match = pattern.matchEntire(source) ?: continue
                return resources.getString(id, *match.groupValues.drop(1).toTypedArray())
            }
        return source
    }
}

internal fun tr(source: String): String = Localization.get(source, emptyArray())

internal fun trf(source: String, vararg args: Any): String = Localization.get(source, args)
