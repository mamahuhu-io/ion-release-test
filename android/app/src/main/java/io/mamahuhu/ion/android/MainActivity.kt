package io.mamahuhu.ion.android

import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.ViewModelProvider

class MainActivity : FragmentActivity() {
    private val model by lazy { ViewModelProvider(this)[AppModel::class.java] }

    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(Localization.context(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { IonApp(model, this) }
    }

    override fun onStart() {
        super.onStart()
        model.foreground(true)
    }

    override fun onStop() {
        if (!isChangingConfigurations) model.foreground(false, model.externalInteraction)
        super.onStop()
    }
}
