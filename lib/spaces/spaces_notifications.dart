// Taps on Spaces notifications. In-meeting notices (`meeting: "1"`) go back to
// the meeting. Server pushes for people not in the meeting (requested in
// out/ucx-spaces/contract-requests.md: spaces_knock, spaces_invite,
// spaces_bell, spaces_guest) carry `space_pk` and optionally `zone`/`map`
// and open that room's pre-join screen.
//
// A space shared by another company (itp-ws "spaces_invite" to this user)
// shows a banner in the app, or a local notification when the app is in the
// background, typed `spaces_shared`; both open the Spaces tab.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:itp_voice/controllers/base_screen_controller.dart';
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/services/push_service.dart';
import 'package:itp_voice/spaces/meeting/meeting_manager.dart';
import 'package:itp_voice/spaces/spaces_api.dart';
import 'package:itp_voice/spaces/spaces_presence.dart';

class SpacesNotifications {
  static const sharedType = 'spaces_shared';

  static void open(Map<Object?, Object?> payload) {
    if (payload['type']?.toString() == sharedType) {
      unawaited(openSpacesTab());
      return;
    }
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

  /// Back to the home screen on the Spaces tab (after a fresh load, so a
  /// just-shared space is in the list and the tab is visible).
  static Future<void> openSpacesTab() async {
    if (!SpacesApi.instance.signedIn) return;
    final dir = SpacesDirectory.instance;
    await dir.load();
    for (var i = 0; i < 50 && (Get.key.currentState == null || !Get.isRegistered<BaseScreenController>()); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!dir.visible.value || !Get.isRegistered<BaseScreenController>()) return;
    Get.until((r) => r.settings.name == Routes.BASE_SCREEN_ROUTE || r.isFirst);
    Get.find<BaseScreenController>().updateCurrentTab(kSpacesTab);
  }

  static StreamSubscription<Object?>? _invites;

  /// Follow new invites from other companies for as long as the user is signed in.
  static void watchInvites() {
    _invites ??= SpacesDirectory.instance.invites.stream.listen((inv) {
      if (inv.status != 'pending') return;
      final title = inv.company.isEmpty ? 'New shared space' : '${inv.company} shared a space with you';
      final body = '${inv.spaceName}. Open Spaces to accept.';
      final front = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (!front) {
        try {
          unawaited(locator<PushService>().showSpacesBanner(title, body, {'type': sharedType, 'id': inv.id}));
        } catch (_) {}
        return;
      }
      if (Get.key.currentState == null) return;
      Get.snackbar(
        title,
        body,
        snackPosition: SnackPosition.TOP,
        duration: const Duration(seconds: 8),
        icon: const Icon(Icons.apartment_rounded),
        onTap: (_) {
          Get.closeCurrentSnackbar();
          unawaited(openSpacesTab());
        },
        mainButton: TextButton(
          onPressed: () {
            Get.closeCurrentSnackbar();
            unawaited(openSpacesTab());
          },
          child: const Text('Open'),
        ),
      );
    });
  }
}
