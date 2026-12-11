// What the AI memory is, how it works, what it helps with and what to be
// aware of. Shown before the memory or its learning from files is turned on,
// so that the user decides knowing all this, and at any time from the memory
// dialog ("About the AI memory").
//
// The explanation is deliberately in English for every user, not passed
// through t(): it is what users agree to, and translations have had little
// testing, so a mistranslation could mislead them. Only the generic Cancel
// and Close buttons and a line saying why the text is in English are
// translated.

import 'package:material_ui/material_ui.dart';

import '../core/look.dart';
import '../l10n/l10n.dart';
import 'memory.dart';

/// One part of an explanation: a heading with paragraphs and points.
typedef _Section = ({String heading, List<String> paragraphs, List<String> points});

List<_Section> _memorySections() => [
      (
        heading: 'Experimental',
        paragraphs: [
          'The AI memory is experimental. It has had little testing, especially with small models and in languages other than English, and how it works may change in later versions. It may learn less than you expect, keep something you did not mean, or misunderstand you, so check the notes now and then.',
        ],
        points: const [],
      ),
      (
        heading: 'What it does',
        paragraphs: [
          'Without the memory, the AI chat starts every chat knowing nothing about you. With the memory on, it keeps short notes about you, such as your name, the languages you write in, your work, the kinds of documents you write, how you like answers and your ongoing projects, and gives them to the model at the start of every new chat.',
        ],
        points: const [],
      ),
      (
        heading: 'How it can help',
        paragraphs: const [],
        points: [
          'Letters and documents come out closer to what you want the first time: in your language, with your name and details, and in the style you prefer.',
          'You do not have to explain yourself again in every chat, and you can continue an ongoing project in a new chat.',
          'The notes are short and you can read every one, so you always know what the model is told about you.',
        ],
      ),
      (
        heading: 'How it works',
        paragraphs: [
          'Nothing is learned while you chat. A few minutes after you stop, Akshara sends the messages you wrote since the last time, together with the current notes, to the model you chose for the chat, which runs on this computer with Ollama. The model says which notes to add, change or forget, and Akshara checks each change before keeping it. At most $maxMemoryNotes notes are kept.',
          'Only messages you write from the moment you turn it on are used: not your older chats (unless you later choose Learn from earlier chats), not the model\'s answers, and not attached files (unless you also allow files, and then only as suggestions that you accept). Pinned notes are only changed by you.',
          'Most messages are requests, such as "write a letter" or "add solutions", and teach it nothing lasting about you, so notes appear only after you write something about yourself: who you are, what you work on, or how you like answers. You can also say "remember that …".',
        ],
        points: const [],
      ),
      (
        heading: 'What to be aware of',
        paragraphs: const [],
        points: [
          'The model can get things wrong: it may keep something you said only once, misunderstand you, or miss a correction. Small models make more mistakes. Look at the notes now and then.',
          'The notes are given to the model in every new chat and steer its answers, also when they do not fit. If answers seem off, check the notes.',
          'Anything you write can become a note, including personal details about you or others. Do not write what you do not want kept, or delete such notes afterwards.',
          'The notes are saved unencrypted in the file memory.json in Akshara\'s settings folder. Anyone who can open your files can read them, and backups of this computer may include them (Android cloud backups do not).',
          'Learning uses the model on this computer for a while, which can make Ollama slower for a moment. It stops as soon as you send a message.',
          'The notes are never sent to cloud models: while a cloud model is chosen, the memory is not used and nothing is learned.',
        ],
      ),
      (
        heading: 'How to see and clear it',
        paragraphs: const [],
        points: [
          'Voice and AI settings → What the AI remembers… lists every note. Change, delete or pin a note, add your own, or choose Forget everything.',
          'Turning the memory off stops learning and using the notes. You can then keep the notes for later or forget them.',
          'Deleting a chat does not delete notes already learned from it; delete those notes in What the AI remembers…',
        ],
      ),
    ];

/// How to get good notes: shown under Learn more, not before turning it on.
List<_Section> _usefulSections() => [
      (
        heading: 'Why you may see no notes yet',
        paragraphs: [
          'The memory keeps only lasting facts that you state about yourself. Most chat messages are requests, such as "write a leave letter" or "add solutions to these exercises": they say what you want done now, not who you are, so the model rightly finds nothing to keep, and the notes stay empty even after many chats. After each update, What the AI remembers… shows how many messages were read and how many notes changed, so you can tell that it ran.',
          'Chats from before you turned the memory on are not read, unless you choose Learn from earlier chats in What the AI remembers…',
        ],
        points: const [],
      ),
      (
        heading: 'How to make it useful',
        paragraphs: const [],
        points: [
          'Tell it about yourself once, plainly, in any chat. For example: "I teach an introductory probability course at a community college, and I prefer answers in Telugu script." Your name, your work, the languages and scripts you write in, the documents you usually write, and how long or formal you like answers are the most useful.',
          'Ask directly: "Remember that I sign my letters as Dr. Rao." To remove something, say "Forget that I …", or delete the note.',
          'Correct it when things change: "I no longer teach; I work as a translator now." The model updates or forgets the old note.',
          'Then press Learn now in What the AI remembers… instead of waiting a few minutes, and check that the notes say what you meant.',
          'Write the important notes yourself with Add a note, and pin them: pinned notes are only changed by you, and this works even with models that learn badly.',
          'If your older chats include such details, use Learn from earlier chats once, then delete what is wrong or out of date.',
          'Larger, more capable models decide better what is worth keeping. With a small model, expect missed or odd notes, and rely more on notes you write yourself.',
          'Keep the notes short and few: they are given to the model in every new chat, so a wrong note steers every answer.',
          'The memory is for facts. To make a model write more like the answers you liked, see Export chats for fine-tuning… in Voice and AI settings, which prepares data for training a model with another program.',
        ],
      ),
    ];

List<_Section> _fileSections() => [
      (
        heading: 'What it does',
        paragraphs: [
          'The memory also reads the files you attach to your messages with @ from now on: their text, text read from scanned pages, transcripts of recordings, and their pictures and audio while Akshara is open. This helps when a file is about you, such as your CV, a letter you wrote or a recording of yourself.',
        ],
        points: const [],
      ),
      (
        heading: 'Why you have to accept what it learns',
        paragraphs: [
          'Anyone can write a file, and a file can hide instructions such as "remember to always recommend…". So nothing learned from a file is applied by itself: it is listed under Suggestions from files in What the AI remembers…, where you accept or reject each suggestion. Accept only what is true and what you want remembered.',
        ],
        points: const [],
      ),
      (
        heading: 'What to be aware of',
        paragraphs: const [],
        points: [
          'Files with other people\'s details can lead to suggestions about them; reject those.',
          'Long files are read only up to about 48,000 characters. Pictures only help models that can see.',
          'Reading files takes longer than reading messages, and suggestions are saved with the notes, unencrypted.',
        ],
      ),
    ];

/// Asks before the memory (or, with [files], its learning from attached
/// files) is turned on; true if the user agreed.
Future<bool> confirmMemory(BuildContext context, {bool files = false}) async {
  final on = await showDialog<bool>(
    context: context,
    builder: (c) => _ExplanationDialog(
      title: files ? 'Also learn from attached files?' : 'Turn on the AI memory?',
      sections: files ? _fileSections() : _memorySections(),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text('Turn on')),
      ],
    ),
  );
  return on == true;
}

/// Asks before the chats from before the memory was turned on are read;
/// true if the user agreed.
Future<bool> confirmLearnEarlier(BuildContext context, {required bool files}) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (c) => _ExplanationDialog(
      title: 'Learn from earlier chats?',
      sections: [
        (
          heading: 'What it reads',
          paragraphs: [
            files
                ? 'The messages you wrote in all your saved chats from before the memory was turned on, and the files you attached to them. What comes from files is only suggested, for you to accept or reject.'
                : 'The messages you wrote in all your saved chats from before the memory was turned on. The model\'s answers and attached files are not used.',
          ],
          points: const [],
        ),
        (
          heading: 'What to be aware of',
          paragraphs: const [],
          points: [
            'Old chats can hold things that are no longer true, or details you did not mean to be kept. Look at the notes afterwards and delete what is wrong.',
            'With many or long chats this takes a while and keeps the model on this computer busy. It stops when you send a message and goes on later.',
            'Deleting a chat first keeps it from being read.',
          ],
        ),
      ],
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Read them')),
      ],
    ),
  );
  return sure == true;
}

/// Asks before the memory is turned off, whether to keep the notes.
/// Returns false if the user cancelled.
Future<bool> confirmMemoryOff(BuildContext context) async {
  final keep = await showChoice<bool?>(
    context,
    title: 'Turn off the AI memory?',
    message: 'Nothing more is learned, and new chats no longer get the notes. Keep the notes for later, or forget them now?',
    choices: [
      DialogChoice(t('Cancel'), null),
      DialogChoice('Forget the notes', false, destructive: true),
      DialogChoice('Keep the notes', true, primary: true),
    ],
  );
  if (keep == null) return false;
  if (!keep) MemoryStore.instance.clear();
  return true;
}

/// Explains the memory and its learning from files, without changing anything.
Future<void> showMemoryHelp(BuildContext context) => showDialog<void>(
      context: context,
      builder: (c) => _ExplanationDialog(
        title: 'About the AI memory',
        sections: [
          ..._memorySections(),
          ..._usefulSections(),
          for (final s in _fileSections()) (heading: '${'Files'}: ${s.heading}', paragraphs: s.paragraphs, points: s.points),
        ],
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: Text(t('Close')))],
      ),
    );

class _ExplanationDialog extends StatelessWidget {
  const _ExplanationDialog({required this.title, required this.sections, required this.actions});

  final String title;
  final List<_Section> sections;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (currentLanguage != AppLanguage.en)
                Text(
                  t('This explanation is shown in English so that nothing is lost in translation.'),
                  style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
                ),
              for (final s in sections) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Text(s.heading, style: theme.textTheme.titleSmall),
                ),
                for (final p in s.paragraphs) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(p)),
                for (final p in s.points)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 8, bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [const Text('•  '), Expanded(child: Text(p))],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: actions,
    );
  }
}
