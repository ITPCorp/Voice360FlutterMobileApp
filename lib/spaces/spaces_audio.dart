// livekit_client disables flutter_webrtc's own audio-session management when
// its plugin registers (iOS FlutterWebRTCPlugin / Android AudioSwitchManager)
// and takes over the session in "automatic" mode. Voice360's SIP calls rely
// on flutter_webrtc's management (CallKit/Telecom calls proven on real phones
// in Nov 2026), so the app keeps it that way for everything, meetings included:
//
//  * native re-enables flutter_webrtc's management right after plugin
//    registration (AppDelegate.registerPlugins, AppWake.engine);
//  * Dart puts LiveKit's AudioManager in manual mode before anything can open
//    the microphone, so LiveKit never configures or activates the session.
//
// Meetings therefore get the same audio session, focus and routing as a SIP
// call: CallKit / Telecom own activation, flutter_webrtc configures it.
import 'package:livekit_client/livekit_client.dart' as lk;

class SpacesAudio {
  static bool _done = false;

  static Future<void> init() async {
    if (_done) return;
    _done = true;
    try {
      // ignore: experimental_member_use
      await lk.AudioManager.instance.setAudioSessionManagementMode(lk.AudioSessionManagementMode.manual);
    } catch (e) {
      // ignore: avoid_print
      print('[SpacesAudio] could not put LiveKit audio in manual mode: $e');
    }
  }
}
