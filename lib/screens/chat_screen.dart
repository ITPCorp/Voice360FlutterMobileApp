import 'dart:async';
import 'package:image_picker/image_picker.dart';
import 'package:itp_voice/helpers/whatsapp_composer.dart';
import 'package:flutter/material.dart';
import 'package:itp_voice/design/widgets/v360_live_list.dart';
import 'package:get/get.dart';
import 'package:itp_voice/controllers/base_screen_controller.dart';
import 'package:itp_voice/controllers/chat_controller.dart';
import 'package:itp_voice/controllers/messages_controller.dart';
import 'package:itp_voice/design/v360.dart';
import 'package:itp_voice/helpers/group_chat.dart';
import 'package:itp_voice/models/get_thread_messages_response_model/get_thread_messages_response_model.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/screens/transcript_modal.dart';
import 'package:itp_voice/services/call_media.dart';
import 'package:itp_voice/screens/chat_player_screen.dart';
import 'package:itp_voice/services/chat_media_kind.dart';
import 'package:itp_voice/services/chat_photo.dart';
import 'package:itp_voice/repo/shares_preference_repo.dart';
import 'package:itp_voice/storage_keys.dart';
import 'package:itp_voice/services/contact_resolver.dart';
import 'package:itp_voice/services/notification_inbox.dart';

import 'package:itp_voice/widgets/whatsapp_icon.dart';

part 'whatsapp_composer.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatController con;
  final BaseScreenController base = Get.find<BaseScreenController>();
  final ScrollController _scroll = ScrollController();
  bool _bound = false;

  late Worker _threadObserver;
  static _ChatScreenState? _notificationOwner;
  bool _current = false;

  void _updateNotificationThread() {
    if (_current) {
      _notificationOwner = this;
      NotificationInbox.setVisibleThread(con.threadId.value);
    } else if (identical(_notificationOwner, this)) {
      _notificationOwner = null;
      NotificationInbox.setVisibleThread(null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) == true;
    if (!_bound) {
      _bound = true;
      con = ChatController(ModalRoute.of(context)?.settings.arguments);
      ChatController.visible = con;
      con.onStart();
      _scroll.addListener(() {
        if (_scroll.hasClients && _scroll.position.extentAfter < 360) {
          con.loadOlderMessages();
        }
      });
      _threadObserver = ever(con.threadId, (_) => _updateNotificationThread());
    }
    _updateNotificationThread();
  }

  @override
  void dispose() {
    if (identical(ChatController.visible, con)) ChatController.visible = null;
    _threadObserver.dispose();
    _current = false;
    _updateNotificationThread();
    if (Get.isRegistered<MessagesController>()) {
      final newest = con.messages?.result?.messages?.firstOrNull;
      final pk = con.threadId.value;
      // After this frame: the list may not rebuild while this screen unmounts.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!Get.isRegistered<MessagesController>()) return;
        Get.find<MessagesController>().conversationClosed(
            int.tryParse('$pk'),
            text: newest?.messageBody,
            timestamp: newest?.messageTimestamp);
      });
    }
    con.onDelete();
    _scroll.dispose();
    super.dispose();
  }

  String _peerNumber() {
    final ps = con.messages?.result?.participants ?? [];
    final p = ps.firstWhere(
      (x) => x.isSelf != true,
      orElse: () => ps.isEmpty ? Participants() : ps.first,
    );
    return p.number ?? con.threadNumber ?? '';
  }

  /// Return the embedded `participant.contact` for the peer of this thread,
  /// or `null` if the server didn't attach one. Used to pass through to the
  /// (i) info screen so it doesn't depend on the local contacts cache.
  ParticipantContact? _participantContact() {
    final ps = con.messages?.result?.participants ?? const [];
    for (final p in ps) {
      if (p.isSelf == true) continue;
      if (p.contact != null) return p.contact;
    }
    return null;
  }

  String _peerDisplay() {
    // 1. If this chat was opened from a contact tap, use that contact's name.
    final c = con.contact;
    if (c != null) {
      final name = conversationName(c.firstname, c.lastname);
      if (name != null) return name;
    }
    // 2. Otherwise prefer the participant.contact the server embedded.
    final ps = con.messages?.result?.participants ?? const [];
    for (final p in ps) {
      if (p.isSelf == true) continue;
      final embedded = p.contactName;
      if (embedded != null && embedded.isNotEmpty) return embedded;
    }
    // 3. Fall back to a local cache lookup by phone number.
    final peer = _peerNumber();
    final fromCache = ContactResolver.resolveNameOrNull(peer);
    return fromCache ?? (peer.isEmpty ? 'Conversation' : conversationNumber(peer));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Obx(() {
          // Force re-render when loadTitle flips after participants populate.
          // ignore: unused_local_variable
          final _ = con.loadTitle.value;
          final members = con.members;
          final isGroup = isGroupThread(members);
          final display = isGroup ? groupDisplayName(members) : _peerDisplay();
          final number = _peerNumber();
          final formatted = conversationNumber(number);
          final subtitle = isGroup
              ? '${groupPeopleLabel(members)}: ${groupFullNames(members)}'
              : (formatted.isNotEmpty && display != formatted ? formatted : null);
          return Row(
            children: [
              isGroup
                  ? const V360GroupAvatar(size: 36)
                  : V360Avatar(name: display, size: 36),
              const SizedBox(width: V360Spacing.s2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      display,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (subtitle != null) Text(
                      subtitle,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          );
        }),
        actions: [
          // Calls go to one person, so a group has no call button (the web
          // disables it with "Open a 1:1 conversation to call").
          Obx(() {
            // ignore: unused_local_variable
            final _ = con.loadTitle.value;
            if (con.isGroup) return const SizedBox.shrink();
            return IconButton(
              icon:
                  const Icon(Icons.call_rounded, color: V360Colors.callAccept),
              tooltip: 'Call',
              onPressed: _peerNumber().isEmpty
                  ? null
                  : () => base.handleCall(_peerNumber(), context),
            );
          }),
          IconButton(
            icon: const Icon(Icons.info_outline_rounded),
            tooltip: 'Conversation info',
            onPressed: () => con.isGroup
                ? _showGroupMembers(context)
                : Get.toNamed(
                    Routes.CHAT_DETAIL_ROUTE,
                    // Pass both the peer number AND any participant.contact we
                    // already have from the threads list. The (i) controller would
                    // otherwise only know about contacts in the local cache, and
                    // the cache is limited to the contact pages the user has
                    // scrolled through.
                    arguments: {
                      'phone': _peerNumber(),
                      'participantContact': _participantContact(),
                    },
                  ),
          ),
        ],
      ),
      body: Column(
        children: [
          Obx(() => V360RefreshLine(active: con.refreshing.value)),
          Expanded(
            child: Obx(() {
              final messages = con.messages?.result?.messages ?? [];
              if (con.isLoading.value && messages.isEmpty) {
                return ListView(
                    padding: const EdgeInsets.all(16),
                    reverse: true,
                    children: [
                      for (var i = 0; i < 6; i++)
                        Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Align(
                                alignment: i.isEven
                                    ? Alignment.centerLeft
                                    : Alignment.centerRight,
                                child: V360Skeleton.box(
                                    width: i.isEven ? 176 : 128,
                                    height: i % 3 == 0 ? 60 : 44))),
                    ]);
              }
              if (con.loadFailed.value && messages.isEmpty) {
                return V360EmptyState(
                    icon: Icons.cloud_off_outlined,
                    title: 'Could not load messages',
                    action: TextButton(
                        onPressed: con.fetchChat,
                        child: const Text('Try again')));
              }
              if (messages.isEmpty && con.hasOlderMessages) {
                return Center(child: TextButton(onPressed: () => con.loadOlderMessages(retry: true),
                    child: const Text('Load older messages')));
              }
              if (messages.isEmpty) {
                // Only show the "new conversation" empty state when we're
                // not in the middle of a fetch AND there's truly nothing.
                final compose = con.isCompose;
                return V360EmptyState(
                  icon: compose
                      ? Icons.edit_square
                      : Icons.chat_bubble_outline_rounded,
                  title: compose ? 'New conversation' : 'No messages yet',
                  message: compose
                      ? 'Type your first message below to start chatting.'
                      : 'Start the conversation below.',
                );
              }
              final loadingOlder = con.loadingOlder.value;
              final members = con.members;
              final isGroup = isGroupThread(members);
              final ownNumber = con.messages?.result?.participants
                  ?.firstWhere((p) => p.isSelf == true,
                      orElse: () => Participants())
                  .number;
              final peer = _peerDisplay();
              return Padding(
                  padding:
                      const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: V360LiveList(
                    ids: [
                      for (final m in messages)
                        (m.itemType ?? 'sms', m.pk ?? m.messageProviderId ?? m),
                      if (con.hasOlderMessages) 'older-page'
                    ],
                    controller: _scroll,
                    reverse: true,
                    padding: EdgeInsets.zero,
                    itemBuilder: (_, i) {
                      if (i == messages.length) {
                        return TextButton(onPressed: loadingOlder ? null :
                            () => con.loadOlderMessages(retry: true),
                            child: Text(loadingOlder ? 'Loading…' : 'Load older messages'));
                      }
                      final m = messages[i];
                      final next =
                          i + 1 < messages.length ? messages[i + 1] : null;
                      final isMe = m.messageParticipant == con.myNumber ||
                          (m.messageParticipant != null &&
                              m.messageParticipant == ownNumber);
                      final showTimestamp =
                          next == null || _shouldShowTimestamp(m, next);
                      if (m.isCall) {
                        return _CallTimelineEntry(
                          message: m,
                          isMe: isMe,
                          showTimestamp: showTimestamp,
                          peerDisplay: peer,
                        );
                      }
                      return _MessageBubble(
                        message: m,
                        isMe: isMe,
                        showTimestamp: showTimestamp,
                        // Group threads: say who sent each inbound text.
                        senderLabel: isGroup && !isMe
                            ? senderName(members, m.messageParticipant)
                            : null,
                      );
                    },
                  ));
            }),
          ),
          _Composer(controller: con),
        ],
      ),
    );
  }

  /// Member list for a group thread, the mobile version of the web
  /// ChatPanel "Group Conversation" view.
  void _showGroupMembers(BuildContext context) {
    final others = otherMembers(con.members);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    V360Spacing.s4, 0, V360Spacing.s4, V360Spacing.s2),
                child: Text(
                  'Group conversation · ${others.length} people, plus you',
                  style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              for (final m in others)
                ListTile(
                  leading: V360Avatar(name: memberName(m), size: 36),
                  title: Text(memberName(m)),
                  subtitle: Text(m.fullName != null
                      ? formatPhoneNumber(m.number)
                      : 'Not a saved contact'),
                  trailing: m.dndSms
                      ? Text(
                          'Opted out',
                          style: tt.labelSmall?.copyWith(color: cs.error),
                        )
                      : null,
                ),
            ],
          ),
        );
      },
    );
  }

  bool _shouldShowTimestamp(Messages a, Messages b) {
    final at = DateTime.tryParse(a.messageTimestamp ?? '');
    final bt = DateTime.tryParse(b.messageTimestamp ?? '');
    if (at == null || bt == null) return false;
    return at.difference(bt).inMinutes.abs() > 30;
  }
}

/// Photo, video, voice memo or file, each with its own look.
class _ChatMediaView extends StatelessWidget {
  const _ChatMediaView({required this.media});
  final String media;

  @override
  Widget build(BuildContext context) {
    final kind = chatMediaKind(media);
    if (kind == ChatMediaKind.photo) return _ChatPhotoView(media: media);
    if (kind == ChatMediaKind.file) {
      return _row(context, Icons.insert_drive_file_outlined, chatFileLabel(media), 'Open it in the web dashboard');
    }
    final source = ChatPhoto.resolve(media,
        SharedPreferencesMethod.getString(StorageKeys.API_ID),
        SharedPreferencesMethod.getString(StorageKeys.REFRESH_TOKEN));
    final audio = kind == ChatMediaKind.audio;
    if (source == null) {
      return _row(context, Icons.error_outline, audio ? 'Voice message unavailable' : 'Video unavailable', null);
    }
    void play() => Navigator.of(context).push(MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ChatPlayerScreen(media: source, isAudio: audio)));
    if (audio) {
      return InkWell(onTap: play,
          child: _row(context, Icons.play_circle_fill_rounded, 'Voice message', 'Tap to play'));
    }
    return AspectRatio(
      aspectRatio: 4 / 3,
      child: Semantics(
        button: true,
        label: 'Play video',
        child: InkWell(
          onTap: play,
          child: Stack(fit: StackFit.expand, children: [
            const ColoredBox(color: Colors.black),
            if (source.preview != source.original)
              Image.network(source.preview.toString(), headers: source.headers,
                  cacheWidth: 512, fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink()),
            const Center(child: DecoratedBox(
              decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
              child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 56))),
          ]),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, IconData icon, String title, String? subtitle) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36),
          const SizedBox(width: V360Spacing.s2),
          Flexible(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: Theme.of(context).textTheme.bodyLarge),
            if (subtitle != null) Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
          ])),
        ],
      );
}

class _ChatPhotoView extends StatelessWidget {
  const _ChatPhotoView({required this.media});
  final String media;

  @override
  Widget build(BuildContext context) {
    final photo = ChatPhoto.resolve(media,
        SharedPreferencesMethod.getString(StorageKeys.API_ID),
        SharedPreferencesMethod.getString(StorageKeys.REFRESH_TOKEN));
    return AspectRatio(aspectRatio: 4 / 3, child: photo == null
        ? const Center(child: Text('Photo unavailable'))
        : InkWell(
            onTap: () => showDialog<void>(context: context, builder: (context) =>
              Dialog.fullscreen(child: Scaffold(
                appBar: AppBar(title: const Text('Photo'), leading: CloseButton(
                    onPressed: () => Navigator.pop(context))),
                body: Center(child: InteractiveViewer(maxScale: 5,
                  child: Image.network(photo.original.toString(), headers: photo.headers,
                    fit: BoxFit.contain, errorBuilder: (_, __, ___) =>
                      const Text('Original photo unavailable')))),
              ))),
            child: Image.network(photo.preview.toString(), headers: photo.headers,
              semanticLabel: 'View full-size photo', cacheWidth: 512, fit: BoxFit.contain,
              frameBuilder: (_, child, frame, loaded) => loaded || frame != null
                  ? child : V360Skeleton.box(radius: 0),
              errorBuilder: (_, __, ___) => const Center(child: Text('Preview unavailable · Open original'))),
          ));
  }
}

class _MessageBubble extends StatelessWidget {
  final Messages message;
  final bool isMe;
  final bool showTimestamp;

  /// Sender name above an inbound bubble in a group thread, else null.
  final String? senderLabel;

  const _MessageBubble({
    required this.message,
    required this.isMe,
    required this.showTimestamp,
    this.senderLabel,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(V360Radius.xl),
      topRight: const Radius.circular(V360Radius.xl),
      bottomLeft: Radius.circular(isMe ? V360Radius.xl : 4),
      bottomRight: Radius.circular(isMe ? 4 : V360Radius.xl),
    );
    final bg = isMe ? cs.primary : cs.surfaceContainer;
    final fg = isMe ? cs.onPrimary : cs.onSurface;
    final body = (message.messageBody ?? '').trim();
    final hasMedia = message.messageMmsMedia != null &&
        message.messageMmsMedia.toString().isNotEmpty &&
        message.messageMmsMedia.toString() != 'null';

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (showTimestamp)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: V360Spacing.s3),
              child: Center(
                child: Text(
                  _formatTimestamp(message.messageTimestamp),
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          if (senderLabel != null && senderLabel!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 2),
              child: Text(
                senderLabel!,
                style: tt.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.78,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(color: bg, borderRadius: radius),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: V360Spacing.s4,
                  vertical: V360Spacing.s3,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hasMedia)
                      Padding(
                        padding: EdgeInsets.only(
                            bottom: body.isEmpty ? 0 : V360Spacing.s2),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(V360Radius.lg),
                          child: _ChatMediaView(media: message.messageMmsMedia.toString()),
                        ),
                      ),
                    if (body.isNotEmpty)
                      Text(
                        body,
                        style: tt.bodyLarge?.copyWith(color: fg),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (!showTimestamp || message.itemType == 'whatsapp' || (isMe && message.isDelivered == true))
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (message.itemType == 'whatsapp') const Padding(padding: EdgeInsets.only(right: 3), child: WhatsAppIcon(size: 13)),
                Text(
                [
                  if (message.itemType == 'whatsapp') 'WhatsApp',
                  if (!showTimestamp) _formatTimestamp(message.messageTimestamp),
                  if (isMe && message.itemType == 'whatsapp') (message.messageStatus ?? 'sent')
                  else if (isMe && message.isDelivered == true) 'Delivered',
                ].where((part) => part.isNotEmpty).join(' · '),
                style: tt.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontSize: 10,
                ),
              )]),
            ),
        ],
      ),
    );
  }

  String _formatTimestamp(String? iso) {
    final t = DateTime.tryParse(iso ?? '')?.toLocal();
    if (t == null) return '';
    final hh = t.hour > 12 ? t.hour - 12 : (t.hour == 0 ? 12 : t.hour);
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.hour >= 12 ? 'PM' : 'AM';
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '$hh:$mm $ampm';
    }
    return '${t.month}/${t.day} · $hh:$mm $ampm';
  }
}

class _Composer extends StatelessWidget {
  final ChatController controller;
  const _Composer({required this.controller});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(top: BorderSide(color: cs.outlineVariant)),
        ),
        padding: const EdgeInsets.fromLTRB(
          V360Spacing.s3,
          V360Spacing.s2,
          V360Spacing.s3,
          V360Spacing.s2,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _FromNumberRow(controller: controller),
            const SizedBox(height: V360Spacing.s2),
            Obx(() {
              final line = controller.myNumber;
              final peers = controller.recipientNumbers;
              if (line.isEmpty || peers.length != 1 || controller.isGroup) {
                return _ComposerInput(controller: controller, hint: 'Text message',
                  onPhoto: () => controller.sendMessage(isImage: true), onSend: controller.sendMessage);
              }
              return _LineComposer(key: ValueKey((line, peers.single)), con:controller, line:line, peer:peers.single);
            }),
          ],
        ),
      ),
    );
  }
}

class _ComposerInput extends StatelessWidget {
  const _ComposerInput({required this.controller, required this.hint, required this.onPhoto, required this.onSend});
  final ChatController controller;
  final String hint;
  final VoidCallback onPhoto, onSend;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  icon: Icon(Icons.image_outlined, color: cs.onSurfaceVariant),
                  onPressed: onPhoto,
                  tooltip: 'Attach photo or video',
                ),
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140),
                    child: TextField(
                      controller: controller.messageController,
                      minLines: 1,
                      maxLines: 6,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: hint,
                        filled: true,
                        fillColor: cs.surfaceContainer,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: V360Spacing.s4,
                          vertical: V360Spacing.s3,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(V360Radius.xxl),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(V360Radius.xxl),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(V360Radius.xxl),
                          borderSide: BorderSide(color: cs.primary, width: 1.5),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: V360Spacing.s2),
                ValueListenableBuilder(
                  valueListenable: controller.messageController,
                  builder: (_, value, __) => _SendButton(
                    onTap: value.text.trim().isEmpty
                        ? null
                        : onSend,
                  ),
                ),
              ],
            );
  }
}

class _FromNumberRow extends StatelessWidget {
  final ChatController controller;
  const _FromNumberRow({required this.controller});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final available = controller.availableFromNumbers;
      if (available.length <= 1) {
        // Single number — show a static "From" badge, no picker. Hidden
        // entirely if user only has one number AND we're in thread mode.
        if (controller.isCompose && available.isNotEmpty) {
          return _StaticFromBadge(number: available.first);
        }
        return const SizedBox.shrink();
      }
      return _FromPicker(
        current: controller.myNumber.isNotEmpty
            ? controller.myNumber
            : available.first,
        options: available,
        onChanged: controller.changeFromNumber,
      );
    });
  }
}

class _StaticFromBadge extends StatelessWidget {
  final String number;
  const _StaticFromBadge({required this.number});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: V360Spacing.s1, bottom: 2),
      child: Row(
        children: [
          Icon(Icons.outbox_outlined, size: 14, color: cs.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            'From $number',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: cs.onSurfaceVariant,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

class _FromPicker extends StatelessWidget {
  final String current;
  final List<String> options;
  final void Function(String) onChanged;
  const _FromPicker({
    required this.current,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: V360Spacing.s3,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(V360Radius.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.outbox_outlined, size: 16, color: cs.primary),
          const SizedBox(width: V360Spacing.s2),
          Text(
            'From',
            style: TextStyle(
              fontSize: 12,
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(width: V360Spacing.s2),
          Expanded(
            child: DropdownButton<String>(
              value: options.contains(current) ? current : options.first,
              isDense: true,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
              icon: Icon(
                Icons.unfold_more_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
              items: [
                for (final n in options)
                  DropdownMenuItem(value: n, child: Text(n)),
              ],
              onChanged: (v) {
                if (v != null) onChanged(v);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final VoidCallback? onTap;
  const _SendButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: 48,
      height: 48,
      child: Material(
        color: onTap == null ? cs.surfaceContainerHigh : cs.primary,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Icon(Icons.send_rounded,
              semanticLabel: 'Send message',
              color: onTap == null ? cs.onSurfaceVariant : cs.onPrimary,
              size: 20),
        ),
      ),
    );
  }
}

/// A call entry in the chat timeline — distinct visual treatment from SMS
/// bubbles. Shows direction/status, duration, an inline compact audio
/// player when a recording exists, and a "View transcript" pill that opens
/// the [TranscriptModal].
class _CallTimelineEntry extends StatelessWidget {
  final Messages message;
  final bool isMe;
  final bool showTimestamp;
  final String peerDisplay;

  const _CallTimelineEntry({
    required this.message,
    required this.isMe,
    required this.showTimestamp,
    required this.peerDisplay,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final missed = (message.callStatus ?? '').contains('missed');
    final answered = (message.callStatus ?? '').contains('answered');
    final inbound = (message.callDirection ?? 'inbound') != 'outbound';
    final aiCall = message.aiCall;

    final IconData icon;
    if (missed) {
      icon = Icons.call_missed_rounded;
    } else if (aiCall) {
      icon = Icons.smart_toy_rounded;
    } else if (inbound) {
      icon = Icons.call_received_rounded;
    } else {
      icon = Icons.call_made_rounded;
    }

    final Color iconColor = missed
        ? V360Colors.callMissed
        : aiCall
            ? V360Colors.primary500
            : (inbound ? V360Colors.success500 : V360Colors.primary500);

    final label = _buildLabel(missed, answered, inbound, aiCall);

    final hasRecording = message.hasRecording;
    final hasTranscript = message.hasTranscript;
    final recordingUrl =
        hasRecording ? CallMedia.recordingUrl(message.cdrPk) : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: V360Spacing.s2),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: V360Spacing.s3,
              vertical: V360Spacing.s3,
            ),
            decoration: BoxDecoration(
              color: cs.surfaceContainer,
              borderRadius: BorderRadius.circular(V360Radius.lg),
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: iconColor.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(icon, size: 16, color: iconColor),
                    ),
                    const SizedBox(width: V360Spacing.s2),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: tt.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color:
                                  missed ? V360Colors.callMissed : cs.onSurface,
                            ),
                          ),
                          if (message.callDuration != null &&
                              message.callDuration! > 0)
                            Text(
                              _formatDuration(message.callDuration!),
                              style: tt.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (showTimestamp)
                      Text(
                        _formatRelative(message.messageTimestamp),
                        style:
                            tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                      ),
                  ],
                ),
                if (hasRecording && recordingUrl != null) ...[
                  const SizedBox(height: V360Spacing.s3),
                  V360AudioPlayer.compact(
                    url: recordingUrl,
                    filename:
                        'call-${message.cdrPk ?? message.pk ?? "recording"}.wav',
                    durationSeconds: message.callDuration,
                  ),
                ],
                if (hasTranscript) ...[
                  const SizedBox(height: V360Spacing.s3),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _TranscriptPill(
                      onTap: () => _openTranscript(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _buildLabel(bool missed, bool answered, bool inbound, bool aiCall) {
    if (missed) return 'Missed call';
    if (aiCall) return 'Call handled by AI';
    if (answered) {
      return inbound ? 'Inbound call' : 'Outbound call';
    }
    return inbound ? 'Inbound call' : 'Outbound call';
  }

  String _formatDuration(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  String _formatRelative(String? iso) {
    if (iso == null) return '';
    final t = DateTime.tryParse(iso)?.toLocal();
    if (t == null) return '';
    final hh = t.hour > 12 ? t.hour - 12 : (t.hour == 0 ? 12 : t.hour);
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.hour >= 12 ? 'PM' : 'AM';
    return '$hh:$mm $ampm';
  }

  void _openTranscript(BuildContext context) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => TranscriptModal(
          recordingUrl: message.hasRecording
              ? CallMedia.recordingUrl(message.cdrPk)
              : null,
          transcription: message.callTranscription,
          callerLabel: peerDisplay,
          myLabel: 'You',
          durationSeconds: message.callDuration,
          filename: 'call-${message.cdrPk ?? message.pk ?? "recording"}.wav',
        ),
      ),
    );
  }
}

class _TranscriptPill extends StatelessWidget {
  final VoidCallback onTap;
  const _TranscriptPill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.primary.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(V360Radius.full),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: V360Spacing.s3,
            vertical: 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.text_snippet_outlined, size: 14, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                'View transcript',
                style: TextStyle(
                  color: cs.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
