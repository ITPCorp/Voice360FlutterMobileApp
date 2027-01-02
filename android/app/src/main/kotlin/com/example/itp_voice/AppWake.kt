package com.appicator.itp_voice

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.telecom.Connection
import android.util.Log
import com.cloudwebrtc.webrtc.audio.AudioSwitchManager
import com.hiennv.flutter_callkit_incoming.CallkitConnection
import com.hiennv.flutter_callkit_incoming.CallkitIncomingBroadcastReceiver
import com.hiennv.flutter_callkit_incoming.Data
import com.hiennv.flutter_callkit_incoming.FlutterCallkitIncomingPlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * App-wake, Android half (CONTRACT.md in the workbench .scratch/app-wake).
 *
 * A high-priority FCM data message `type=voice360_call` arrives in
 * [AppWakeMessagingService]. On `ring` this shows the incoming call at once
 * (flutter_callkit_incoming: self-managed Telecom connection + full-screen
 * intent notification), makes sure the app's single Flutter engine is running
 * (starting it with no screen when the app was killed) and hands the push to
 * Dart over the `voice360/app_wake` channel, where CallWakeService registers
 * SIP and takes the INVITE. On `cancel` it takes the call UI down as missed,
 * unless the call was already answered or ended here.
 */
object AppWake {
    const val TAG = "AppWake"
    const val PUSH_TYPE = "voice360_call"
    // Same id audio_service caches its engine under (AudioServicePlugin.
    // getFlutterEngine): with any other id audio_service starts a SECOND engine
    // that runs main() again, so the app would have two Dart isolates.
    private const val ENGINE_ID = "audio_service_engine"
    private const val CHANNEL = "voice360/app_wake"
    private const val PREFS = "voice360_app_wake"
    private const val KEY_ENDED = "ended_call_ids"

    private val main = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var channel: MethodChannel? = null
    private var dartReady = false
    private val queue = mutableListOf<Map<String, Any?>>()

    /** call_id -> "ringing" | "answered", for calls shown in this process. */
    private val active = mutableMapOf<String, String>()

    /** call_id -> (number, name), so the missed-call notice names the caller. */
    private val callers = mutableMapOf<String, Pair<String, String>>()

    fun uuidFor(callId: String): String =
        UUID.nameUUIDFromBytes("voice360:$callId".toByteArray()).toString()

    /** The process-wide engine; MainActivity attaches to the same one. Main thread only. */
    fun engine(context: Context): FlutterEngine {
        val app = context.applicationContext
        appContext = app
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let {
            // audio_service may have created it first; make sure our channel is on it.
            if (boundEngine !== it) bindChannel(it)
            return it
        }
        val engine = FlutterEngine(app)
        bindChannel(engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        Log.d(TAG, "Flutter engine started")
        return engine
    }

    private var boundEngine: FlutterEngine? = null

    private fun bindChannel(engine: FlutterEngine) {
        boundEngine = engine
        dartReady = false
        // livekit_client turns flutter_webrtc's audio management off when it
        // attaches (plugins attach inside the FlutterEngine constructor). SIP
        // calls and Spaces meetings both run on flutter_webrtc's AudioSwitch +
        // Telecom, so switch it back on (lib/spaces/spaces_audio.dart).
        try {
            AudioSwitchManager.setAudioSessionManagementEnabled(true)
        } catch (e: Throwable) {
            Log.w(TAG, "could not re-enable flutter_webrtc audio management: ${e.message}")
        }
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        appContext?.let { AudioRoutes.install(it) }
        // Live route changes (a Bluetooth device connects or drops) for an open
        // audio picker. Dart re-reads the route; nothing is queued while it is away.
        AudioRoutes.onChange = { uuid ->
            if (channel === ch && dartReady) ch.invokeMethod("onEvent", mapOf("event" to "audioRoute", "uuid" to uuid))
        }
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "ready" -> {
                        dartReady = true
                        val events = ArrayList(queue)
                        queue.clear()
                        result.success(mapOf("events" to events))
                    }
                    "endCall" -> {
                        val callId = call.argument<String>("call_id") ?: ""
                        endUi(appContext, callId,
                            call.argument<String>("reason") ?: "ended")
                        result.success(null)
                    }
                    "connected" -> {
                        val callId = call.argument<String>("call_id") ?: ""
                        active[callId] = "answered"
                        val ctx = appContext
                        if (ctx != null) {
                            ctx.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentConnected(
                                ctx, callData(callId, "", "").toBundle()))
                        }
                        result.success(null)
                    }
                    "markEnded" -> {
                        val callId = call.argument<String>("call_id") ?: ""
                        appContext?.let { markEnded(it, callId) }
                        result.success(null)
                    }
                    "fsiAllowed" -> result.success(appContext?.let { FullScreenCalls.allowed(it) })
                    "openFsiSettings" -> result.success(appContext?.let { FullScreenCalls.openSettings(it) } == true)
                    "callOngoing" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        appContext?.let { CallOngoingService.startOrUpdate(it, args) }
                        result.success(null)
                    }
                    "setCallProximity" -> {
                        appContext?.let { CallProximity.setEligible(it, call.argument<Boolean>("eligible") == true, call.argument<String>("uuid")) }
                        result.success(null)
                    }
                    "audioRoute" -> {
                        val ctx = appContext
                        result.success(ctx?.let {
                            AudioRoutes.state(it, call.argument<String>("uuid")).also { route -> CallProximity.route(it, route) }
                        })
                    }
                    "setAudioRoute" -> {
                        if (call.argument<String>("route") != "earpiece") CallProximity.release()
                        // true = done natively (Telecom, or a pinned Bluetooth device);
                        // false = Dart switches through WebRTC.
                        val ctx = appContext
                        result.success(ctx != null && AudioRoutes.select(ctx, call.argument<String>("uuid"),
                            call.argument<String>("route") ?: "earpiece", call.argument<String>("device")))
                    }
                    "ringback" -> {
                        Ringback.set(call.argument<Boolean>("on") == true)
                        result.success(null)
                    }
                    "callEnded" -> {
                        Ringback.stop()
                        appContext?.let { CallOngoingService.stop(it); AudioRoutes.callEnded(it) }
                        result.success(null)
                    }
                    "meetingStart" -> {
                        val ctx = appContext
                        result.success(ctx != null && meetingStart(ctx, call.argument<String>("call_id") ?: "",
                            call.argument<String>("name") ?: "Voice360 meeting"))
                    }
                    "meetingConnected" -> {
                        val ctx = appContext
                        val d = meeting
                        if (ctx != null && d != null) {
                            ctx.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentConnected(ctx, d.toBundle()))
                        }
                        result.success(null)
                    }
                    "meetingUpdate" -> {
                        val ctx = appContext
                        if (ctx != null && meeting != null) {
                            meetingName = call.argument<String>("name") ?: meetingName
                            MeetingOngoingService.startOrUpdate(ctx, meetingName,
                                call.argument<Boolean>("muted") == true,
                                call.argument<String>("status") ?: "In meeting", meetingStartedAt)
                        }
                        result.success(null)
                    }
                    "meetingMute" -> result.success(null) // Android: the notification shows it (meetingUpdate).
                    "meetingResume" -> {
                        appContext?.let { meetingResume(it) }
                        result.success(null)
                    }
                    "meetingEnd" -> {
                        appContext?.let { meetingEnd(it) }
                        result.success(null)
                    }
                    "getVoipToken" -> result.success(null)
                    "beginBackground", "endBackground" -> result.success(null)
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.w(TAG, "channel ${call.method} failed: ${e.message}")
                result.error("app_wake", e.message, null)
            }
        }
    }


    /** Called on an FCM worker thread. Waits (max 4 s) for the main-thread work. */
    fun onPush(context: Context, data: Map<String, String>, receivedAtMs: Long) {
        appContext = context.applicationContext
        val done = CountDownLatch(1)
        main.post {
            try {
                handlePush(context.applicationContext, data, receivedAtMs)
            } catch (e: Exception) {
                Log.e(TAG, "push handling failed", e)
            } finally {
                done.countDown()
            }
        }
        try {
            done.await(4, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
        }
    }

    private fun handlePush(context: Context, data: Map<String, String>, receivedAtMs: Long) {
        val action = data["action"] ?: ""
        val callId = data["call_id"] ?: ""
        if (callId.isEmpty()) return
        val cold = FlutterEngineCache.getInstance().get(ENGINE_ID) == null
        Log.d(TAG, "push $action $callId (engine ${if (cold) "cold" else "running"})")
        val result: String
        when (action) {
            "ring" -> {
                when {
                    isEnded(context, callId) -> {
                        Log.d(TAG, "ring for ended call $callId ignored")
                        return
                    }
                    active.containsKey(callId) -> {
                        Log.d(TAG, "duplicate ring $callId")
                        return
                    }
                }
                // Engine first: the plugin instance that draws the call UI
                // lives on an engine.
                engine(context)
                active[callId] = "ringing"
                callers[callId] = Pair(data["caller_id_number"] ?: "", data["caller_id_name"] ?: "")
                if (callers.size > 30) callers.remove(callers.keys.first())
                val d = callData(callId, data["caller_id_number"] ?: "", data["caller_id_name"] ?: "")
                val plugin = FlutterCallkitIncomingPlugin.getInstance()
                if (plugin != null) {
                    plugin.showIncomingNotification(d)
                } else {
                    context.sendBroadcast(
                        CallkitIncomingBroadcastReceiver.getIntentIncoming(context, d.toBundle()))
                }
                result = "shown"
            }
            "cancel" -> {
                val state = active[callId]
                result = when {
                    state == null -> {
                        // F4, or the cancel overtook its ring (FCM keeps no order): remember it,
                        // or the ring that lands next would show for a call that is over.
                        markEnded(context, callId)
                        "ignored (not active here)"
                    }
                    state == "answered" -> "ignored (answered)"
                    else -> {
                        endUi(context, callId, "missed")
                        "ended"
                    }
                }
                Log.d(TAG, "cancel $callId: $result")
                if (state == null || state == "answered") {
                    // Nothing for Dart to do unless the engine is up anyway.
                    if (FlutterEngineCache.getInstance().get(ENGINE_ID) == null) return
                }
            }
            else -> return
        }
        val event = HashMap<String, Any?>(data)
        event["event"] = "push"
        event["uuid"] = uuidFor(callId)
        event["received_at_ms"] = receivedAtMs.toString()
        event["native_result"] = result
        event["cold_start"] = if (cold) "1" else "0"
        sendToDart(event)
    }

    // ─────────────── Spaces meeting as a self-managed Telecom call ───────────────

    private var meeting: Data? = null
    private var meetingName = ""
    private var meetingStartedAt = 0L

    /**
     * Register the meeting with Telecom as an outgoing self-managed call (the
     * plugin's CallkitConnectionService: Telecom holds it for a cellular call,
     * startCellWatch resumes it after) and start the meeting foreground service.
     */
    private fun meetingStart(context: Context, id: String, name: String): Boolean {
        if (id.isEmpty()) return false
        meeting?.let { meetingEnd(context) }
        engine(context) // the plugin instance lives on the engine
        val args = hashMapOf<String, Any?>(
            "id" to id,
            "nameCaller" to name,
            "appName" to "VOICE360",
            "handle" to "Voice360 Spaces",
            "type" to 0,
            "extra" to hashMapOf<String, Any?>("spaces" to "1"),
            "callingNotification" to hashMapOf<String, Any?>("showNotification" to false),
            "missedCallNotification" to hashMapOf<String, Any?>("showNotification" to false),
            "android" to hashMapOf<String, Any?>("isCustomNotification" to false),
        )
        val d = Data(args)
        meeting = d
        meetingName = name
        meetingStartedAt = System.currentTimeMillis()
        context.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentStart(context, d.toBundle()))
        MeetingOngoingService.startOrUpdate(context, name, false, "Connecting…", meetingStartedAt)
        startCellWatch(context)
        Log.d(TAG, "meeting $id started ($name)")
        return true
    }

    /**
     * Cellular calls and the meeting. The app has no phone permission, so the
     * audio mode is the only sign of a cellular call (MODE_IN_CALL).
     *
     * Caesar 12/23 (S24 Ultra, Android 17): a meeting stayed on hold for good
     * after a cellular call. Not reproduced on an API 35 emulator, so this does
     * not trust any single sign that the call is over:
     *  - Telecom's HOLDING state can re-apply the last mode (MODE_IN_CALL) for
     *    as long as we are held, so a held meeting leaves Telecom; the mode then
     *    follows the cellular call alone and the meeting registers again after.
     *    The meeting itself (LiveKit + MeetingOngoingService) runs on throughout.
     *  - with no cellular call, a connection still on hold is resumed, and Dart
     *    is told again that an active one is not on hold (a lost event).
     *
     * Also a backstop: on an emulator Telecom once left the meeting ACTIVE
     * under an answered cellular call.
     */
    private var cellWatch: Runnable? = null
    private var cellHeld = false
    private var heldPolls = 0
    private var steppedAside = false
    private var sawHold = false
    private var clearPolls = 0

    private fun startCellWatch(context: Context) {
        stopCellWatch()
        val am = context.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        val r = object : Runnable {
            override fun run() {
                val d = meeting ?: return
                val mode = am.mode
                val inCell = mode == android.media.AudioManager.MODE_IN_CALL
                val conn = CallkitConnection.find(d.id)
                if (inCell && conn?.state == Connection.STATE_HOLDING) {
                    // A few seconds, so Telecom is done switching to the cellular call.
                    if (++heldPolls >= 3) {
                        heldPolls = 0
                        steppedAside = true
                        Log.d(TAG, "meeting held by a cellular call: leaving Telecom until it ends")
                        conn.stepAside()
                    }
                } else {
                    heldPolls = 0
                }
                if (steppedAside && !inCell && mode != android.media.AudioManager.MODE_RINGTONE) {
                    Log.d(TAG, "cellular call over: meeting back to Telecom")
                    rejoinTelecom(context, d)
                }
                reconcileHold(d, conn, inCell || mode == android.media.AudioManager.MODE_RINGTONE)
                if (inCell != cellHeld) {
                    cellHeld = inCell
                    Log.d(TAG, "meeting ${if (inCell) "held" else "resumed"} by cellular call (audio mode)")
                    sendToDart(mapOf("event" to "meetingHold", "held" to if (inCell) "1" else "0", "call_id" to d.id, "source" to "audioMode"))
                }
                main.postDelayed(this, 1000)
            }
        }
        cellWatch = r
        main.postDelayed(r, 1000)
    }

    /** After any hold: 5 s with no cellular call and the meeting is off hold, here and in Dart. */
    private fun reconcileHold(d: Data, conn: CallkitConnection?, cellular: Boolean) {
        if (cellular || conn?.state == Connection.STATE_HOLDING) sawHold = true
        if (!sawHold || cellular || steppedAside) {
            clearPolls = 0
            return
        }
        if (++clearPolls < 5) return
        clearPolls = 0
        sawHold = false
        if (conn?.state == Connection.STATE_HOLDING) {
            Log.d(TAG, "meeting still held with no cellular call: resuming it")
            conn.resumeNow()
        }
        sendToDart(mapOf("event" to "meetingHold", "held" to "0", "call_id" to d.id, "source" to "telecom"))
    }

    /** Register the meeting with Telecom again and take it off hold. */
    private fun rejoinTelecom(context: Context, d: Data) {
        steppedAside = false
        CallkitIncomingBroadcastReceiver.registerTelecomOutgoingCall(context, d.toBundle())
        var tries = 0
        main.post(object : Runnable {
            override fun run() {
                if (meeting !== d) return
                val conn = CallkitConnection.find(d.id)
                // Refused (another call just started): the meeting still resumes, without Telecom.
                if (conn == null && ++tries < 15) {
                    main.postDelayed(this, 200)
                    return
                }
                conn?.markAccepted()
                sendToDart(mapOf("event" to "meetingHold", "held" to "0", "call_id" to d.id, "source" to "telecom"))
            }
        })
    }

    /** The Resume button: take the meeting off hold now, whatever Telecom thinks. */
    private fun meetingResume(context: Context) {
        val d = meeting ?: return
        val conn = CallkitConnection.find(d.id)
        Log.d(TAG, "meeting resume asked (connection ${conn?.state}, stepped aside $steppedAside)")
        if (conn == null) rejoinTelecom(context, d) else conn.resumeNow()
    }

    private fun stopCellWatch() {
        cellWatch?.let { main.removeCallbacks(it) }
        cellWatch = null
        cellHeld = false
        heldPolls = 0
        steppedAside = false
        sawHold = false
        clearPolls = 0
    }

    private fun meetingEnd(context: Context) {
        val d = meeting ?: return
        stopCellWatch()
        meeting = null
        context.sendBroadcast(CallkitIncomingBroadcastReceiver.getIntentEnded(context, d.toBundle()))
        MeetingOngoingService.stop(context)
        Log.d(TAG, "meeting ${d.id} ended")
    }

    /** Meeting notification tap or button -> Dart MeetingManager. */
    fun meetingAction(context: Context, action: String) {
        appContext = context.applicationContext
        main.post {
            val d = meeting
            if (FlutterEngineCache.getInstance().get(ENGINE_ID) == null || d == null) {
                if (action != "open") MeetingOngoingService.stop(context.applicationContext)
                return@post
            }
            sendToDart(mapOf("event" to "meetingAction", "action" to action, "call_id" to d.id))
        }
    }

    /** Ongoing-call notification tap or button -> Dart ActiveCallService. */
    fun callAction(context: Context, action: String) {
        appContext = context.applicationContext
        main.post {
            if (FlutterEngineCache.getInstance().get(ENGINE_ID) == null) {
                // No Dart left to act on the call: drop the stale notification.
                if (action != "open") CallOngoingService.stop(context.applicationContext)
                return@post
            }
            sendToDart(mapOf("event" to "callAction", "action" to action))
        }
    }

    private fun sendToDart(event: Map<String, Any?>) {
        val ch = channel
        if (ch != null && dartReady) {
            ch.invokeMethod("onEvent", event)
        } else {
            queue.add(event)
            if (queue.size > 20) queue.removeAt(0)
        }
    }

    /** Take the call UI down. reason: missed | ended | failed | declined. */
    private fun endUi(context: Context?, callId: String, reason: String) {
        if (context == null || callId.isEmpty()) return
        val state = active.remove(callId)
        markEnded(context, callId)
        if (state == null) return
        val who = callers[callId] ?: Pair("", "")
        val bundle = callData(callId, who.first, who.second).toBundle()
        val intent = if (reason == "missed" && state == "ringing") {
            CallkitIncomingBroadcastReceiver.getIntentTimeout(context, bundle)
        } else {
            CallkitIncomingBroadcastReceiver.getIntentEnded(context, bundle)
        }
        context.sendBroadcast(intent)
        Log.d(TAG, "call UI ended for $callId ($reason)")
    }

    private fun callData(callId: String, number: String, name: String): Data {
        val android = hashMapOf<String, Any?>(
            "isCustomNotification" to false,
            "isShowFullLockedScreen" to true,
            "isFullScreen" to false,
            "isImportant" to true,
            "backgroundColor" to "#0b1f3a",
            "actionColor" to "#2e7d32",
            "textColor" to "#ffffff",
            "incomingCallNotificationChannelName" to "Incoming calls",
            "missedCallNotificationChannelName" to "Missed calls",
            "textAccept" to "Answer",
            "textDecline" to "Decline",
        )
        val args = hashMapOf<String, Any?>(
            "id" to uuidFor(callId),
            "nameCaller" to name.ifEmpty { number.ifEmpty { "Caller ID unavailable" } },
            "appName" to "VOICE360",
            "handle" to number,
            "type" to 0,
            // The dialplan's cancel push (or SIP CANCEL) ends the ring; this is
            // only a backstop.
            "duration" to 90000L,
            "extra" to hashMapOf<String, Any?>("call_id" to callId),
            "missedCallNotification" to hashMapOf<String, Any?>(
                "showNotification" to true,
                "isShowCallback" to false,
                "subtitle" to "Missed call",
            ),
            // The app posts its own ongoing-call notification for every call
            // (CallOngoingService: tap returns to the call, Mute/Speaker/Hang
            // up). The plugin's has no tap action and only Hang up.
            "callingNotification" to hashMapOf<String, Any?>(
                "showNotification" to false,
                "isShowCallback" to true,
                "subtitle" to "VOICE360 call",
                "callbackText" to "Hang up",
            ),
            "android" to android,
        )
        return Data(args)
    }

    private fun isEnded(context: Context, callId: String): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_ENDED, "")!!.split('\n').contains(callId)

    private fun markEnded(context: Context, callId: String) {
        if (callId.isEmpty()) return
        active.remove(callId)
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val list = p.getString(KEY_ENDED, "")!!.split('\n').filter { it.isNotEmpty() && it != callId }
            .takeLast(29) + callId
        p.edit().putString(KEY_ENDED, list.joinToString("\n")).apply()
    }
}
