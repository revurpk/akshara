// Exports chats as training data for fine-tuning a model elsewhere (for
// example with Unsloth), with a Modelfile that loads the resulting LoRA
// adapter into Ollama. Akshara never trains models itself: that needs a
// GPU, the model's original weights and large downloads.
//
// The JSONL file has one conversation per line, in the "messages" format
// most fine-tuning tools read: {"messages": [{"role": "user", "content":
// ...}, {"role": "assistant", "content": ...}, ...]}. Only what the user
// wrote and the answers they got are written: no thinking, no failed or
// cut-off answers, no asides, and nothing from the first message with an
// attached file on, since its answer depends on a file that is not in the
// data and that may have been written by someone else.

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'chat_store.dart';
import 'memory.dart';

/// The first line of every Modelfile written here.
const _modelfileHeader = '# Written by Akshara Office';

/// What [chat] gives as training data: the user's messages with the answers
/// to them, up to the first message with files.
List<Map<String, String>> trainingTurns(ChatSession chat) {
  final turns = <Map<String, String>>[];
  final messages = [for (final m in chat.messages) if (!m.aside) m];
  for (var i = 0; i + 1 < messages.length; i++) {
    final asked = messages[i];
    if (asked.role != 'user') continue;
    if (asked.files.isNotEmpty) break;
    final answer = messages[i + 1];
    if (answer.role != 'assistant' || answer.error != null || answer.cutOff || answer.text.trim().isEmpty || asked.text.trim().isEmpty) continue;
    turns
      ..add({'role': 'user', 'content': asked.text.trim()})
      ..add({'role': 'assistant', 'content': answer.text.trim()});
    i++;
  }
  return turns;
}

/// The JSONL text for [chats], and with [notes] one more conversation that
/// asks what the assistant remembers. Returns the text and how many
/// conversations it has.
({String text, int examples}) trainingData(List<ChatSession> chats, {List<String> notes = const []}) {
  final lines = <String>[
    for (final chat in chats)
      if (trainingTurns(chat) case final turns when turns.isNotEmpty) jsonEncode({'messages': turns}),
    if (notes.isNotEmpty)
      jsonEncode({
        'messages': [
          {'role': 'user', 'content': 'What do you remember about me?'},
          {'role': 'assistant', 'content': [for (final n in notes) '- $n'].join('\n')},
        ],
      }),
  ];
  return (text: lines.isEmpty ? '' : '${lines.join('\n')}\n', examples: lines.length);
}

/// A Modelfile that puts the adapter trained on [dataName] on top of [model]
/// (a placeholder for a cloud model, which cannot take an adapter).
String trainingModelfile(String dataName, String? model, {bool cloud = false}) {
  final base = model == null || model.isEmpty || cloud ? '<the model you fine-tuned>' : model;
  final mine = base.startsWith('<') ? 'my-model' : '${base.split(':').first}-mine';
  return '''
$_modelfileHeader for the training data in $dataName.
#
# Akshara does not train models. To use this data:
# 1. Fine-tune with LoRA in another program, such as Unsloth, starting from
#    the original (not quantized) weights of the same model as below.
# 2. Save the adapter as a GGUF file named adapter.gguf next to this file.
# 3. Run:  ollama create $mine -f "<path of this file>"
# 4. Choose $mine in Akshara: Voice and AI settings.
#
# Check the answers of the new model before relying on it: what it learned
# cannot be seen or deleted like the AI memory's notes.

FROM $base
ADAPTER ./adapter.gguf
''';
}

/// Where the Modelfile next to [data] goes: [data] with the extension
/// .Modelfile, or a numbered name if a file not written here is in the way.
File _modelfileFor(String data) {
  final dot = data.lastIndexOf('.');
  final stem = dot > data.lastIndexOf(RegExp(r'[\\/]')) ? data.substring(0, dot) : data;
  for (var n = 1;; n++) {
    final f = File(n == 1 ? '$stem.Modelfile' : '$stem-$n.Modelfile');
    try {
      if (!f.existsSync() || f.readAsStringSync().startsWith(_modelfileHeader)) return f;
    } on FileSystemException {
      // Not readable: not ours, try the next name.
    } on FormatException {
      // Not text: not ours.
    }
  }
}

/// Writes [jsonl] to [target] and the Modelfile for [model] next to it;
/// returns the Modelfile. Throws a FileSystemException.
File writeTrainingFiles(String target, String jsonl, String? model, {bool cloud = false}) {
  File(target).writeAsStringSync(jsonl, flush: true);
  final modelfile = _modelfileFor(target);
  modelfile.writeAsStringSync(trainingModelfile(baseName(target), model, cloud: cloud), flush: true);
  return modelfile;
}

/// Lets the user choose chats and writes them as training data.
Future<void> showTrainingExport(BuildContext context) => showDialog<void>(context: context, builder: (_) => const _TrainingExport());

class _TrainingExport extends StatefulWidget {
  const _TrainingExport();

  @override
  State<_TrainingExport> createState() => _TrainingExportState();
}

class _TrainingExportState extends State<_TrainingExport> {
  late final chats = [for (final c in ChatStore.instance.sessions) if (trainingTurns(c).isNotEmpty) c];
  late final Set<String> chosen = {for (final c in chats) c.id};
  late final notes = [for (final n in MemoryStore.instance.notes) n.text];
  bool withNotes = false;

  Future<void> _export() async {
    final target = await showSaveDialog(context, suggestedName: 'akshara-training.jsonl', formats: {'jsonl': t('Training data (JSON Lines)')});
    if (target == null || !mounted) return;
    final data = trainingData([for (final c in chats) if (chosen.contains(c.id)) c], notes: withNotes ? notes : const []);
    try {
      final s = AssistSettings.instance;
      writeTrainingFiles(target, data.text, s.aiModel, cloud: s.aiModelIsCloud);
    } on FileSystemException catch (e) {
      if (mounted) await showError(context, t('The file could not be written'), e.osError?.message ?? e.message);
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.pop(context);
    messenger?.showSnackBar(SnackBar(content: Text(t('Exported to {name}. Conversations: {n}.', {'name': baseName(target), 'n': data.examples}))));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(t('Export chats for fine-tuning')),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Writes the chats you choose to a JSONL file for fine-tuning a model with another program, such as Unsloth, and a Modelfile with the steps to load the result into Ollama. Akshara does not train models. Only your messages and the answers are written: no thinking, no failed answers, and nothing from a message with an attached file on. The file is not encrypted.'),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (chats.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Text(t('No chat has a complete answer to export.'), textAlign: TextAlign.center))
            else ...[
              Row(
                children: [
                  TextButton(onPressed: () => setState(() => chosen.addAll(chats.map((c) => c.id))), child: Text(t('Select all'))),
                  TextButton(onPressed: () => setState(chosen.clear), child: Text(t('Select none'))),
                ],
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final c in chats)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: chosen.contains(c.id),
                        title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(t('Messages: {n}', {'n': trainingTurns(c).length ~/ 2})),
                        onChanged: (on) => setState(() => on == true ? chosen.add(c.id) : chosen.remove(c.id)),
                      ),
                  ],
                ),
              ),
            ],
            if (notes.isNotEmpty)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: withNotes,
                title: Text(t('Also the notes the AI remembers')),
                onChanged: (on) => setState(() => withNotes = on == true),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Cancel'))),
        FilledButton(onPressed: chosen.isEmpty && !withNotes ? null : _export, child: Text(t('Export…'))),
      ],
    );
  }
}
