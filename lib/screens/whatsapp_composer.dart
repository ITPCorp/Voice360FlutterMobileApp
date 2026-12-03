part of 'chat_screen.dart';

class _LineComposer extends StatefulWidget {
  const _LineComposer(
      {super.key, required this.con, required this.line, required this.peer});
  final ChatController con;
  final String line;
  final String peer;
  @override
  State<_LineComposer> createState() => _LineComposerState();
}

class _LineComposerState extends State<_LineComposer> {
  late Future<WhatsAppOptions> options;
  bool whatsapp = false;
  bool picking = false;
  Timer? expiry;
  @override
  void initState() {
    super.initState();
    options = load();
  }

  Future<WhatsAppOptions> load() async {
    final value =
        await widget.con.repo.whatsAppOptions(widget.line, widget.peer);
    if (mounted) {
      expiry?.cancel();
      final left = value.expires?.difference(DateTime.now());
      if (left != null && !left.isNegative && value.freeText) {
        expiry = Timer(left, () {
          if (mounted) setState(() {});
        });
      }
    }
    return value;
  }

  @override
  void dispose() {
    expiry?.cancel();
    super.dispose();
  }

  Future<void> send(bool photo, WhatsAppOptions opts) async {
    if (!opts.canWrite || picking || widget.con.isMessageLoading.value) return;
    String? path;
    if (photo) {
      picking = true;
      try {
        final file = await ImagePicker().pickImage(
            source: ImageSource.gallery,
            maxWidth: 4096,
            maxHeight: 4096,
            imageQuality: 85);
        if (file == null || !mounted) return;
        if (await file.length() > 5 * 1024 * 1024) {
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Choose a photo under 5 MB.')));
          return;
        }
        path = file.path;
      } finally {
        picking = false;
      }
    }
    if (!mounted || !whatsapp) return;
    final ok =
        await widget.con.sendWhatsApp(widget.line, widget.peer, photo: path);
    if (!ok && mounted)
      setState(() {
        options = load();
      });
  }

  Future<void> chooseTemplate(WhatsAppOptions opts) async {
    final con = widget.con;
    final members = con.members
        .where((p) => !p.isSelf && sameNumber(p.number, widget.peer));
    final member = members.firstOrNull;
    final fields = <String, dynamic>{
      'phone': widget.peer,
      'firstname': member?.firstname,
      'lastname': member?.lastname,
      ...?con.contact?.toJson()
    };
    final result = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) =>
            _WhatsAppTemplates(templates: opts.templates, fields: fields));
    if (result == null || !mounted || !whatsapp) return;
    final ok =
        await con.sendWhatsApp(widget.line, widget.peer, template: result);
    if (!ok && mounted)
      setState(() {
        options = load();
      });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<WhatsAppOptions>(
      future: options,
      builder: (context, snap) {
        final opts = snap.data;
        return Obx(() {
          final busy = widget.con.isMessageLoading.value;
          final ready =
              snap.connectionState == ConnectionState.done && !snap.hasError;
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (opts?.enabled == true || whatsapp)
                  Row(children: [
                    DropdownButton<bool>(
                        value: whatsapp,
                        items: const [
                          DropdownMenuItem(
                              value: false, child: Text('SMS / MMS')),
                          DropdownMenuItem(
                              value: true,
                              child: Row(children: [
                                WhatsAppIcon(size: 16),
                                SizedBox(width: 6),
                                Text('WhatsApp')
                              ]))
                        ],
                        onChanged: busy
                            ? null
                            : (v) => setState(() {
                                  whatsapp = v == true;
                                })),
                    const Spacer(),
                    if (whatsapp && ready && opts?.templatesAllowed == true)
                      TextButton.icon(
                          icon: const Icon(Icons.description_outlined),
                          label: const Text('Templates'),
                          onPressed: busy || opts!.templates.isEmpty
                              ? null
                              : () => chooseTemplate(opts)),
                  ]),
                if (snap.hasError)
                  TextButton(
                      onPressed: () => setState(() {
                            options = load();
                          }),
                      child: const Text('Retry WhatsApp options')),
                if (whatsapp && opts != null && opts.reason.isNotEmpty)
                  Text(opts.reason,
                      style: Theme.of(context).textTheme.bodySmall),
                if (whatsapp &&
                    ready &&
                    opts != null &&
                    !opts.canWrite &&
                    opts.reason.isEmpty)
                  const Text(
                      'An approved template is required to start this conversation.'),
                if (whatsapp &&
                    ready &&
                    opts?.templatesAllowed == true &&
                    opts!.templates.isEmpty)
                  const Text('No approved templates for this number.'),
                if (!whatsapp || (ready && opts?.canWrite == true))
                  _ComposerInput(
                      controller: widget.con,
                      hint: whatsapp ? 'WhatsApp message' : 'Text message',
                      onPhoto: whatsapp
                          ? () => send(true, opts!)
                          : () => widget.con.sendMessage(isImage: true),
                      onSend: whatsapp
                          ? () => send(false, opts!)
                          : widget.con.sendMessage),
              ]);
        });
      });
}

class _WhatsAppTemplates extends StatefulWidget {
  const _WhatsAppTemplates({required this.templates, required this.fields});
  final List<WhatsAppTemplate> templates;
  final Map fields;
  @override
  State<_WhatsAppTemplates> createState() => _WhatsAppTemplatesState();
}

class _WhatsAppTemplatesState extends State<_WhatsAppTemplates> {
  WhatsAppTemplate? selected;
  Map<String, String> values = {};
  @override
  Widget build(BuildContext context) {
    final t = selected;
    return Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('WhatsApp templates',
                      style: Theme.of(context).textTheme.titleLarge),
                  if (t == null)
                    for (final row in widget.templates)
                      ListTile(
                          title: Text(row.name),
                          subtitle: Text('${row.language} · ${row.body}',
                              maxLines: 2),
                          onTap: () => setState(() {
                                selected = row;
                                values = {
                                  for (final k in row.variables)
                                    k: row.initialValue(k, widget.fields)
                                };
                              })),
                  if (t != null) ...[
                    TextButton(
                        onPressed: () => setState(() => selected = null),
                        child: Text('${t.name} · ${t.language} · Change')),
                    for (final k in t.variables)
                      TextFormField(
                          key: ValueKey(k),
                          initialValue: values[k],
                          decoration: InputDecoration(labelText: k),
                          onChanged: (v) => setState(() => values[k] = v)),
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(t.render(values))),
                    FilledButton(
                        onPressed: t.variables
                                .every((k) => values[k]!.trim().isNotEmpty)
                            ? () => Navigator.pop(context, t.form(values))
                            : null,
                        child: const Text('Send WhatsApp template')),
                  ],
                ])));
  }
}
