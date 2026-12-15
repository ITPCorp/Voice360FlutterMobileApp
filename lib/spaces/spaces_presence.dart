// Who is in which space right now, for the Spaces tab. Loads GET /spaces and
// GET /spaces/<pk>/presence, then follows the itp-ws `spaces_presence` event
// on the account channel (m2-backend-status.md section 3) so counts move live.
import 'dart:async';

import 'package:get/get.dart';
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/services/global_socket_service.dart';
import 'package:itp_voice/spaces/gate.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

class SpacesDirectory {
  SpacesDirectory._();
  static final SpacesDirectory instance = SpacesDirectory._();
  static const _prefKey = 'spaces_tab_visible';

  final spaces = <SpaceSummary>[].obs;

  /// Spaces other companies shared with this user ("Shared with you").
  final shared = <SharedSpace>[].obs;

  /// The account's own GET /spaces answered 200 (Spaces is on for it).
  final ownOn = false.obs;
  final presence = <int, List<Presence>>{}.obs;
  final loading = false.obs;
  final error = RxnString();

  /// Show the Spaces tab (gate.dart): the account's own list answers, or
  /// someone from another company shared a space with this user. Remembered
  /// so the tab is there at once on the next start.
  final visible = (SharedPreferencesMethod.storage.getBool(_prefKey) ?? false).obs;

  StreamSubscription<GlobalSocketEvent>? _sub;
  Timer? _refresh;

  void start() {
    _sub ??= locator<GlobalSocketService>().events.listen(_onSocket);
    unawaited(load());
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    _refresh?.cancel();
  }

  Future<void> load() async {
    if (!SpacesApi.instance.signedIn) return;
    loading.value = true;
    try {
      final results = await Future.wait([_loadOwn(), _loadShared()]);
      _setVisible(spacesTabVisible(own: results[0], shared: results[1], previous: visible.value));
    } finally {
      loading.value = false;
    }
  }

  Future<Probe> _loadOwn() async {
    try {
      final list = await SpacesApi.instance.list();
      spaces.assignAll(list);
      ownOn.value = true;
      error.value = null;
      for (final s in list) {
        unawaited(loadPresence(s.pk));
      }
      return (status: 200, count: list.length);
    } on SpacesApiError catch (e) {
      // 404 = Spaces is not on for this account (SPACES_ACCOUNTS gate) or not deployed.
      if (e.status == 404) {
        spaces.clear();
        ownOn.value = false;
        error.value = null;
      } else {
        error.value = e.message;
      }
      return (status: e.status, count: 0);
    } catch (e) {
      error.value = 'Could not load Spaces. Pull to retry.';
      return (status: null, count: 0);
    }
  }

  Future<Probe> _loadShared() async {
    try {
      final list = await SpacesApi.instance.shared();
      shared.assignAll(list);
      return (status: 200, count: list.length);
    } on SpacesApiError catch (e) {
      if (e.status == 404) shared.clear();
      return (status: e.status, count: 0);
    } catch (_) {
      return (status: null, count: 0);
    }
  }

  Future<void> accept(SharedSpace s) async {
    final row = await SpacesApi.instance.acceptShared(s.id);
    final i = shared.indexWhere((x) => x.id == s.id);
    if (i >= 0) shared[i] = row ?? s.copyWith(status: 'accepted');
  }

  Future<void> decline(SharedSpace s) async {
    await SpacesApi.instance.declineShared(s.id);
    shared.removeWhere((x) => x.id == s.id);
    _setVisible(spacesTabVisible(
        own: (status: ownOn.value ? 200 : 404, count: spaces.length),
        shared: (status: 200, count: shared.length),
        previous: visible.value));
  }

  Future<void> loadPresence(int pk) async {
    try {
      presence[pk] = await SpacesApi.instance.presence(pk);
      presence.refresh();
    } catch (_) {}
  }

  void _setVisible(bool v) {
    if (visible.value == v) return;
    visible.value = v;
    unawaited(SharedPreferencesMethod.storage.setBool(_prefKey, v));
  }

  /// A new invite from another company (itp-ws "spaces_invite" to this user).
  final invites = StreamController<({String id, String spaceName, String company, String status})>.broadcast();

  void _onSocket(GlobalSocketEvent e) {
    final type = e.innerType ?? e.outerType;
    if (type == 'spaces_invite') {
      final inv = parseInviteFrame(e.data);
      if (inv == null) return;
      unawaited(load());
      invites.add(inv);
      return;
    }
    if (type != 'spaces_presence') return;
    final d = e.data;
    final pk = (d['spacePk'] as num?)?.toInt();
    if (pk == null) return;
    final online = (d['online'] as num?)?.toInt();
    final i = spaces.indexWhere((s) => s.pk == pk);
    if (i >= 0 && online != null) {
      spaces[i] = spaces[i].withOnline(online);
    }
    // Names and rooms come from the presence route (trusted names, S7);
    // debounce so a burst of joins is one request.
    _refresh?.cancel();
    _refresh = Timer(const Duration(milliseconds: 400), () => loadPresence(pk));
  }
}

/// itp-ws frame "spaces_invite" {id, spaceName, company, status}. Null when it
/// carries no id.
({String id, String spaceName, String company, String status})? parseInviteFrame(Map<String, dynamic> d) {
  final id = d['id']?.toString() ?? '';
  if (id.isEmpty) return null;
  return (
    id: id,
    spaceName: (d['spaceName'] ?? 'a space').toString(),
    company: (d['company'] ?? '').toString(),
    status: (d['status'] ?? 'pending').toString(),
  );
}
