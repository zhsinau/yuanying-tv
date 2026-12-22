package com.nuvio.tv.ui.screens.player

import android.content.Intent
import android.view.KeyEvent
import com.leanbitlab.ltvL.LauncherAccessibilityService
import io.flutter.plugin.common.MethodChannel
import io.mockk.mockk
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

class HomeTestService : LauncherAccessibilityService() {
    fun key(event:KeyEvent)=super.onKeyEvent(event)
}
@RunWith(RobolectricTestRunner::class)
@Config(sdk=[34])
class LtvHomeNavigationTest {
    @Test fun homeFinishesExistingPlayerBeforeExplicitNavigationAndDoesNotRecreateTask() {
        val service=Robolectric.buildService(HomeTestService::class.java).create()
        LtvNuvioSession.begin("home-test",mapOf("url" to "https://example.invalid/media","identity" to "file","size" to 9000000000L),mockk<MethodChannel>(relaxed=true))
        var released=false
        LtvNuvioSession.current!!.onClose={released=true}
        try {
            assertTrue(service.get().key(KeyEvent(KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_HOME)))
            assertTrue(released)
            val intent=shadowOf(service.get()).nextStartedActivity
            assertTrue(intent.getBooleanExtra("ltv_home_navigation",false))
            assertNotEquals(0,intent.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP)
            assertEquals(0,intent.flags and Intent.FLAG_ACTIVITY_CLEAR_TASK)
            assertTrue(service.get().key(KeyEvent(KeyEvent.ACTION_UP,KeyEvent.KEYCODE_HOME)))
            assertNull(shadowOf(service.get()).nextStartedActivity)
        } finally { LtvNuvioSession.end("home-test");service.destroy() }
    }
}
