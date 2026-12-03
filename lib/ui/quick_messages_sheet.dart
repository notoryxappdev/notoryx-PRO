import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'common.dart';

const _filename = 'quick_messages.json';

const _defaultMessages = [
  'OK',
  'On my way',
  'At camp',
  'Running late',
  'Need help',
  'Copy that',
];

Future<File> _file() async {
  final dir = await getApplicationDocumentsDirectory();
  return File('${dir.path}/$_filename');
}

Future<List<String>?> _loadSaved() async {
  try {
    final f = await _file();
    if (!await f.exists()) return null;
    final data = jsonDecode(await f.readAsString());
    if (data is! List) return null;
    return [for (final m in data) if (m is String && m.trim().isNotEmpty) m];
  } catch (_) {
    return null;
  }
}

Future<void> _savePersisted(List<String>? messages) async {
  final f = await _file();
  if (messages == null) {
    if (await f.exists()) await f.delete();
  } else {
    await f.writeAsString(jsonEncode(messages));
  }
}

Future<String?> showQuickMessagesSheet(BuildContext context) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _QuickMessagesSheet(),
    );

class _QuickMessagesSheet extends StatefulWidget {
  const _QuickMessagesSheet();
  @override
  State<_QuickMessagesSheet> createState() => _QuickMessagesSheetState();
}

class _QuickMessagesSheetState extends State<_QuickMessagesSheet> {
  List<String>? _saved;
  bool _loaded = false;
  bool _editing = false;
  final _addController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadSaved().then((s) {
      if (mounted) setState(() { _saved = s; _loaded = true; });
    });
  }

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  List<String> get _messages => _saved ?? _defaultMessages;

  Future<void> _update(List<String>? messages) async {
    await _savePersisted(messages);
    if (mounted) setState(() => _saved = messages);
  }

  Future<void> _addMessage() async {
    final text = _addController.text.trim();
    if (text.isEmpty) return;
    await _update([..._messages, text]);
    _addController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (!_loaded) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator.adaptive()),
        ),
      );
    }
    final msgs = _messages;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(l.quickTitle,
                      style: Theme.of(context).textTheme.titleMedium),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _editing = !_editing),
                    child: Text(_editing ? l.quickDone : l.quickEdit),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (msgs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(l.quickEmpty,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  for (final (i, m) in msgs.indexed)
                    ListTile(
                      leading: const Icon(Icons.bolt_outlined),
                      title: Text(m),
                      onTap: _editing ? null : () => Navigator.pop(context, m),
                      trailing: _editing
                          ? IconButton(
                              tooltip: l.quickRemove,
                              icon: const Icon(Icons.remove_circle_outline),
                              onPressed: () {
                                final next = [...msgs]..removeAt(i);
                                _update(next.isEmpty ? null : next);
                              },
                            )
                          : null,
                    ),
                  if (_editing) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _addController,
                              decoration: InputDecoration(
                                hintText: l.quickAddHint,
                                isDense: true,
                                counterText: '',
                              ),
                              maxLength: 200,
                              onSubmitted: (_) => _addMessage(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: _addMessage,
                            child: Text(l.quickAdd),
                          ),
                        ],
                      ),
                    ),
                    if (_saved != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () => _update(null),
                          child: Text(l.quickReset),
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
