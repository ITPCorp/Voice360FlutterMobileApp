package com.appicator.itp_voice

import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.hiennv.flutter_callkit_incoming.CallkitIncomingActivity
import com.hiennv.flutter_callkit_incoming.CallkitIncomingBroadcastReceiver
import com.hiennv.flutter_callkit_incoming.Data
import io.flutter.embedding.engine.FlutterEngine
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

/**
 * The full-screen ringing page (screen off) must go away when the call does (Caesar 12/22: it stayed until he
 * tapped Decline). Needs a device: the bug was in how Android delivers the "call ended" broadcast.
 */
@RunWith(AndroidJUnit4::class)
class RingScreenTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app: Context = ins.targetContext.applicationContext

    companion object { private var engine: FlutterEngine? = null }

    private fun shell(cmd: String) {
        ins.uiAutomation.executeShellCommand(cmd).use { fd ->
            android.os.ParcelFileDescriptor.AutoCloseInputStream(fd).readBytes()
        }
    }

    private fun call(id: String): Bundle = Data(hashMapOf<String, Any?>(
        "id" to id, "nameCaller" to "Test caller", "appName" to "VOICE360", "handle" to "+13055550100",
        "type" to 0, "duration" to 90000L, "extra" to hashMapOf<String, Any?>("call_id" to id),
        "missedCallNotification" to hashMapOf<String, Any?>("showNotification" to false),
        "callingNotification" to hashMapOf<String, Any?>("showNotification" to false),
        "android" to hashMapOf<String, Any?>("isCustomNotification" to false, "isShowFullLockedScreen" to true,
            "isFullScreen" to false, "isImportant" to true, "backgroundColor" to "#0b1f3a"),
    )).toBundle()

    private fun ring(id: String) = app.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentIncoming(app, call(id)))
    private fun missed(id: String) = app.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentTimeout(app, call(id)))

    private fun page(): Activity? {
        var a: Activity? = null
        ins.runOnMainSync {
            val m = ActivityLifecycleMonitorRegistry.getInstance()
            for (s in listOf(Stage.CREATED, Stage.STARTED, Stage.RESUMED, Stage.PAUSED, Stage.STOPPED)) {
                a = a ?: m.getActivitiesInStage(s).firstOrNull { it is CallkitIncomingActivity && !it.isFinishing }
            }
        }
        return a
    }

    private fun waitFor(ms: Long, ok: () -> Boolean): Boolean {
        val end = SystemClock.uptimeMillis() + ms
        while (SystemClock.uptimeMillis() < end) { if (ok()) return true; SystemClock.sleep(100) }
        return ok()
    }

    @Before fun up() {
        shell("pm grant ${app.packageName} android.permission.POST_NOTIFICATIONS")
        shell("appops set --uid ${app.packageName} USE_FULL_SCREEN_INTENT allow")
        ins.runOnMainSync { if (engine == null) engine = FlutterEngine(app) } // attaches the plugin, runs no Dart
        shell("input keyevent KEYCODE_SLEEP")
        SystemClock.sleep(1500)
    }

    @After fun down() {
        ins.runOnMainSync { }
        page()?.let { p -> ins.runOnMainSync { p.finishAndRemoveTask() } }
        waitFor(3000) { page() == null }
    }

    @Test fun closesWhenTheCallStopsRinging() {
        val id = UUID.randomUUID().toString()
        ring(id)
        assertTrue("ringing page never opened", waitFor(10000) { page() != null })
        SystemClock.sleep(2000)
        missed(id)
        assertTrue("ringing page is still up 5 s after the call ended", waitFor(5000) { page() == null })
    }

    @Test fun staysForItsOwnCallWhenAnotherOneEnds() {
        val id = UUID.randomUUID().toString()
        ring(id)
        assertTrue("ringing page never opened", waitFor(10000) { page() != null })
        missed(UUID.randomUUID().toString())
        SystemClock.sleep(2500)
        assertTrue("another call's end closed this one", page() != null)
        missed(id)
        assertTrue("ringing page is still up", waitFor(5000) { page() == null })
    }

    @Test fun nothingLeftWhenTheCallEndsAtOnce() {
        for (gap in listOf(0L, 100L, 300L, 600L)) {
            val id = UUID.randomUUID().toString()
            ring(id)
            SystemClock.sleep(gap)
            missed(id)
            SystemClock.sleep(6000)
            assertNull("page left up, ended $gap ms after the ring", page())
            shell("input keyevent KEYCODE_SLEEP")
            SystemClock.sleep(800)
        }
    }

    @Test fun cancelThatOvertakesItsRingWins() {
        val id = "test.itpvoice.net-" + System.currentTimeMillis()
        AppWake.onPush(app, mapOf("action" to "cancel", "call_id" to id), System.currentTimeMillis())
        AppWake.onPush(app, mapOf("action" to "ring", "call_id" to id, "caller_id_number" to "+13055550100"), System.currentTimeMillis())
        SystemClock.sleep(6000)
        assertEquals("rang for a call that was already over", null, page())
    }
}
