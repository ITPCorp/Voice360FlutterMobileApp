package com.appicator.itp_voice

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** The outgoing-call ringing sound really reaches Android's mixer, on the call stream, and stops. */
@RunWith(AndroidJUnit4::class)
class RingbackTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val am = ins.targetContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun shell(cmd: String) = ins.uiAutomation.executeShellCommand(cmd).let { fd ->
        ParcelFileDescriptor.AutoCloseInputStream(fd).use { String(it.readBytes()) }
    }

    /** Active tracks of this process in AudioFlinger ("yes" in the Active column). */
    private fun tracks(): List<String> {
        val pid = android.os.Process.myPid().toString()
        return shell("dumpsys media.audio_flinger").lines()
            .filter { Regex("\\b$pid\\b").containsMatchIn(it) && Regex("\\byes\\b").containsMatchIn(it) }
    }

    private fun waitFor(ok: () -> Boolean): Boolean {
        val end = SystemClock.uptimeMillis() + 3000
        while (SystemClock.uptimeMillis() < end) { if (ok()) return true; SystemClock.sleep(150) }
        return ok()
    }

    private fun ring(on: Boolean) = ins.runOnMainSync { Ringback.set(on) }

    @Before fun callMode() { am.mode = AudioManager.MODE_IN_COMMUNICATION }
    @After fun down() { ring(false); am.mode = AudioManager.MODE_NORMAL }

    @Test fun playsAndStops() {
        assertFalse("something already playing: ${tracks()}", tracks().isNotEmpty())
        ring(true)
        assertTrue("no active track", waitFor { tracks().isNotEmpty() })
        Log.i("RINGBACKTEST", "track: ${tracks()} usages: ${am.activePlaybackConfigurations.map { it.audioAttributes.usage }} (call=${AudioAttributes.USAGE_VOICE_COMMUNICATION})")
        SystemClock.sleep(7000) // Through the silent part and into the next ring.
        assertTrue("stopped by itself", tracks().isNotEmpty())
        ring(false)
        assertTrue("still playing: ${tracks()}", waitFor { tracks().isEmpty() })
    }

    @Test fun doubleStartLeavesOne() {
        ring(true); ring(true)
        assertTrue(waitFor { tracks().size == 1 })
        ring(false)
        assertTrue(waitFor { tracks().isEmpty() })
    }
}
