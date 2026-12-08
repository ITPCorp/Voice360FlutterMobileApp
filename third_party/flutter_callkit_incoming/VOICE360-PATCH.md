# Vendored flutter_callkit_incoming 3.1.6 (Voice360 patch)

Copied from pub.dev flutter_callkit_incoming 3.1.6 (sha256 2d47db2e...) on 2026-12-08 and used
through `dependency_overrides` in the app's pubspec.yaml. `example/`, `images/` and `test/` were
left out.

The only change is in `android/.../CallkitConnection.kt`: the connection keeps the CallEndpoint
objects Telecom hands to `onCallEndpointChanged` / `onAvailableCallEndpointsChanged` (API 34+) and
calls `CallkitConnection.routeListener` on every audio state or endpoint change. The app's
`AudioRoutes.kt` needs both to list every connected Bluetooth device and switch to a specific one
with `requestCallEndpointChange` (a car and a headset connected at the same time). The upstream
class is final, so this cannot be done from the app.

To upgrade the plugin: copy the new version over this folder and re-apply that diff.
