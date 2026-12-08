package com.appicator.itp_voice

import android.bluetooth.BluetoothDevice
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.OutcomeReceiver
import android.telecom.CallAudioState
import android.telecom.CallEndpoint
import android.telecom.CallEndpointException
import android.util.Log
import androidx.annotation.RequiresApi
import com.hiennv.flutter_callkit_incoming.CallkitConnection

/**
 * Call audio route for the in-call screen's audio picker and the Spaces
 * meeting's Audio button: every output the phone offers, one row per
 * Bluetooth device (a car and a headset can be connected at once).
 *
 * Calls under a self-managed Telecom connection (woken SIP calls, Spaces
 * meetings) are routed by Telecom; AudioManager / WebRTC changes are reverted
 * there. API 34+ picks a CallEndpoint with requestCallEndpointChange (the
 * endpoints come from the vendored plugin's CallkitConnection, see
 * third_party/flutter_callkit_incoming/VOICE360-PATCH.md); API 28-33 and any
 * endpoint error use requestBluetoothAudio / setAudioRoute.
 *
 * Calls without a Telecom connection (outbound, in-app incoming) are routed by
 * flutter_webrtc on the Dart side. The app only steps in with
 * setCommunicationDevice when one of two or more Bluetooth devices is picked
 * (RoutePolicy.needsExplicitDevice).
 *
 * When the active Bluetooth device drops mid-call, the audio moves to the
 * other Bluetooth device if one is connected, else wired, else the earpiece
 * (RoutePolicy.fallbackAfterChange). Every change is pushed to Dart as an
 * "audioRoute" event so an open picker updates.
 */
object AudioRoutes {
    private const val TAG = "AudioRoutes"
    private const val SETTLE_MS = 400L
    private val main = Handler(Looper.getMainLooper())

    private class Snapshot(
        val devices: List<RouteDevice>,
        val activeId: String?,
        val route: String,
        val via: String,
        val earpieceActive: Boolean,
    )

    /** Last settled snapshot per Telecom connection, for the fallback rule. */
    private val settled = mutableMapOf<String, Snapshot>()
    private val pending = mutableMapOf<String, Runnable>()

    /** Calls without Telecom: the Bluetooth device the app pinned with setCommunicationDevice. */
    private var pinnedId: Int? = null
    private var appContext: Context? = null
    private var installed = false

    /** Set by AppWake: push an "audioRoute" event (uuid of the Telecom call, null for AudioManager). */
    var onChange: ((String?) -> Unit)? = null

    fun install(context: Context) {
        appContext = context.applicationContext
        if (installed) return
        installed = true
        CallkitConnection.routeListener = { conn -> main.post { scheduleTelecom(conn.callId) } }
        val am = context.applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        am.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = scheduleAudioManager()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = scheduleAudioManager()
        }, main)
    }

    private fun connection(uuid: String?): CallkitConnection? {
        if (uuid.isNullOrEmpty()) return null
        return CallkitConnection.find(uuid)
    }

    // ------------------------------------------------------------ state

    /** {route, available[], via, bluetooth_name, earpiece_active, devices[{id,kind,name,active}], active_id} */
    fun state(context: Context, uuid: String?): Map<String, Any?> {
        val conn = connection(uuid)
        val snap = conn?.let { telecomSnapshot(it) } ?: audioManagerSnapshot(context)
        return toMap(snap)
    }

    private fun toMap(s: Snapshot): Map<String, Any?> {
        val devices = RoutePolicy.disambiguate(RoutePolicy.ordered(s.devices))
        val activeBt = devices.firstOrNull { it.id == s.activeId && it.kind == RoutePolicy.BLUETOOTH }
        return mapOf(
            "route" to s.route,
            "earpiece_active" to s.earpieceActive,
            "available" to devices.map { it.kind }.distinct(),
            "via" to s.via,
            "bluetooth_name" to (activeBt ?: devices.firstOrNull { it.kind == RoutePolicy.BLUETOOTH })?.name,
            "active_id" to s.activeId,
            "devices" to devices.map {
                mapOf("id" to it.id, "kind" to it.kind, "name" to it.name, "active" to (it.id == s.activeId))
            },
        )
    }

    private fun builtIn(kind: String) = RouteDevice(kind, kind, when (kind) {
        RoutePolicy.SPEAKER -> "Speaker"
        RoutePolicy.WIRED -> "Headphones"
        RoutePolicy.BLUETOOTH -> "Bluetooth"
        else -> "Phone"
    })

    private fun telecomName(route: Int) = when (route) {
        CallAudioState.ROUTE_SPEAKER -> RoutePolicy.SPEAKER
        CallAudioState.ROUTE_BLUETOOTH -> RoutePolicy.BLUETOOTH
        CallAudioState.ROUTE_WIRED_HEADSET -> RoutePolicy.WIRED
        else -> RoutePolicy.EARPIECE
    }

    private fun btName(d: BluetoothDevice): String {
        val n = try {
            (if (Build.VERSION.SDK_INT >= 30) d.alias else null) ?: d.name
        } catch (_: SecurityException) {
            null
        }
        return if (n.isNullOrBlank()) "Bluetooth" else n
    }

    @Suppress("DEPRECATION")
    private fun telecomSnapshot(conn: CallkitConnection): Snapshot? {
        val cs: CallAudioState? = try { conn.callAudioState } catch (_: Exception) { null }
        if (Build.VERSION.SDK_INT >= 34) endpointSnapshot(conn, cs)?.let { return it }
        cs ?: return null
        val devices = mutableListOf<RouteDevice>()
        val mask = cs.supportedRouteMask
        if (mask and CallAudioState.ROUTE_EARPIECE != 0) devices += builtIn(RoutePolicy.EARPIECE)
        if (mask and CallAudioState.ROUTE_WIRED_HEADSET != 0) devices += builtIn(RoutePolicy.WIRED)
        if (mask and CallAudioState.ROUTE_SPEAKER != 0) devices += builtIn(RoutePolicy.SPEAKER)
        var activeBt: String? = null
        if (mask and CallAudioState.ROUTE_BLUETOOTH != 0) {
            val bts = if (Build.VERSION.SDK_INT >= 28) cs.supportedBluetoothDevices.toList() else emptyList()
            if (bts.isEmpty()) devices += builtIn(RoutePolicy.BLUETOOTH)
            for (d in bts) devices += RouteDevice("bt:${d.address}", RoutePolicy.BLUETOOTH, btName(d))
            if (Build.VERSION.SDK_INT >= 28) activeBt = cs.activeBluetoothDevice?.address
        }
        val route = telecomName(cs.route)
        val activeId = if (route == RoutePolicy.BLUETOOTH && activeBt != null) "bt:$activeBt"
            else devices.firstOrNull { it.kind == route }?.id
        return Snapshot(devices, activeId, route, "telecom", cs.route == CallAudioState.ROUTE_EARPIECE)
    }

    private fun endpointKind(type: Int): String? = when (type) {
        CallEndpoint.TYPE_EARPIECE -> RoutePolicy.EARPIECE
        CallEndpoint.TYPE_SPEAKER -> RoutePolicy.SPEAKER
        CallEndpoint.TYPE_WIRED_HEADSET -> RoutePolicy.WIRED
        CallEndpoint.TYPE_BLUETOOTH -> RoutePolicy.BLUETOOTH
        else -> null // streaming / unknown
    }

    @RequiresApi(34)
    private fun endpointSnapshot(conn: CallkitConnection, cs: CallAudioState?): Snapshot? {
        val eps = conn.availableEndpoints.filterIsInstance<CallEndpoint>()
        if (eps.isEmpty()) return null
        val devices = eps.mapNotNull { ep ->
            val kind = endpointKind(ep.endpointType) ?: return@mapNotNull null
            if (kind == RoutePolicy.BLUETOOTH) {
                RouteDevice("ep:${ep.identifier}", kind, ep.endpointName.toString().ifBlank { "Bluetooth" })
            } else {
                builtIn(kind).copy(id = "ep:${ep.identifier}")
            }
        }
        val cur = conn.currentEndpoint as? CallEndpoint
        val curKind = cur?.let { endpointKind(it.endpointType) }
        @Suppress("DEPRECATION")
        val route = curKind ?: cs?.let { telecomName(it.route) } ?: RoutePolicy.EARPIECE
        val activeId = cur?.let { c -> "ep:${c.identifier}".takeIf { id -> devices.any { it.id == id } } }
            ?: devices.firstOrNull { it.kind == route }?.id
        return Snapshot(devices, activeId, route, "telecom", route == RoutePolicy.EARPIECE)
    }

    private fun amKind(type: Int): String? = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> RoutePolicy.SPEAKER
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> RoutePolicy.EARPIECE
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> RoutePolicy.BLUETOOTH
        AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_HEADSET -> RoutePolicy.WIRED
        else -> if (Build.VERSION.SDK_INT >= 31 && type == AudioDeviceInfo.TYPE_BLE_HEADSET) RoutePolicy.BLUETOOTH else null
    }

    private fun audioManagerSnapshot(context: Context): Snapshot {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (Build.VERSION.SDK_INT >= 31) {
            val (devices, infos) = communicationDevices(am)
            val cur = am.communicationDevice
            val curKind = cur?.let { amKind(it.type) }
            val activeId = when {
                cur == null -> null
                curKind == RoutePolicy.BLUETOOTH -> infos.entries.firstOrNull { (_, i) ->
                    i.id == cur.id || (cur.address.isNotEmpty() && i.address == cur.address)
                }?.key
                else -> curKind
            }
            return Snapshot(devices, activeId, curKind ?: RoutePolicy.EARPIECE, "audiomanager",
                cur?.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE)
        }
        @Suppress("DEPRECATION")
        val route = when {
            am.isSpeakerphoneOn -> RoutePolicy.SPEAKER
            am.isBluetoothScoOn -> RoutePolicy.BLUETOOTH
            am.isWiredHeadsetOn -> RoutePolicy.WIRED
            else -> RoutePolicy.EARPIECE
        }
        val devices = mutableListOf(builtIn(RoutePolicy.EARPIECE), builtIn(RoutePolicy.SPEAKER))
        @Suppress("DEPRECATION")
        if (am.isWiredHeadsetOn) devices += builtIn(RoutePolicy.WIRED)
        val outs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        if (outs.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }) devices += builtIn(RoutePolicy.BLUETOOTH)
        return Snapshot(devices, route, route, "audiomanager",
            route == RoutePolicy.EARPIECE && outs.any { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE })
    }

    /** One row per kind for built-in routes, one per Bluetooth device (by address). id -> AudioDeviceInfo for Bluetooth. */
    @RequiresApi(31)
    private fun communicationDevices(am: AudioManager): Pair<List<RouteDevice>, Map<String, AudioDeviceInfo>> {
        val devices = mutableListOf<RouteDevice>()
        val infos = mutableMapOf<String, AudioDeviceInfo>()
        val seenAddr = mutableSetOf<String>()
        for (info in am.availableCommunicationDevices) {
            val kind = amKind(info.type) ?: continue
            if (kind == RoutePolicy.BLUETOOTH) {
                val addr = info.address
                if (addr.isNotEmpty() && !seenAddr.add(addr)) continue
                val id = "ad:${info.id}"
                infos[id] = info
                devices += RouteDevice(id, kind, info.productName?.toString()?.ifBlank { null } ?: "Bluetooth")
            } else if (devices.none { it.kind == kind }) {
                devices += builtIn(kind)
            }
        }
        return devices to infos
    }

    // ------------------------------------------------------------ select

    /**
     * Route the call to [route] (kind), or to the exact device [deviceId] from
     * state()["devices"]. Returns true when done natively; false when there is
     * no Telecom connection and Dart should switch through flutter_webrtc.
     */
    fun select(context: Context, uuid: String?, route: String, deviceId: String?): Boolean {
        val conn = connection(uuid) ?: return selectWithoutTelecom(context, route, deviceId)
        try {
            if (Build.VERSION.SDK_INT >= 34 && deviceId?.startsWith("ep:") == true &&
                requestEndpoint(context, conn, route, deviceId)) return true
            legacyTelecom(conn, route, deviceId)
        } catch (e: Exception) {
            Log.w(TAG, "telecom route $route $deviceId failed: ${e.message}")
        }
        return true
    }

    @RequiresApi(34)
    private fun requestEndpoint(context: Context, conn: CallkitConnection, route: String, deviceId: String): Boolean {
        val ep = conn.availableEndpoints.filterIsInstance<CallEndpoint>().firstOrNull { "ep:${it.identifier}" == deviceId }
            ?: return false
        conn.requestCallEndpointChange(ep, context.mainExecutor, object : OutcomeReceiver<Void, CallEndpointException> {
            override fun onResult(result: Void?) {
                Log.d(TAG, "endpoint -> ${ep.endpointName} (${ep.endpointType})")
            }
            override fun onError(error: CallEndpointException) {
                Log.w(TAG, "endpoint ${ep.endpointName} refused (${error.code}), using setAudioRoute")
                try {
                    legacyTelecom(conn, route, null, ep.endpointName.toString())
                } catch (e: Exception) {
                    Log.w(TAG, "fallback route failed: ${e.message}")
                }
            }
        })
        return true
    }

    @Suppress("DEPRECATION")
    private fun legacyTelecom(conn: CallkitConnection, route: String, deviceId: String?, name: String? = null) {
        if (route == RoutePolicy.BLUETOOTH && Build.VERSION.SDK_INT >= 28) {
            val list = conn.callAudioState?.supportedBluetoothDevices?.toList().orEmpty()
            val dev = list.firstOrNull { deviceId == "bt:${it.address}" }
                ?: name?.let { n -> list.firstOrNull { btName(it) == n } }
                ?: list.firstOrNull()
            if (dev != null) {
                conn.requestBluetoothAudio(dev)
                Log.d(TAG, "telecom route -> bluetooth ${btName(dev)}")
                return
            }
        }
        val mask = when (route) {
            RoutePolicy.SPEAKER -> CallAudioState.ROUTE_SPEAKER
            RoutePolicy.BLUETOOTH -> CallAudioState.ROUTE_BLUETOOTH
            else -> CallAudioState.ROUTE_WIRED_OR_EARPIECE
        }
        conn.setAudioRoute(mask)
        Log.d(TAG, "telecom route -> $route")
    }

    private fun selectWithoutTelecom(context: Context, route: String, deviceId: String?): Boolean {
        if (Build.VERSION.SDK_INT < 31) return false
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val (devices, infos) = communicationDevices(am)
        val picked = RoutePolicy.resolve(devices, route, deviceId)
        if (RoutePolicy.needsExplicitDevice(devices, picked)) {
            val info = infos[picked!!.id] ?: return false
            if (am.setCommunicationDevice(info)) {
                pinnedId = info.id
                Log.d(TAG, "communication device -> ${picked.name}")
                return true
            }
            Log.w(TAG, "setCommunicationDevice ${picked.name} refused")
            return false
        }
        unpin(am)
        return false
    }

    private fun unpin(am: AudioManager) {
        if (pinnedId == null || Build.VERSION.SDK_INT < 31) return
        pinnedId = null
        am.clearCommunicationDevice()
        Log.d(TAG, "communication device cleared")
    }

    /** A call without Telecom ended: hand routing back to the system. */
    fun callEnded(context: Context) {
        unpin(context.getSystemService(Context.AUDIO_SERVICE) as AudioManager)
    }

    // ------------------------------------------------------------ changes

    // Telecom reports the endpoint list and the active endpoint in separate
    // callbacks, in either order. Settle for 400 ms, then compare with the
    // previous settled state.
    private fun scheduleTelecom(id: String) {
        pending.remove(id)?.let { main.removeCallbacks(it) }
        val r = Runnable { pending.remove(id); onTelecomSettled(id) }
        pending[id] = r
        main.postDelayed(r, SETTLE_MS)
    }

    private fun onTelecomSettled(id: String) {
        settled.keys.retainAll { CallkitConnection.find(it) != null }
        val conn = CallkitConnection.find(id) ?: return
        val now = telecomSnapshot(conn) ?: return
        val before = settled[id]
        settled[id] = now
        if (before != null) {
            val target = RoutePolicy.fallbackAfterChange(before.activeId, before.devices, now.devices, now.activeId)
            if (target != null) {
                Log.d(TAG, "active Bluetooth device dropped, moving to ${target.name}")
                appContext?.let { select(it, id, target.kind, target.id) }
            }
        }
        onChange?.invoke(id)
    }

    private val amPending = Runnable { onAudioManagerSettled() }

    private fun scheduleAudioManager() {
        main.removeCallbacks(amPending)
        main.postDelayed(amPending, SETTLE_MS)
    }

    private fun onAudioManagerSettled() {
        val ctx = appContext
        val pin = pinnedId
        if (ctx != null && pin != null && Build.VERSION.SDK_INT >= 31) {
            val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (am.availableCommunicationDevices.none { it.id == pin }) {
                // The device the user picked dropped.
                val (devices, infos) = communicationDevices(am)
                val other = devices.firstOrNull { it.kind == RoutePolicy.BLUETOOTH }?.let { infos[it.id] }
                if (other != null && am.setCommunicationDevice(other)) {
                    pinnedId = other.id
                    Log.d(TAG, "pinned Bluetooth device dropped, moved to ${other.productName}")
                } else {
                    unpin(am)
                }
            }
        }
        onChange?.invoke(null)
    }
}
