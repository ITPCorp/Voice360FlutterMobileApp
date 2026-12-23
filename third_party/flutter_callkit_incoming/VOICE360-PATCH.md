# Vendored flutter_callkit_incoming 3.1.6 (Voice360 patch)

Copied from pub.dev flutter_callkit_incoming 3.1.6 (sha256 2d47db2e...) on 2026-12-08 and used
through `dependency_overrides` in the app's pubspec.yaml. `example/`, `images/` and `test/` were
left out.

Second change (2026-12-22, Caesar: the ringing screen stayed up after the call ended): in
`CallkitIncomingActivity.kt` + `CallkitNotificationManager.kt` the "call ended" broadcast no longer names the
activity as its component (Android never delivers such an intent to a runtime-registered receiver, so the
full-screen page only closed after the 90 s timeout), it carries the call id, and a page that opens after its
call ended closes at once. Test: `android/app/src/androidTest/.../RingScreenTest.kt`.

First change, `android/.../CallkitConnection.kt`: the connection keeps the CallEndpoint
objects Telecom hands to `onCallEndpointChanged` / `onAvailableCallEndpointsChanged` (API 34+) and
calls `CallkitConnection.routeListener` on every audio state or endpoint change. The app's
`AudioRoutes.kt` needs both to list every connected Bluetooth device and switch to a specific one
with `requestCallEndpointChange` (a car and a headset connected at the same time). The upstream
class is final, so this cannot be done from the app.

Third change (2026-12-23), `CallkitConnection.kt` + `CallkitIncomingBroadcastReceiver.kt`: `stepAside()`,
`resumeNow()` and a public `registerTelecomOutgoingCall()`. The plugin's own resume watcher relies on
the audio mode without READ_PHONE_STATE, and Telecom can keep MODE_IN_CALL while our call is on hold. `AppWake.startCellWatch` takes a
held Spaces meeting out of Telecom and registers it again when the cellular call ends.
Test: `android/app/src/androidTest/.../MeetingHoldTest.kt`.

To upgrade the plugin: copy the new version over this folder and re-apply that diff.
