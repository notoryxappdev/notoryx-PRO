import 'package:flutter/material.dart';

import '../app/radio_connection.dart';
import 'common.dart';

/// Terminal screen for running companion CLI commands on a MeshCore radio.
class CliScreen extends StatefulWidget {
  const CliScreen({super.key, required this.connection});

  final MeshCoreConnection connection;

  @override
  State<CliScreen> createState() => _CliScreenState();
}

class _CliScreenState extends State<CliScreen> {
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final _entries = <_CliEntry>[];
  var _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final cmd = _controller.text.trim();
    if (cmd.isEmpty || _busy) return;
    _controller.clear();
    setState(() {
      _entries.add(_CliEntry.command(cmd));
      _busy = true;
    });
    _scrollDown();
    try {
      final reply = await widget.connection.runCli(cmd);
      if (!mounted) return;
      setState(() => _entries.add(_CliEntry.response(reply)));
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _entries.add(_CliEntry.error(e.toString())));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    _scrollDown();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final monoStyle = theme.textTheme.bodyMedium?.copyWith(
      fontFamily: 'monospace',
      fontSize: 13,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(l.cliTitle),
        actions: [
          if (_entries.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: l.cliClear,
              onPressed: () => setState(() => _entries.clear()),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _entries.isEmpty
                ? EmptyState(l.cliEmpty, icon: Icons.terminal)
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: _entries.length,
                    itemBuilder: (context, i) {
                      final e = _entries[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: SelectableText(
                          e.kind == _EntryKind.command
                              ? '> ${e.text}'
                              : e.text,
                          style: monoStyle?.copyWith(
                            color: switch (e.kind) {
                              _EntryKind.command => theme.colorScheme.primary,
                              _EntryKind.error => theme.colorScheme.error,
                              _EntryKind.response => null,
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    enabled: !_busy,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: l.cliHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    style: monoStyle,
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                _busy
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : IconButton.filled(
                        icon: const Icon(Icons.send),
                        onPressed: _send,
                        tooltip: l.cliSend,
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _EntryKind { command, response, error }

class _CliEntry {
  const _CliEntry._(this.kind, this.text);
  factory _CliEntry.command(String t) => _CliEntry._(_EntryKind.command, t);
  factory _CliEntry.response(String t) => _CliEntry._(_EntryKind.response, t);
  factory _CliEntry.error(String t) => _CliEntry._(_EntryKind.error, t);
  final _EntryKind kind;
  final String text;
}
