import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:itp_voice/repo/messages_repo.dart';
import 'package:itp_voice/routes.dart';
import 'package:itp_voice/widgets/whatsapp_icon.dart';

class ContactActivityScreen extends StatefulWidget {
  final int contactId;
  final String name;
  const ContactActivityScreen(
      {super.key, required this.contactId, required this.name});
  @override
  State<ContactActivityScreen> createState() => _ContactActivityState();
}

class _ContactActivityState extends State<ContactActivityScreen> {
  final rows = <Map>[];
  bool busy = false, failed = false, more = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final page =
          await MessagesRepo().contactActivity(widget.contactId, rows.length);
      if (!mounted) return;
      final batch = (page['result'] as List).whereType<Map>().toList();
      setState(() {
        rows.addAll(batch);
        more = batch.isNotEmpty && rows.length < (page['item_count'] as num);
      });
    } catch (_) {
      if (mounted)
        setState(() {
          failed = true;
        });
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text('${widget.name} · Activity')),
      body: ListView.separated(
          itemCount: rows.length + 1,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, i) {
            if (i < rows.length) return ContactActivityTile(row: rows[i]);
            if (busy)
              return const Center(
                  child: Padding(
                      padding: EdgeInsets.all(16),
                      child: CircularProgressIndicator()));
            if (failed)
              return TextButton(
                  onPressed: load,
                  child: const Text('Couldn’t load activity. Retry'));
            if (rows.isEmpty)
              return const Center(child: Text('No activity yet'));
            return more
                ? TextButton(
                    onPressed: load, child: const Text('Load older activity'))
                : const SizedBox.shrink();
          }));
}

class ContactActivityTile extends StatelessWidget {
  final Map row;
  const ContactActivityTile({super.key, required this.row});
  @override
  Widget build(BuildContext context) {
    final data =
        row['history_data'] is Map ? row['history_data'] as Map : const {};
    final message = data['message_content'] is Map
        ? data['message_content'] as Map
        : const {};
    final type = row['type'];
    final wa = type == 'whatsapp';
    final outgoing = data['direction'] == 'outbound';
    final stamp = row['created_at']?.toString();
    final time = stamp == null
        ? null
        : DateTime.tryParse(
                stamp.endsWith('Z') || RegExp(r'[+-]\d\d:\d\d$').hasMatch(stamp)
                    ? stamp
                    : '${stamp}Z')
            ?.toLocal();
    final thread = message['message_thread_id'];
    final details = [
      message['message_body'] ?? data['sms_body'],
      if (message['message_mms_media'] != null)
        'Attachment · ${message['mms_file_type'] ?? 'File'}',
      if (wa && outgoing) message['message_status'],
      message['message_error_description'],
      if (time != null) DateFormat.yMMMd().add_jm().format(time),
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join('\n');
    return ListTile(
        leading: wa
            ? const WhatsAppIcon()
            : Icon(type == 'calls'
                ? Icons.phone_outlined
                : type == 'sms'
                    ? Icons.sms_outlined
                    : Icons.history),
        title: Text(wa
            ? '${outgoing ? 'Outbound' : 'Inbound'} WhatsApp'
            : row['reason']?.toString() ?? type?.toString() ?? 'Activity'),
        subtitle: details.isEmpty ? null : Text(details),
        trailing: wa && thread != null ? const Icon(Icons.chevron_right) : null,
        onTap: wa && thread != null
            ? () => Get.toNamed(Routes.CHAT_SCREEN_ROUTE,
                arguments: [thread, data['line'], data['peer']])
            : null);
  }
}
