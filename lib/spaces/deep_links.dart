// Guest links open the app straight into the pre-join screen:
//   https://ucx.dev.voice360.app/spaces/guest/<code>  (iOS universal link / Android App Link)
//   https://ucx.voice360.app/spaces/guest/<code>      (prod host, once the web serves the files)
//   voice360://spaces/guest/<code>                    (the web guest page's "Open in Voice360 app")
// No account needed. A link that arrives before the navigator exists waits
// for the first frame.
import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

class SpacesDeepLinks {
  SpacesDeepLinks._();
  static final SpacesDeepLinks instance = SpacesDeepLinks._();

  final _links = AppLinks();
  StreamSubscription<Uri>? _sub;
  String? _pending;
  String? _lastCode;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// True while a guest link is waiting to open (login auto-routing leaves it alone).
  bool get pending => _pending != null;

  void init() {
    // uriLinkStream also delivers the link that launched the app (app_links 6+).
    _sub ??= _links.uriLinkStream.listen(handle, onError: (Object e) {
      // ignore: avoid_print
      print('[SpacesLinks] $e');
    });
  }

  void handle(Uri u) {
    final code = guestCodeFromUri(u);
    if (code == null) return;
    // The same link can arrive twice on a cold start (initial + stream).
    if (code == _lastCode && DateTime.now().difference(_lastAt).inSeconds < 5) return;
    _lastCode = code;
    _lastAt = DateTime.now();
    _pending = code;
    _flush();
  }

  void _flush([int attempt = 0]) {
    final code = _pending;
    if (code == null) return;
    if (Get.key.currentState == null) {
      if (attempt > 40) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(milliseconds: 100), () => _flush(attempt + 1));
      });
      return;
    }
    _pending = null;
    if (MeetingManager.instance.inMeeting) {
      SpacesNavigator.openMeeting();
      return;
    }
    SpacesNavigator.openGuestLink(code);
  }
}
