import 'package:itp_voice/helpers/config.dart';

class ChatPhoto {
  final Uri original;
  final Uri preview;
  final Map<String, String> headers;

  const ChatPhoto(this.original, this.preview, this.headers);

  static ChatPhoto? resolve(String media, String? account, String? bearer) {
    final uri = Uri.tryParse(media);
    if (uri == null || media.isEmpty) return null;
    // Older messages can already contain a public HTTPS photo URL.
    if (uri.scheme == 'https' && uri.host.isNotEmpty) {
      return ChatPhoto(uri, uri, const {});
    }
    if (uri.hasScheme ||
        media.contains('/') ||
        media == '.' ||
        media == '..' ||
        account == null ||
        account.isEmpty ||
        bearer == null ||
        bearer.isEmpty) {
      return null;
    }
    final base = Uri.parse(Config.BASE_URL_ITP_VOICE);
    final original = base.replace(pathSegments: [
      ...base.pathSegments.where((s) => s.isNotEmpty),
      account,
      'my-extension',
      'chat',
      'media',
      media,
    ]);
    return ChatPhoto(
        original,
        original.replace(queryParameters: {'preview': '1'}),
        {'Authorization': 'Bearer $bearer'});
  }
}
