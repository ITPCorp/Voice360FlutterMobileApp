import 'package:flutter/foundation.dart' show kDebugMode;
import 'dart:convert';
// import 'package:alice/alice.dart';
// import 'package:beyown_flutter/screens/widgets/custom_loader.dart';
// import 'package:beyown_flutter/screens/widgets/custom_toast.dart';
import 'package:dio/dio.dart' as pdio;
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:itp_voice/locator.dart';
import 'package:itp_voice/repo/auth_repo.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/services/numbers_service.dart';
import 'package:itp_voice/services/session_keeper.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:itp_voice/widgets/custom_loader.dart';
import 'package:itp_voice/widgets/custom_toast.dart';

class BaseRequester {
  AuthRepo _authRepo = AuthRepo();

  /// Re-entry guard: when an API hits 401 we call `logoutUser()` which itself
  /// hits `/auth/logout` — a 401 from THAT call must not retrigger the
  /// handler or we recurse forever (we hit that bug live; the app spammed
  /// thousands of /auth/logout calls per second).
  bool _unauthorizedHandled = false;

  /// Centralized handler for 401 responses (and for a session refresh that
  /// the server refused). Idempotent, safe to call from any HTTP verb's
  /// response branch.
  ///
  /// "Remember me" (#53034): first sign in again with the saved login, as
  /// 2.1.9 did, and stay where the user is. A 2FA contact gets the code step
  /// only. Without a saved login (or if it no longer works) the user is
  /// logged out and the login screen prefills the email.
  Future<void> handleUnauthorized({bool tryRefresh = true}) async {
    if (_unauthorizedHandled) return;
    _unauthorizedHandled = true;
    try {
      if (tryRefresh) {
        // Usually the 24 h JWT ran out while the phone slept and the resume
        // refresh has not landed yet. The device token renews it: stay in.
        // (SessionKeeper passes tryRefresh: false, it already tried.)
        try {
          final keeper = locator<SessionKeeper>();
          final status = await keeper.refreshNow();
          if (status == RefreshStatus.ok) {
            keeper.start();
            return;
          }
          if (status == RefreshStatus.failed) {
            // Network trouble: keep the session, the next call or resume retries.
            return;
          }
        } catch (_) {}
      }
      dynamic relogin;
      try {
        relogin = await _authRepo.signInWithSavedLogin();
      } catch (_) {}
      if (relogin == true) {
        try {
          locator<SessionKeeper>().start();
        } catch (_) {}
        return;
      }
      try {
        await _authRepo.logoutUser();
      } catch (_) {/* logout request can itself fail; ignore */}
      if (relogin is MfaChallenge) {
        AuthRepo.pendingChallenge = relogin;
        Get.offAllNamed(Routes.LOGIN_SCREEN_ROUTE);
        CustomToast.showToast('Enter the code from your authenticator app to stay signed in', true);
        return;
      }
      Get.offAllNamed(Routes.LOGIN_SCREEN_ROUTE);
      CustomToast.showToast('Session expired, please log in again', true);
    } finally {
      // Reset the guard after the user lands on the login screen so a future
      // session can also trigger the handler.
      Future.delayed(const Duration(seconds: 2), () {
        _unauthorizedHandled = false;
      });
    }
  }

  // late String baseURL = "https://gym.vidseries.com/";
  // late String BearerImageUrl = "https://gym.vidseries.com/";
  late String BearerImageUrl = "https://gym.globalcaregroup.net/";
  // late String imagesUrl = "https://gym.vidseries.com/static/images/";
  late String imagesUrl = "https://gym.globalcaregroup.net/static/images/";

  // late FirebaseAuth _auth = FirebaseAuth.instance;

  String? token;

  // static NavigationService _navigationService = locator<NavigationService>();

  // static Alice alice = Alice(
  //     showNotification: true,
  //     navigatorKey: Get.rootController.key,
  //     darkTheme: true);

  Future baseGetAPI(url,
      {successMsg,
      loading,
      status,
      utfDecoded,
      bool return404 = false,
      bool errorToast = true,
      bool direct = false}) async {
    // Map data = await SharedPreferencesMethod.getUserInfo();
    await updateToken();
    // _auth.passw

    if (loading == true && loading != null) {
      CustomLoader.showLoader();
    }

    // String bearerAuth = 'Bearer ' + data['token'];

    String bearerAuth = 'Bearer $token';
    http.Response response;
    try {
      _debugLog("------base request.dart-----Url----1---${url}");
      response = await http.get(
        Uri.parse(url),
        headers: <String, String>{'Content-Type': 'application/json; charset=UTF-8', 'Authorization': bearerAuth},
      );
      _debugLog("------base request.dart-----baseGetAPI----2---${response.body}");
      _logRequestOnAlice(response);
      _debugLog("------base request.dart----line no 68-Url----3---");
      // log(response.body.toString());
      if (loading == true && loading != null) {
        CustomLoader.dismisLoader();
      }

      if (direct == true) {
        return response.body;
      }

      if (status != null) {
        return response.statusCode;
      }

      var jsonData;
      if (response.statusCode == 200) {
        if (utfDecoded == true) {
          jsonData = json.decode(utf8.decode(response.bodyBytes));

          return jsonData;
        }
        jsonData = json.decode(response.body);
        if (successMsg != null) {
          CustomToast.showToast(successMsg, false);
        }
        return jsonData;
      } else if (response.statusCode == 401) {
        await handleUnauthorized();
        return response.statusCode;
      } else {
        jsonData = json.decode(response.body);
      }
    } catch (SocketException) {
      if (loading == true && loading != null) {
        CustomLoader.dismisLoader();
      }
      CustomToast.showToast(
          "Could not connect. Check your connection and try again.",
          true);

      return null;
    }
  }

  /// [errorBody]: with useDio, called with the decoded body of a non-2xx
  /// response so the caller can show the server's reason. The return value
  /// stays null on errors, as before.
  Future basePostAPI(url, body,
      {successMsg,
      loading,
      protected = false,
      bool useDio = false,
      void Function(Object? body)? errorBody}) async {
    protected ? await updateToken() : null;

    if (loading == true && loading != null) {
      // CustomLoader.showLoader();

      // EasyLoading.show(status: 'Please wait...',indicator: Container(height: 100,width: 100,color: Colors.red,),);
    }

    String bearerAuth = 'Bearer $token';

    if (useDio) {
      try {
        pdio.Dio dio = pdio.Dio();
        pdio.Response resp = await dio.post(
          url,
          data: pdio.FormData.fromMap(body),
          options: pdio.Options(
            headers: {
              'Authorization': bearerAuth,
            },
          ),
        );
        if (resp.statusCode == 200) {
          // Note: resp.data is decoded JSON (Map), not a String, so concatenating
          // with a literal would throw. Use string interpolation if you need to log.
          _debugLog('Check 1 ${resp.data}');
          return resp.data;
        }
        return;
      } catch (e) {
        if (e is pdio.DioError) {
          _debugLog(e.response);
          errorBody?.call(e.response?.data);
        } else {
          _debugLog(e);
        }

        // CustomToast.showToast(e.toString(), true);
        return;
      }
    }

    http.Response response;
    _debugLog(body);
    _debugLog(url);

    try {
      response = await http.post(
        Uri.parse(url),
        headers: protected
            ? <String, String>{'Content-Type': 'application/json; charset=UTF-8', 'Authorization': bearerAuth}
            : <String, String>{
                'Content-Type': 'application/json; charset=UTF-8',
              },
        body: body,
      );

      _logRequestOnAlice(response);
      // CustomLoader.dismisLoader();

      var jsonData;
      _debugLog(response.statusCode);
      _debugLog(response.body);
      if (response.statusCode == 200) {
        jsonData = json.decode(response.body);
        if (successMsg != null) {
          CustomToast.showToast(successMsg, false);
        }
        if (jsonData['isSuccess'] == false) {
          CustomToast.showToast(jsonData['message'], true);
          return;
        }
        return jsonData;
      } else if (response.statusCode == 400) {
        jsonData = json.decode(response.body);
        return jsonData;
      } else if (response.statusCode == 401) {
        await handleUnauthorized();
        return;
      } else {
        throw Exception('Failed');
      }
    } catch (SocketException) {
      _debugLog(SocketException);
      // CustomLoader.dismisLoader();
      return null;
    }
  }

  Future basePatchAPI(url, body, {successMsg, loading, protected = false, bool jsonType = true}) async {
    protected ? await updateToken() : null;

    if (loading == true && loading != null) {
      // CustomLoader.showLoader();

      // EasyLoading.show(status: 'Please wait...',indicator: Container(height: 100,width: 100,color: Colors.red,),);
    }

    String bearerAuth = 'Bearer $token';

    http.Response response;
    _debugLog(body);
    _debugLog(url);

    try {
      response = await http.patch(Uri.parse(url),
          headers: protected
              ? jsonType == true
                  ? <String, String>{'Content-Type': 'application/json; charset=UTF-8', 'Authorization': bearerAuth}
                  : <String, String>{'Authorization': bearerAuth}
              : <String, String>{
                  'Content-Type': 'application/json; charset=UTF-8',
                },
          body: (body));

      _logRequestOnAlice(response);
      // CustomLoader.dismisLoader();

      var jsonData;
      _debugLog(response.statusCode);
      _debugLog(response.body);
      if (response.statusCode == 200) {
        jsonData = json.decode(response.body);
        if (successMsg != null) {
          CustomToast.showToast(successMsg, false);
        }
        if (jsonData['isSuccess'] == false) {
          CustomToast.showToast(jsonData['message'], true);
          return;
        }
        return jsonData;
      } else if (response.statusCode == 400) {
        jsonData = json.decode(response.body);
        return jsonData;
      } else if (response.statusCode == 401) {
        await handleUnauthorized();
        return;
      } else {
        throw Exception('Failed');
      }
    } catch (SocketException) {
      _debugLog(SocketException);
      // CustomLoader.dismisLoader();
      return null;
    }
  }

  Future basePutAPI(url, body, {successMsg, loading, protected = false}) async {
    protected ? await updateToken() : null;

    if (loading == true && loading != null) {
      CustomLoader.showLoader();
    }

    String bearerAuth = 'Bearer $token';

    http.Response response;

    try {
      response = await http.put(Uri.parse(url),
          headers: <String, String>{'Content-Type': 'application/json; charset=UTF-8', 'Authorization': bearerAuth},
          body: jsonEncode(body));

      _logRequestOnAlice(response);
      if (loading == true) CustomLoader.dismisLoader();

      var jsonData;
      if (response.statusCode == 200) {
        jsonData = json.decode(response.body);
        if (successMsg != null) {
          CustomToast.showToast(successMsg, false);
        }
        return jsonData;
      } else if (response.statusCode == 400) {
        jsonData = json.decode(response.body);
        // CustomToast.showToast("Error",jsonData["message"], true);
        // return {};
        return jsonData;
      } else if (response.statusCode == 401) {
        await handleUnauthorized();
        return;
      } else {
        throw Exception('Failed');
      }
    } catch (SocketException) {
      _debugLog(SocketException);
      if (loading == true) CustomLoader.dismisLoader();
      return null;
    }
  }

  Future baseDeleteAPI(url, body, {successMsg, loading, protected = false}) async {
    protected ? await updateToken() : null;

    if (loading == true && loading != null) {
      CustomLoader.showLoader();
    }

    String bearerAuth = 'Bearer $token';

    http.Response response;

    try {
      response = await http.delete(Uri.parse(url),
          headers: <String, String>{'Content-Type': 'application/json; charset=UTF-8', 'Authorization': bearerAuth},
          body: jsonEncode(body));

      _logRequestOnAlice(response);
      if (loading == true) CustomLoader.dismisLoader();

      var jsonData;
      if (response.statusCode == 200) {
        jsonData = json.decode(response.body);
        if (successMsg != null) {
          CustomToast.showToast(successMsg, false);
        }
        return jsonData;
      } else if (response.statusCode == 400 || response.statusCode == 404) {
        jsonData = json.decode(response.body);
        // CustomToast.showToast("Error",jsonData["message"], true);
        // return {};
        return jsonData;
      } else if (response.statusCode == 401) {
        await handleUnauthorized();
        return;
      } else {
        throw Exception('Failed');
      }
    } catch (SocketException) {
      _debugLog(SocketException);
      if (loading == true) CustomLoader.dismisLoader();

      return null;
    }
  }

  static void _logRequestOnAlice(http.Response response) {
    // if (isDevelopmentMode == true) {
      // alice.onHttpResponse(response);
    // }
  }

  Future updateToken() async {
    final _token =
        SharedPreferencesMethod.getString(StorageKeys.REFRESH_TOKEN);
    token = _token ?? '';
  }
}

class BaseRequesterMethods {
  static var baseRequester = Get.find<BaseRequester>();
}

/// API traffic (URLs, bodies, responses) goes to the log only in debug builds. Responses carry secrets
/// (SIP device passwords from /my-extension/devices), and release builds used to print them to logcat.
void _debugLog(Object? message) {
  if (kDebugMode) print(message);
}
