import 'dart:convert';

class WhatsAppOptions {
  final bool enabled;
  final bool freeText;
  final bool templatesAllowed;
  final DateTime? expires;
  final String reason;
  final List<WhatsAppTemplate> templates;
  WhatsAppOptions(Map data)
      : enabled = data['enabled'] == true,
        freeText = data['free_text_allowed'] == true,
        templatesAllowed = data['template_allowed'] == true,
        expires = _expiry(data['window']?['expires_at']),
        reason = [
          data['reason'],
          for (final w in data['warnings'] ?? []) w['message']
        ].whereType<String>().where((s) => s.isNotEmpty).join(' '),
        templates = [
          for (final row in data['templates'] ?? [])
            if (row is Map && row['status'] == 'APPROVED') WhatsAppTemplate(row)
        ];

  bool get canWrite =>
      freeText && (expires == null || DateTime.now().isBefore(expires!));

  static DateTime? _expiry(dynamic value) {
    final raw = value?.toString();
    if (raw == null) return null;
    final parsed = DateTime.tryParse(raw);
    return parsed == null || parsed.isUtc
        ? parsed
        : DateTime.tryParse('${raw}Z');
  }
}

class WhatsAppTemplate {
  final Map row;
  WhatsAppTemplate(this.row);
  String get name => row['name'].toString();
  String get language => row['language'].toString();
  String get body => row['body']?.toString() ?? '';
  static final placeholder = RegExp(r'\{\{\s*(\w+)\s*\}\}');
  List<String> get variables {
    final keys =
        placeholder.allMatches(body).map((m) => m[1]!).toSet().toList();
    if (keys.every((v) => int.tryParse(v) != null)) {
      keys.sort((a, b) => int.parse(a).compareTo(int.parse(b)));
    }
    return keys;
  }

  String initialValue(String key, Map fields) {
    final params = (row['params'] as List? ?? []).whereType<Map>();
    final field = params.where((p) => p['name'] == key).firstOrNull?['field'];
    for (final k in [field, key]) {
      final value = fields[k] ?? fields[k?.toString().replaceAll('_', '')];
      if (value != null && value.toString().trim().isNotEmpty)
        return value.toString().trim();
    }
    return '';
  }

  String render(Map<String, String> values) =>
      body.replaceAllMapped(placeholder, (m) => values[m[1]]?.trim() ?? m[0]!);

  Map<String, dynamic> form(Map<String, String> values) {
    final keys = variables;
    if (keys.any((k) => (values[k] ?? '').trim().isEmpty)) {
      throw ArgumentError('Fill in all template fields.');
    }
    return {
      'template_name': name,
      'template_language': language,
      'body': render(values),
      if (keys.isNotEmpty)
        'template_components': jsonEncode([
          {
            'type': 'body',
            'parameters': [
              for (final k in keys)
                {
                  'type': 'text',
                  'text': values[k]!.trim(),
                  if (int.tryParse(k) == null) 'parameter_name': k
                }
            ]
          }
        ])
    };
  }
}
