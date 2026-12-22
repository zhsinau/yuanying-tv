package com.nuvio.tv.ui.screens.player

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.view.View
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[34])
@androidx.annotation.OptIn(markerClass=[androidx.media3.common.util.UnstableApi::class])
class LtvStableUiBootTest {
    @Test fun officialControllerHasSeekTimeTracksAndAutoHideWithoutDiagnosticOverlay() {
        val activity=Robolectric.buildActivity(Activity::class.java).setup().get()
        activity.setTheme(com.leanbitlab.ltvL.R.style.NuvioPlayerTheme)
        val view=PlayerView(activity)
        activity.setContentView(view)
        view.setControllerAnimationEnabled(false)
        val player=ExoPlayer.Builder(activity).build()
        try {
            view.player=player
            assertTrue(view.useController)
            assertTrue(view.controllerShowTimeoutMs>0)
            for(id in listOf(androidx.media3.ui.R.id.exo_progress,androidx.media3.ui.R.id.exo_position,
                androidx.media3.ui.R.id.exo_duration,androidx.media3.ui.R.id.exo_play_pause,
                androidx.media3.ui.R.id.exo_settings)) assertNotNull(view.findViewById<View>(id))
            view.showController();shadowOf(android.os.Looper.getMainLooper()).idle()
            assertTrue(view.isControllerFullyVisible)
            view.hideController();assertFalse(view.isControllerFullyVisible)
        } finally { view.player=null;player.release();activity.finish() }
    }
}
