package com.appicator.itp_voice

/**
 * One audio output the user can pick during a call.
 *
 * kind: earpiece | speaker | wired | bluetooth.
 * id: what the picker sends back to select it. "ep:<uuid>" = a Telecom
 * CallEndpoint (API 34+), "bt:<address>" = a Bluetooth device on the
 * connection's CallAudioState (API 28-33), "ad:<id>" = an AudioDeviceInfo
 * (calls without a Telecom connection), or the bare kind for built-in routes.
 */
data class RouteDevice(val id: String, val kind: String, val name: String)

/**
 * Route decisions with no Android types in them, so they run in plain JVM
 * unit tests (android/app/src/test/.../RoutePolicyTest.kt).
 */
object RoutePolicy {
    const val EARPIECE = "earpiece"
    const val SPEAKER = "speaker"
    const val WIRED = "wired"
    const val BLUETOOTH = "bluetooth"

    /**
     * The active Bluetooth device dropped mid-call (switched off, out of
     * range, car turned off). Where the audio should go instead: the other
     * Bluetooth device if one is still connected, else a wired headset, else
     * the earpiece. Null when nothing needs doing: the active device was not
     * Bluetooth, it is still connected, or the audio already sits on the
     * fallback.
     */
    fun fallbackAfterChange(
        previousActiveId: String?,
        previous: List<RouteDevice>,
        now: List<RouteDevice>,
        activeId: String?,
    ): RouteDevice? {
        val was = previous.firstOrNull { it.id == previousActiveId } ?: return null
        if (was.kind != BLUETOOTH) return null
        if (now.any { it.id == was.id }) return null
        val target = now.firstOrNull { it.kind == BLUETOOTH }
            ?: now.firstOrNull { it.kind == WIRED }
            ?: now.firstOrNull { it.kind == EARPIECE }
            ?: return null
        return if (target.id == activeId) null else target
    }

    /** What a pick resolves to. An unknown id falls back to the first device of the requested kind. */
    fun resolve(devices: List<RouteDevice>, kind: String, id: String?): RouteDevice? =
        devices.firstOrNull { id != null && it.id == id } ?: devices.firstOrNull { it.kind == kind }

    fun bluetoothCount(devices: List<RouteDevice>) = devices.count { it.kind == BLUETOOTH }

    /**
     * Calls without a Telecom connection are routed by flutter_webrtc
     * (AudioSwitch), which only knows "a Bluetooth headset". The app sets the
     * communication device itself only when that is not enough: a specific
     * Bluetooth device was picked while two or more are connected. One
     * headset keeps the path SIP calls have always used.
     */
    fun needsExplicitDevice(devices: List<RouteDevice>, picked: RouteDevice?): Boolean =
        picked != null && picked.kind == BLUETOOTH && bluetoothCount(devices) >= 2

    /** Display order: Phone, wired, Bluetooth devices by name, Speaker. */
    fun ordered(devices: List<RouteDevice>): List<RouteDevice> {
        fun rank(k: String) = when (k) { EARPIECE -> 0; WIRED -> 1; BLUETOOTH -> 2; SPEAKER -> 3; else -> 4 }
        return devices.sortedWith(compareBy<RouteDevice>({ rank(it.kind) }, { it.name.lowercase() }))
    }

    /** Bluetooth devices with the same name get " (2)", " (3)" so the rows can be told apart. */
    fun disambiguate(devices: List<RouteDevice>): List<RouteDevice> {
        val seen = mutableMapOf<String, Int>()
        return devices.map { d ->
            if (d.kind != BLUETOOTH) return@map d
            val n = (seen[d.name] ?: 0) + 1
            seen[d.name] = n
            if (n == 1) d else d.copy(name = "${d.name} ($n)")
        }
    }
}
