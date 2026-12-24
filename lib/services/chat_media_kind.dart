/// What a chat attachment is, going by its stored file name. voice-api stores
/// received video as MP4 and voice memos as M4A or MP3; the other extensions
/// are WhatsApp files and originals it could not convert.
enum ChatMediaKind { photo, video, audio, file }

const _video = {'mp4', 'm4v', 'mov', '3gp', '3g2', 'webm'};
const _audio = {'mp3', 'm4a', 'aac', 'amr', 'ogg', 'opus', 'wav'};
const _file = {
  'pdf', 'vcf', 'vcard', 'x-vcard', 'txt', //
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx',
};

String chatMediaExtension(String media) {
  final path = Uri.tryParse(media)?.path ?? media;
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
}

/// Anything unknown stays a photo, which is what the app always assumed.
ChatMediaKind chatMediaKind(String media) {
  final ext = chatMediaExtension(media);
  if (_video.contains(ext)) return ChatMediaKind.video;
  if (_audio.contains(ext)) return ChatMediaKind.audio;
  if (_file.contains(ext)) return ChatMediaKind.file;
  return ChatMediaKind.photo;
}

String chatFileLabel(String media) => switch (chatMediaExtension(media)) {
      'pdf' => 'PDF document',
      'vcf' || 'vcard' || 'x-vcard' => 'Contact card',
      'doc' || 'docx' => 'Word document',
      'xls' || 'xlsx' => 'Excel sheet',
      'ppt' || 'pptx' => 'PowerPoint',
      _ => 'File',
    };

/// Most the server takes in one upload; it shrinks the video itself.
const maxVideoUploadBytes = 45 * 1024 * 1024;
