import 'package:injectable/injectable.dart';
import 'package:itp_voice/repo/auth_repo.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/storage_keys.dart';

@lazySingleton
class NumbersService {
  AuthRepo authRepo = AuthRepo();
  List<String> chatNumbers = <String>[];

  String getCurrentCallNumber() {
    String? numberFromStorage = SharedPreferencesMethod.storage.getString(StorageKeys.CURRENT_CALL_NUMBER);
    if (numberFromStorage != null && numberFromStorage.toString().isNotEmpty) {
      return numberFromStorage;
    } else if (chatNumbers.isNotEmpty) {
      return chatNumbers[0];
    }
    return '+18637580072';
  }

  /// Load the numbers saved by the last successful fetch. True when there
  /// were some, so a cold start can open the app and refresh them behind.
  bool loadCached() {
    try {
      final saved = SharedPreferencesMethod.storage.getStringList(StorageKeys.CHAT_NUMBERS);
      if (saved == null || saved.isEmpty) return false;
      if (chatNumbers.isEmpty) chatNumbers = saved;
      return true;
    } catch (_) {
      return false;
    }
  }

  getUpdatedNumbersList() async {
    try {
      final fresh = await authRepo.getChatNumbers();
      // getChatNumbers answers [] on a network error too: keep what we had.
      if (fresh.isNotEmpty || chatNumbers.isEmpty) chatNumbers = fresh;
      if (fresh.isNotEmpty) {
        await SharedPreferencesMethod.storage.setStringList(StorageKeys.CHAT_NUMBERS, fresh);
      }
    } catch (e) {
      if (e == "401") {
        throw ("401");
      }
    }
  }
}
