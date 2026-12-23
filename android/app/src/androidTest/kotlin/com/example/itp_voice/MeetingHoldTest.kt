package com.appicator.itp_voice

import android.content.Context
import android.media.AudioManager
import android.os.SystemClock
import android.telecom.Connection
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.hiennv.flutter_callkit_incoming.CallkitConnection
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

/**
 * A Spaces meeting must come back by itself after a cellular call (Caesar 12/23: it stayed on hold for good).
 *
 * Needs an emulator and someone on its console: each time the log says HOLDTEST CALL, run
 * `adb emu gsm call 5551234`; on HOLDTEST HANGUP run `adb emu gsm cancel 5551234`. The test answers the call.
 */
@RunWith(AndroidJUnit4::class)
class MeetingHoldTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app: Context = ins.targetContext.applicationContext
    private val am = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val id = UUID.randomUUID().toString()

    private fun say(m: String) = Log.i("HOLDTEST", m)

    private fun shell(cmd: String) {
        ins.uiAutomation.executeShellCommand(cmd).use { fd ->
            android.os.ParcelFileDescriptor.AutoCloseInputStream(fd).readBytes()
        }
    }

    private fun appWake(name: String, vararg a: Any) {
        ins.runOnMainSync {
            AppWake::class.java.declaredMethods.first { it.name == name && it.parameterTypes.size == a.size }
                .apply { isAccessible = true }.invoke(AppWake, *a)
        }
    }

    private fun state() = CallkitConnection.find(id)?.state
    private fun look() = "connection=${state()?.let { Connection.stateToString(it) }} mode=${am.mode}"

    private fun waitFor(ms: Long, ok: () -> Boolean): Boolean {
        val end = SystemClock.uptimeMillis() + ms
        var last = ""
        while (SystemClock.uptimeMillis() < end) {
            look().let { if (it != last) { last = it; say(it) } }
            if (ok()) return true
            SystemClock.sleep(100)
        }
        return ok()
    }

    @Before fun up() {
        for (p in listOf("POST_NOTIFICATIONS", "RECORD_AUDIO", "BLUETOOTH_CONNECT")) {
            shell("pm grant ${app.packageName} android.permission.$p")
        }
        appWake("meetingStart", app, id, "Harbor room")
        assertTrue("meeting never reached Telecom", waitFor(10000) { state() != null })
        ins.runOnMainSync { CallkitConnection.find(id)!!.markAccepted() }
        assertTrue("meeting never active", waitFor(5000) { state() == Connection.STATE_ACTIVE })
    }

    @After fun down() = appWake("meetingEnd", app)

    private fun cellCall() {
        say("CALL")
        assertTrue("no cellular call rang", waitFor(60000) { am.mode == AudioManager.MODE_RINGTONE || am.mode == AudioManager.MODE_CALL_SCREENING })
        SystemClock.sleep(1500)
        shell("input keyevent KEYCODE_CALL")
        assertTrue("cellular call not answered", waitFor(15000) { am.mode == AudioManager.MODE_IN_CALL })
    }

    private fun comesBack(what: String) =
        assertTrue("$what: ${look()} 25 s after hanging up", waitFor(25000) { state() == Connection.STATE_ACTIVE && am.mode != AudioManager.MODE_IN_CALL })

    @Test fun comesBackAfterEachCall() {
        for ((n, len) in listOf(12000L, 1000L, 12000L).withIndex()) {
            cellCall()
            waitFor(len) { false }
            say("HANGUP")
            comesBack("call ${n + 1}")
            SystemClock.sleep(3000)
        }
    }

    @Test fun staysAwayWhileTheCallIsUp() {
        cellCall()
        waitFor(4000) { state() != Connection.STATE_ACTIVE }
        assertTrue("meeting took over a live cellular call", !waitFor(20000) { state() == Connection.STATE_ACTIVE })
        say("HANGUP")
        comesBack("long call")
    }

    @Test fun leavingDuringTheCallLeavesNothing() {
        cellCall()
        waitFor(8000) { false }
        appWake("meetingEnd", app)
        say("HANGUP")
        assertTrue("meeting registered again after leaving: ${look()}", !waitFor(8000) { state() != null })
    }
}
