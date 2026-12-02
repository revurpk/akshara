// The parameters of the AI chat's model: temperature, context size, thinking
// and so on. They are kept in AssistSettings and sent with every message.

import 'package:material_ui/material_ui.dart';

import '../core/native.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';

/// Shown as long as a cloud model is chosen.
String cloudWarning() => t('Cloud model: your messages and files are sent over the internet.');

String ocrCloudWarning() => t('Cloud model for scanned pages: pictures of them are sent over the internet.');

Future<void> showModelParameters(BuildContext context) => showDialog<void>(context: context, builder: (_) => const _ModelParametersDialog());

class _ModelParametersDialog extends StatefulWidget {
  const _ModelParametersDialog();

  @override
  State<_ModelParametersDialog> createState() => _ModelParametersDialogState();
}

class _ModelParametersDialogState extends State<_ModelParametersDialog> {
  final s = AssistSettings.instance;
  late final Map<String, TextEditingController> _fields;
  String? _think;
  Map<String, dynamic>? _info;

  @override
  void initState() {
    super.initState();
    final options = s.aiOptions;
    _fields = {for (final key in aiParameters.keys) key: TextEditingController(text: '${options[key] ?? ''}')};
    _think = options['think'] as String?;
    _load();
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Asks what the model supports; the dialog also works without.
  Future<void> _load() async {
    final model = s.aiModel;
    if (model == null || !s.aiEnabled) return;
    try {
      final info = await coreAsync({'op': 'ai.model_info', 'url': s.aiUrl, 'model': model}) as Map<String, dynamic>;
      if (mounted) setState(() => _info = info);
    } on CoreError {
      // Ollama is not running, for example.
    }
  }

  /// The value of a field, or null if it is empty or not a number.
  num? _value(String key) {
    final text = _fields[key]!.text.trim();
    return aiParameters[key]!.whole ? int.tryParse(text) : double.tryParse(text.replaceAll(',', '.'));
  }

  String? _error(String key) {
    if (_fields[key]!.text.trim().isEmpty || isAiParameter(key, _value(key))) return null;
    final p = aiParameters[key]!;
    final range = {'min': p.min, 'max': p.max};
    return p.whole ? t('Enter a whole number from {min} to {max}.', range) : t('Enter a number from {min} to {max}.', range);
  }

  void _save() {
    s.aiOptions = {
      for (final key in _fields.keys) key: ?_value(key),
      'think': ?_think,
    };
    Navigator.pop(context);
  }

  Widget _field(String key, String label, [String? help]) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          key: ValueKey(key),
          controller: _fields[key],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: label,
            hintText: t('Default'),
            floatingLabelBehavior: FloatingLabelBehavior.always,
            helperText: help,
            helperMaxLines: 4,
            errorText: _error(key),
            errorMaxLines: 2,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final most = _info?['context_length'] as int?;
    final labels = {
      null: t('Default'),
      'off': t('Off'),
      'on': t('On'),
      'low': t('Low'),
      'medium': t('Medium'),
      'high': t('High'),
      'max': t('Maximum'),
    };
    return AlertDialog(
      title: Text(t('Model parameters')),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(t('These apply to all chats. Leave a field empty to use the default of the model.'), style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(t('Thinking')),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButton<String?>(
                      isExpanded: true,
                      value: _think,
                      items: [for (final e in labels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                      onChanged: (v) => setState(() => _think = v),
                    ),
                  ),
                ],
              ),
              Text(
                _info?['thinking'] == false
                    ? t('This model cannot think, so this is not used.')
                    : t('Levels such as low and high only work with some models, for example gpt-oss.'),
                style: theme.textTheme.bodySmall,
              ),
              _field('temperature', t('Temperature'), t('Lower is more predictable, higher is more creative.')),
              _field(
                'num_ctx',
                t('Context size (tokens)'),
                [
                  t('How much of the chat and its files the model can take in. More needs more memory.'),
                  if (most != null) t('This model supports up to {n}.', {'n': most}),
                ].join(' '),
              ),
              _field('num_predict', t('Longest answer (tokens)')),
              _field('top_p', t('Top P')),
              _field('top_k', t('Top K')),
              _field('repeat_penalty', t('Repeat penalty')),
              _field('seed', t('Seed'), t('With the same seed, the same message gets the same answer.')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            for (final c in _fields.values) {
              c.clear();
            }
            _think = null;
          }),
          child: Text(t('Use defaults')),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Cancel'))),
        FilledButton(onPressed: _fields.keys.every((k) => _error(k) == null) ? _save : null, child: Text(t('Save'))),
      ],
    );
  }
}
