package io.mamahuhu.ion.android

import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.espresso.Espresso
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Read-only navigation checks on the separate debug package; no saved hosts are changed. */
@RunWith(AndroidJUnit4::class)
class UiNavigationTest {
    companion object {
        @org.junit.BeforeClass
        @JvmStatic
        fun debugPackageOnly() {
            org.junit.Assume.assumeTrue(
                "Compose navigation is tested on the separate debug package",
                BuildConfig.DEBUG,
            )
        }
    }

    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun appearanceChangesRemainDraftUntilSaved() {
        lateinit var model: AppModel
        compose.activityRule.scenario.onActivity {
            model = androidx.lifecycle.ViewModelProvider(it)[AppModel::class.java]
        }
        val original = model.fontSize
        compose.onNodeWithContentDescription(tr("设置")).performClick()
        compose
            .onNode(hasScrollToIndexAction())
            .performScrollToNode(hasContentDescription(tr("增大字号")))
        compose.onNodeWithContentDescription(tr("增大字号")).performClick()
        compose.runOnIdle { org.junit.Assert.assertEquals(original, model.fontSize) }
        Espresso.pressBack()
        compose.onNodeWithContentDescription(tr("设置")).performClick()
        val label = trf("终端字号 %1\$s", original.toInt())
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText(label))
        compose.onNodeWithText(label).assertIsDisplayed()
    }

    @Test
    fun homeUsesToolbarDestinationsAndGroupedSettings() {
        compose.onNodeWithText(tr("终端会话")).assertIsDisplayed()
        compose.onNodeWithContentDescription(tr("设置")).performClick()
        compose.onNodeWithText(tr("跨设备")).assertIsDisplayed()
        compose.onNodeWithText(tr("SSH 保险库同步")).performClick()
        compose.onNodeWithText(tr("同步状态")).assertIsDisplayed()
        compose.onNodeWithText(tr("配置 WebDAV")).performClick()
        compose.onNodeWithText(tr("服务器")).assertIsDisplayed()
        compose.onNodeWithText(tr("保存并测试")).assertIsDisplayed()
        Espresso.pressBack()
        compose.onNodeWithText(tr("同步状态")).assertIsDisplayed()
        Espresso.pressBack()
        compose.onNodeWithText(tr("跨设备")).assertIsDisplayed()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText(tr("服务器信任记录")))
        compose.onNodeWithText(tr("服务器信任记录")).performClick()
        compose.onNodeWithContentDescription(tr("返回")).performClick()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText(tr("隐私说明")))
        compose.onNodeWithText(tr("隐私说明")).performClick()
        compose.onNodeWithText(tr("privacy_policy")).assertExists()
        Espresso.pressBack()
        compose.onNodeWithContentDescription(tr("返回终端")).performClick()
        compose.onNodeWithContentDescription(tr("主机管理")).performClick()
        compose.onNodeWithContentDescription(tr("添加主机")).performClick()
        compose.onNodeWithText(tr("连接")).assertIsDisplayed()
        compose.onNodeWithText(tr("主机地址")).assertIsDisplayed()
        compose.onNodeWithText(tr("保存")).assertIsDisplayed()
        Espresso.pressBack()
        compose.onNodeWithText(tr("SSH 主机")).assertIsDisplayed()
    }
}
