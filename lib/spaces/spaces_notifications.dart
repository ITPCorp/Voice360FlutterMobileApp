// Taps on Spaces notifications. In-meeting notices (`meeting: "1"`) go back to
// the meeting. Server pushes for people not in the meeting (requested in
// out/ucx-spaces/contract-requests.md: spaces_knock, spaces_invite,
// spaces_bell, spaces_guest) carry `space_pk` and optionally `zone`/`map`
// and open that room's pre-join screen.
import 'dart:async';

import 'package:get/get.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

class SpacesNotifications {
  static void open(Map<Object?, Object?> payload) {
    if (MeetingManager.instance.inMeeting) {
      SpacesNavigator.openMeeting();
      return;
    }
    final pk = int.tryParse(payload['space_pk']?.toString() ?? '');
    if (pk == null || !SpacesApi.instance.signedIn) return;
    unawaited(_openRoom(pk, payload['map']?.toString(), payload['zone']?.toString()));
  }

  static Future<void> _openRoom(int pk, String? mapId, String? zone) async {
    try {
      final spaces = await SpacesApi.instance.list();
      final space = spaces.where((s) => s.pk == pk).firstOrNull;
      if (space == null) return;
      final m = await SpacesApi.instance.map(pk, mapId?.isNotEmpty == true ? mapId! : space.homeMapId);
      for (var i = 0; i < 50 && Get.key.currentState == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      Get.toNamed(SpacesNavigator.prejoinRoute, arguments: PrejoinArgs.member(space, m.map, zone));
    } catch (_) {}
  }
}
