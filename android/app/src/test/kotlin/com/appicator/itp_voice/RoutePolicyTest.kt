package com.appicator.itp_voice

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Car + headset rules for the per-device audio picker (AudioRoutes.kt). Fakes only, no Android. */
class RoutePolicyTest {
    private val phone = RouteDevice("ep:1", "earpiece", "Phone")
    private val speaker = RouteDevice("ep:2", "speaker", "Speaker")
    private val wired = RouteDevice("ep:3", "wired", "Headphones")
    private val airpods = RouteDevice("ep:4", "bluetooth", "Caesar's AirPods")
    private val car = RouteDevice("ep:5", "bluetooth", "Toyota Camry")

    @Test fun activeHeadsetDropsWithCarConnected_movesToCar() {
        val before = listOf(phone, speaker, airpods, car)
        val now = listOf(phone, speaker, car)
        // Telecom already fell back to the earpiece on its own.
        assertEquals(car, RoutePolicy.fallbackAfterChange(airpods.id, before, now, phone.id))
    }

    @Test fun activeCarDropsWithHeadsetConnected_movesToHeadset() {
        val before = listOf(phone, speaker, airpods, car)
        val now = listOf(phone, speaker, airpods)
        assertEquals(airpods, RoutePolicy.fallbackAfterChange(car.id, before, now, speaker.id))
    }

    @Test fun telecomAlreadyOnTheOtherDevice_noAction() {
        val before = listOf(phone, speaker, airpods, car)
        val now = listOf(phone, speaker, car)
        assertNull(RoutePolicy.fallbackAfterChange(airpods.id, before, now, car.id))
    }

    @Test fun lastBluetoothDeviceDrops_goesToEarpiece() {
        val before = listOf(phone, speaker, car)
        val now = listOf(phone, speaker)
        assertEquals(phone, RoutePolicy.fallbackAfterChange(car.id, before, now, speaker.id))
    }

    @Test fun lastBluetoothDeviceDrops_alreadyOnEarpiece_noAction() {
        assertNull(RoutePolicy.fallbackAfterChange(car.id, listOf(phone, speaker, car), listOf(phone, speaker), phone.id))
    }

    @Test fun lastBluetoothDeviceDrops_wiredHeadsetPluggedIn_goesToWired() {
        val now = listOf(phone, wired, speaker)
        assertEquals(wired, RoutePolicy.fallbackAfterChange(car.id, listOf(phone, wired, speaker, car), now, phone.id))
    }

    @Test fun inactiveDeviceDrops_noAction() {
        // On the headset; the car turns off.
        assertNull(RoutePolicy.fallbackAfterChange(airpods.id, listOf(phone, speaker, airpods, car), listOf(phone, speaker, airpods), airpods.id))
        // On the speaker; the headset turns off.
        assertNull(RoutePolicy.fallbackAfterChange(speaker.id, listOf(phone, speaker, airpods, car), listOf(phone, speaker, car), speaker.id))
    }

    @Test fun userSwitchesBetweenDevices_noAction() {
        val all = listOf(phone, speaker, airpods, car)
        assertNull(RoutePolicy.fallbackAfterChange(airpods.id, all, all, car.id))
        assertNull(RoutePolicy.fallbackAfterChange(car.id, all, all, phone.id))
    }

    @Test fun newDeviceConnects_noAction() {
        assertNull(RoutePolicy.fallbackAfterChange(airpods.id, listOf(phone, speaker, airpods), listOf(phone, speaker, airpods, car), car.id))
    }

    @Test fun noPreviousState_noAction() {
        assertNull(RoutePolicy.fallbackAfterChange(null, emptyList(), listOf(phone, car), phone.id))
    }

    @Test fun resolve_exactIdWins_unknownIdFallsBackToKind() {
        val all = listOf(phone, speaker, airpods, car)
        assertEquals(car, RoutePolicy.resolve(all, "bluetooth", car.id))
        assertEquals(airpods, RoutePolicy.resolve(all, "bluetooth", "ep:gone"))
        assertEquals(speaker, RoutePolicy.resolve(all, "speaker", null))
        assertNull(RoutePolicy.resolve(listOf(phone, speaker), "bluetooth", car.id))
    }

    @Test fun explicitDevice_onlyWithTwoOrMoreBluetooth() {
        val two = listOf(phone, speaker, airpods, car)
        val one = listOf(phone, speaker, car)
        assertTrue(RoutePolicy.needsExplicitDevice(two, car))
        assertFalse(RoutePolicy.needsExplicitDevice(one, car))
        assertFalse(RoutePolicy.needsExplicitDevice(two, speaker))
        assertFalse(RoutePolicy.needsExplicitDevice(two, null))
    }

    @Test fun ordered_phoneWiredBluetoothSpeaker() {
        val out = RoutePolicy.ordered(listOf(speaker, car, airpods, wired, phone))
        assertEquals(listOf(phone, wired, airpods, car, speaker), out)
    }

    @Test fun disambiguate_sameNameDevices() {
        val a = RouteDevice("bt:A", "bluetooth", "AirPods")
        val b = RouteDevice("bt:B", "bluetooth", "AirPods")
        val out = RoutePolicy.disambiguate(listOf(phone, a, b))
        assertEquals(listOf("Phone", "AirPods", "AirPods (2)"), out.map { it.name })
        assertEquals(listOf("ep:1", "bt:A", "bt:B"), out.map { it.id })
    }
}
