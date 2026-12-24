import 'package:flutter/material.dart';
import 'package:itp_voice/services/chat_photo.dart';
import 'package:video_player/video_player.dart';

/// Full-screen player for a video or voice memo in a conversation.
class ChatPlayerScreen extends StatefulWidget {
  const ChatPlayerScreen({super.key, required this.media, required this.isAudio});
  final ChatPhoto media;
  final bool isAudio;

  @override
  State<ChatPlayerScreen> createState() => _ChatPlayerScreenState();
}

class _ChatPlayerScreenState extends State<ChatPlayerScreen> {
  late VideoPlayerController _player;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  void _open() {
    // mixWithOthers: watching a clip must not take the audio away from a call.
    final player = _player = VideoPlayerController.networkUrl(
      widget.media.original,
      httpHeaders: widget.media.headers,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    player.initialize().then((_) {
      if (!mounted || player != _player) return;
      setState(() {});
      player.play();
    }).catchError((Object _) {
      if (mounted && player == _player) setState(() => _failed = true);
    });
  }

  void _retry() {
    _player.dispose();
    setState(() {
      _failed = false;
      _open();
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  static String _clock(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  Future<void> _toggle(VideoPlayerValue value) async {
    if (value.isPlaying) return _player.pause();
    if (value.position >= value.duration) await _player.seekTo(Duration.zero);
    await _player.play();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isAudio ? 'Voice message' : 'Video';
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(title, style: const TextStyle(color: Colors.white)),
        leading: CloseButton(onPressed: () => Navigator.pop(context)),
      ),
      body: SafeArea(
        child: _failed
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('This ${title.toLowerCase()} could not be played.',
                      style: const TextStyle(color: Colors.white)),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _retry, child: const Text('Try again')),
                ]),
              )
            : ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: _player,
                builder: (context, value, _) {
                  if (!value.isInitialized) {
                    return const Center(child: CircularProgressIndicator(color: Colors.white));
                  }
                  return Column(children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _toggle(value),
                        child: Center(
                          child: widget.isAudio
                              ? const Icon(Icons.graphic_eq_rounded, color: Colors.white, size: 96)
                              : AspectRatio(
                                  aspectRatio: value.aspectRatio, child: VideoPlayer(_player)),
                        ),
                      ),
                    ),
                    Row(children: [
                      IconButton(
                        color: Colors.white,
                        iconSize: 36,
                        tooltip: value.isPlaying ? 'Pause' : 'Play',
                        icon: Icon(value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                        onPressed: () => _toggle(value),
                      ),
                      Expanded(
                        child: VideoProgressIndicator(_player,
                            allowScrubbing: true,
                            padding: const EdgeInsets.symmetric(vertical: 16)),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text('${_clock(value.position)} / ${_clock(value.duration)}',
                            style: const TextStyle(color: Colors.white)),
                      ),
                    ]),
                  ]);
                },
              ),
      ),
    );
  }
}
