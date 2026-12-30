// voice-api Spaces routes (out/ucx-spaces/m2-backend-status.md).
// Members: ${BASE_URL_ITP_VOICE}<apiId>/my-extension/spaces/... with the portal JWT.
// Guests:  ${BASE_URL_ITP_VOICE}spaces-guest/<code> (public), then their own
//          GuestJoin.token as the bearer for map/asset reads.
// Responses use the voice-api envelope {result, errors, error, message}.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:itp_voice/helpers/config.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/spaces/placement.dart';
import 'package:itp_voice/spaces/recording.dart';
import 'package:itp_voice/spaces/schema.dart';
import 'package:itp_voice/storage_keys.dart';

class SpacesApiError implements Exception {
  final int status;
  final String message;

  /// voice-api's error.code (SPACES_OWN_ACCOUNT, SPACES_INVITE_PENDING, ...).
  final String? code;
  const SpacesApiError(this.status, this.message, {this.code});

  /// 409 on POST /spaces/guest-join: the link is for the user's own account.
  bool get ownAccount => status == 409 && code == 'SPACES_OWN_ACCOUNT';

  /// Guest links answer one 404 for every failure on purpose.
  bool get gone => status == 404 || status == 400 || status == 409 || status == 410;
  bool get busy => status == 429;
  @override
  String toString() => 'SpacesApiError($status, $message)';
}

class SpacesApi {
  SpacesApi({http.Client? client}) : _http = client ?? http.Client();
  static final SpacesApi instance = SpacesApi();

  final http.Client _http;
  static const _timeout = Duration(seconds: 15);

  /// Web app host: guest links, the art manifest.
  static String get webHost => Config.isDev ? 'ucx.dev.voice360.app' : 'ucx.voice360.app';
  static Set<String> get guestHosts => {'ucx.dev.voice360.app', 'ucx.voice360.app'};

  String? get _apiId => SharedPreferencesMethod.getString(StorageKeys.API_ID);
  String? get _jwt => SharedPreferencesMethod.getString(StorageKeys.REFRESH_TOKEN);

  bool get signedIn => (_apiId ?? '').isNotEmpty && (_jwt ?? '').isNotEmpty;

  String _member([String path = '']) => '${Config.BASE_URL_ITP_VOICE}$_apiId/my-extension/spaces$path';
  String _guest(String path) => '${Config.BASE_URL_ITP_VOICE}spaces-guest$path';

  Future<dynamic> _send(String method, String url, {String? bearer, Object? body}) async {
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (bearer != null && bearer.isNotEmpty) 'Authorization': 'Bearer $bearer',
    };
    final uri = Uri.parse(url);
    final http.Response res;
    switch (method) {
      case 'POST':
        res = await _http.post(uri, headers: headers, body: body == null ? null : jsonEncode(body)).timeout(_timeout);
      case 'PUT':
        res = await _http.put(uri, headers: headers, body: body == null ? null : jsonEncode(body)).timeout(_timeout);
      default:
        res = await _http.get(uri, headers: headers).timeout(_timeout);
    }
    dynamic json;
    try {
      json = res.body.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'HTTP ${res.statusCode}';
      String? code;
      if (json is Map) {
        final err = json['error'];
        if (err is Map) {
          code = err['code']?.toString();
          msg = (json['message'] ?? err['error_message'] ?? msg).toString();
        } else {
          msg = (json['message'] ?? err ?? msg).toString();
        }
      }
      throw SpacesApiError(res.statusCode, msg, code: code);
    }
    if (json is Map && json.containsKey('result')) return json['result'];
    return json;
  }

  // ---------------------------------------------------------------- members

  Future<List<SpaceSummary>> list() async {
    final r = await _send('GET', _member(), bearer: _jwt);
    if (r is! List) return const [];
    return r.whereType<Map>().map((e) => SpaceSummary.fromJson(e.cast<String, dynamic>())).toList();
  }

  Future<({SpaceMap map, int version})> map(int pk, String mapId) async {
    final r = await _send('GET', _member('/$pk/maps/${Uri.encodeComponent(mapId)}'), bearer: _jwt);
    final m = (r as Map).cast<String, dynamic>();
    return (map: SpaceMap.fromJson((m['map'] as Map).cast<String, dynamic>()), version: (m['version'] as num?)?.toInt() ?? 0);
  }

  Future<List<Presence>> presence(int pk) async {
    final r = await _send('GET', _member('/$pk/presence'), bearer: _jwt);
    if (r is! List) return const [];
    return r.whereType<Map>().map((e) => Presence.fromJson(e.cast<String, dynamic>())).toList();
  }

  /// GET /spaces/<pk>/recording (#54174): the space's recording policy, for REC
  /// marks on the room list before joining. null when this voice-api has no
  /// recording, the call fails or the answer is malformed: no marks, never an error.
  Future<RecordingPolicy?> recordingPolicy(int pk) async {
    try {
      return checkPolicy(await _send('GET', _member('/$pk/recording'), bearer: _jwt));
    } catch (_) {
      return null;
    }
  }

  Future<JoinGrant> join(int pk) async {
    final r = await _send('POST', _member('/$pk/join'), bearer: _jwt);
    return JoinGrant.fromJson((r as Map).cast<String, dynamic>());
  }

  // ---------------------------------------------------------------- shared with me
  // Spaces of other companies this user was invited to (docs/SPACES.md "People
  // from other companies"). Under the user's OWN account; these routes work
  // even when that account has no Spaces of its own.

  Future<List<SharedSpace>> shared() async => SharedSpace.parseList(await _send('GET', _member('/shared'), bearer: _jwt));

  Future<SharedSpace?> acceptShared(String id) async {
    final r = await _send('POST', _member('/shared/${Uri.encodeComponent(id)}/accept'), bearer: _jwt);
    return r is Map ? SharedSpace.fromJson(r.cast<String, dynamic>()) : null;
  }

  Future<void> declineShared(String id) => _send('POST', _member('/shared/${Uri.encodeComponent(id)}/decline'), bearer: _jwt);

  /// ExternalJoin: a guest-shaped grant (read map/assets through the guest
  /// routes with its token). 409 SPACES_INVITE_PENDING before accept.
  Future<JoinGrant> joinShared(String id) async {
    final r = await _send('POST', _member('/shared/${Uri.encodeComponent(id)}/join'), bearer: _jwt);
    return JoinGrant.fromJson((r as Map).cast<String, dynamic>());
  }

  /// A signed-in user opening ANOTHER company's guest link: a guest grant
  /// named "Name · Company". 404 = link gone, 409 SPACES_OWN_ACCOUNT = the
  /// link is for this user's own account (open the space as a member).
  Future<JoinGrant> signedInGuestJoin(String code) async {
    final r = await _send('POST', _member('/guest-join'), bearer: _jwt, body: {'code': code});
    return JoinGrant.fromJson((r as Map).cast<String, dynamic>());
  }

  // ---------------------------------------------------------------- guests

  Future<GuestLinkInfo> guestInfo(String code) async {
    final r = await _send('GET', _guest('/${Uri.encodeComponent(code)}'));
    return GuestLinkInfo.fromJson((r as Map).cast<String, dynamic>());
  }

  Future<JoinGrant> guestJoin(String code, String name, {Map<String, dynamic>? look}) async {
    final r = await _send('POST', _guest('/${Uri.encodeComponent(code)}/join'),
        body: {'name': name, if (look != null) 'look': look});
    return JoinGrant.fromJson((r as Map).cast<String, dynamic>());
  }

  Future<({SpaceMap map, int version})> guestMap(String guestToken, String mapId) async {
    final r = await _send('GET', _guest('/maps/${Uri.encodeComponent(mapId)}'), bearer: guestToken);
    final m = (r as Map).cast<String, dynamic>();
    return (map: SpaceMap.fromJson((m['map'] as Map).cast<String, dynamic>()), version: (m['version'] as num?)?.toInt() ?? 0);
  }

  // ---------------------------------------------------------------- art

  static Library? _lib;

  /// The editor's art library (public, cached for the process).
  Future<Library> library() async {
    final cached = _lib;
    if (cached != null) return cached;
    try {
      final res = await _http.get(Uri.https(webHost, '/spaces/library/manifest.json')).timeout(_timeout);
      if (res.statusCode == 200) {
        final lib = Library.fromJson((jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast<String, dynamic>());
        _lib = lib;
        return lib;
      }
    } catch (_) {}
    return Library.empty;
  }

  static Uri libraryImage(String path) => Uri.https(webHost, '/spaces/library/$path');
}

/// A guest link out of any URL the app is handed:
///   https://ucx.dev.voice360.app/spaces/guest/<code>   (universal link / App Link)
///   https://ucx.voice360.app/spaces/guest/<code>
///   voice360://spaces/guest/<code>                     (the web page's "Open in app" button)
String? guestCodeFromUri(Uri u) {
  final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
  List<String> path;
  if (u.scheme == 'voice360') {
    // voice360://spaces/guest/<code>: host = spaces
    path = [if (u.host.isNotEmpty) u.host, ...segs];
  } else if ((u.scheme == 'https' || u.scheme == 'http') && SpacesApi.guestHosts.contains(u.host)) {
    path = segs;
  } else {
    return null;
  }
  if (path.length == 3 && path[0] == 'spaces' && path[1] == 'guest') {
    final code = path[2];
    if (RegExp(r'^[A-Za-z0-9_-]{8,128}$').hasMatch(code)) return code;
  }
  return null;
}
