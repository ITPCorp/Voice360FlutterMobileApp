// Who is in which space right now, for the Spaces tab. Loads GET /spaces and
// GET /spaces/<pk>/presence, then follows the itp-ws `spaces_presence` event
// on the account channel (m2-backend-status.md section 3) so counts move live.
import 'dart:async';

import 'package:get/get.dart';
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/services/global_socket_service.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/spaces/spaces_api.dart';

class SpacesDirectory {
  SpacesDirectory._();
  static final SpacesDirectory instance = SpacesDirectory._();
  static const _prefKey = 'spaces_tab_visible';

  final spaces = <SpaceSummary>[].obs;
  final presence = <int, List<Presence>>{}.obs;
  final loading = false.obs;
  final error = RxnString();

  /// Show the Spaces tab: the account has at least one space (no UCX plan
  /// flag exists yet, see m2-backend-status.md section 5). Remembered so the
  /// tab is there at once on the next start.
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
      final list = await SpacesApi.instance.list();
      spaces.assignAll(list);
      error.value = null;
      _setVisible(list.isNotEmpty);
      for (final s in list) {
        unawaited(loadPresence(s.pk));
      }
    } on SpacesApiError catch (e) {
      // 404 = Spaces is not on for this account (SPACES_ACCOUNTS gate) or not deployed.
      if (e.status == 404 || e.status == 403) _setVisible(false);
      error.value = e.status == 404 ? null : e.message;
    } catch (e) {
      error.value = 'Could not load Spaces. Pull to retry.';
    } finally {
      loading.value = false;
    }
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

  void _onSocket(GlobalSocketEvent e) {
    final type = e.innerType ?? e.outerType;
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
