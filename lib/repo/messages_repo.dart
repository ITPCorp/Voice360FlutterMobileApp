import 'package:flutter/foundation.dart' show kDebugMode;
import 'dart:convert';
import 'package:itp_voice/helpers/whatsapp_composer.dart';
import 'package:itp_voice/helpers/config.dart';

import 'package:dio/dio.dart';
import 'package:itp_voice/helpers/group_chat.dart';
import 'package:itp_voice/models/get_message_threads_response_model/get_message_threads_response_model.dart' hide Result;
import 'package:itp_voice/models/get_message_threads_response_model/get_message_threads_response_model.dart' as thr show Result;
import 'package:itp_voice/models/get_thread_messages_response_model/get_thread_messages_response_model.dart';
import 'package:itp_voice/repo/base_requester.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/services/demo_mode_service.dart';
import 'package:itp_voice/storage_keys.dart';

class MessagesRepo {
  /// Pagination size for the threads list. Matches voice360-fe (15).
  static const int kThreadsPageLimit = 15;

  /// Fetch a page of SMS threads for [myNumber]. Pass [offset] = 0 for the
  /// first page; subsequent pages add [kThreadsPageLimit] each time.
  getMessageThreads(String myNumber, {int offset = 0}) async {
    if (DemoModeService.instance.enabled) {
      // First page only — pretend pagination ended.
      if (offset > 0) {
        final empty = GetMessageThreadsResponseModel();
        empty.result = thr.Result(messageThreads: const []);
        return empty;
      }
      return DemoModeService.instance.fakeThreadsResponse();
    }
    String? apiId = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    try {
      final base = Endpoints.GET_MESSAGE_THREADS(apiId, myNumber);
      final url = '$base?offset=$offset&limit=$kThreadsPageLimit';
      final apiResponse =
          await BaseRequesterMethods.baseRequester.baseGetAPI(url);
      if (!apiResponse['errors']) {
        GetMessageThreadsResponseModel response =
            GetMessageThreadsResponseModel.fromJson(apiResponse);
        return response;
      }
      return "Something went wrong";
    } catch (e) {
      print(e.toString());
      return "Something went wrong";
    }
  }

  getThreadMessages(String threadId, String myNumber, {int? before}) async {
    if (DemoModeService.instance.enabled) {
      return DemoModeService.instance.fakeThreadMessages(threadId);
    }
    String? apiId = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    try {
      String number = myNumber;
      final apiResponse = await BaseRequesterMethods.baseRequester.baseGetAPI(
        Endpoints.GET_THREAD_MESSAGES(apiId, number, threadId) +
            (before == null ? '' : '?before=$before'),
      );
      if (!apiResponse['errors']) {
        GetThreadMessagesResponseModel response = GetThreadMessagesResponseModel.fromJson(apiResponse);
        return response;
      }
      return "Something went wrong";
    } catch (e) {
      print(e.toString());
      return "Something went wrong";
    }
  }

  Future<void> markAsRead(String threadId, String myNumber) async {
    if (DemoModeService.instance.enabled) return;
    String? apiId = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    try {
      String number = myNumber;
      final apiResponse = await BaseRequesterMethods.baseRequester.basePostAPI(
        Endpoints.MARK_AS_READ(apiId, number, threadId),
        jsonEncode(''),
        protected: true,
      );
      if (!apiResponse['errors']) {
        return;
      }
      return;
    } catch (e) {
      print(e.toString());
    }
  }

  /// Server-side thread lookup by participant set (voice-api find-thread).
  /// [peers] is everyone but us: one number for a 1:1, all of them for a
  /// group. Returns the thread id, or null when there is none or the call
  /// failed (the caller falls back to the cached threads list).
  Future<String?> findThread(String myNumber, List<String> peers) async {
    if (DemoModeService.instance.enabled || peers.isEmpty) return null;
    final String? apiId = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    try {
      final res = await BaseRequesterMethods.baseRequester.baseGetAPI(
        Endpoints.FIND_THREAD(apiId, myNumber, findThreadQuery(peers)),
        errorToast: false,
      );
      if (res is Map && res['errors'] == false) {
        return threadIdFromFindThread(res);
      }
      return null;
    } catch (e) {
      print(e.toString());
      return null;
    }
  }

  /// Body of the last failed send (voice-api's {message, error}), for the
  /// caller to turn into a reason with sendErrorMessage(). Null on success.
  Object? lastSendErrorBody;

  Future<Map> contactActivity(int contactId, int offset) async {
    final id = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    final url = '${Config.BASE_URL_ITP_VOICE}$id/my-extension/contact-activity/$contactId?offset=$offset&limit=20';
    final page = await BaseRequesterMethods.baseRequester.baseGetAPI(url, errorToast: false);
    if (page is! Map || page['result'] is! List) throw StateError('Activity unavailable');
    return page;
  }

  Future<WhatsAppOptions> whatsAppOptions(String line, String peer) async {
    final id = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    if (DemoModeService.instance.enabled) return WhatsAppOptions({});
    final url = Uri.parse('${Config.BASE_URL_ITP_VOICE}$id/my-extension/chat/$line/send-options')
        .replace(queryParameters: {'to': toE164(peer)});
    final res = await BaseRequesterMethods.baseRequester.baseGetAPI(url.toString(), errorToast: false);
    final wa = res is Map && res['result'] is Map && res['result']['channels'] is Map ? res['result']['channels']['whatsapp'] : null;
    if (wa is! Map) throw StateError('Could not load WhatsApp sending options.');
    return WhatsAppOptions(wa);
  }

  Future<Messages?> sendWhatsApp(String line, String peer, String text,
      {String? photo, Map<String,dynamic>? template}) async {
    final id = SharedPreferencesMethod.getString(StorageKeys.API_ID);
    final fields = {'to_number': toE164(peer), 'body': text, ...?template,
      if (photo != null) 'file': await MultipartFile.fromFile(photo, contentType: DioMediaType.parse(
          photo.toLowerCase().endsWith('.png') ? 'image/png' : photo.toLowerCase().endsWith('.jpg') || photo.toLowerCase().endsWith('.jpeg') ? 'image/jpeg' : 'application/octet-stream'))};
    lastSendErrorBody = null;
    final res = await BaseRequesterMethods.baseRequester.basePostAPI(
        '${Config.BASE_URL_ITP_VOICE}$id/my-extension/chat/whatsapp/$line/send', fields,
        useDio: true, protected: true, errorBody: (body) => lastSendErrorBody = body);
    if (res is! Map || res['errors'] == true || res['result'] is! Map) return null;
    return Messages.fromJson(Map<String,dynamic>.from(res['result']), rawUtc: true)
      ..itemType = 'whatsapp';
  }

  /// Send one message. [to] is the `to_numbers_list` JSON, see
  /// toNumbersListJson(); a group send lists every recipient in it and goes
  /// out as one request, one thread, one message.
  Future<Messages?> sendMessage(String myNumber, String body, String to,
      [String? image]) async {
    final String? apiId =
        SharedPreferencesMethod.getString(StorageKeys.API_ID);
    lastSendErrorBody = null;
    try {
      final Map<String, dynamic> data = {
        "body": body,
        "from_number": myNumber,
        "to_numbers_list": to,
      };
      if (image != null) {
        data["file"] = await MultipartFile.fromFile(image);
      }
      final resp = await BaseRequesterMethods.baseRequester.basePostAPI(
        Endpoints.SEND_MESSAGE(apiId, myNumber),
        data,
        useDio: true,
        errorBody: (b) => lastSendErrorBody = b,
      );
      if (resp is! Map || resp["result"] is! Map) return null;
      return Messages.fromJson(
          (resp["result"] as Map).cast<String, dynamic>(), rawUtc: true);
    } catch (e) {
      if (e is DioException) {
        if (kDebugMode) print(e.response);
      }
      print(e.toString());
      return null;
    }
  }
}
