import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../app/app_controller.dart';
import '../app/radio_connection.dart';
import '../app/sentinel.dart';
import '../app/trusted_nodes.dart';
import '../mesh/diagnostics.dart';
import '../mesh/identity.dart';
import '../mesh/lookalike.dart';
import '../mesh/mecp.dart';
import '../mesh/model.dart';
import '../radio/radio.dart';
import '../store/mesh_store.dart';
import 'beacon_sheet.dart';
import 'sentinel_screen.dart';
import '../meshcore/codes.dart' show MeshCoreLimits;
import '../meshtastic/messages.dart' show meshtasticMaxPayload;
import 'common.dart';
import 'themes.dart';
import 'forward_sheet.dart';
import 'schedule_sheet.dart';
import 'export_sheet.dart';
import 'mecp_widgets.dart';
import 'message_path_card.dart';
import 'mute_menu.dart';
import 'report_sheet.dart';
import 'quick_messages_sheet.dart';
import 'sarneg/sarneg.dart';
import 'sarneg/sarneg_ui.dart';

/// One conversation: messages with how each arrived, and a composer.
class ConversationScreen extends StatefulWidget {
  const ConversationScreen({
    super.key,
    required this.app,
    required this.conversation,
    required this.title,
    this.draft,
  });

  final AppController app;
  final Conversation conversation;
  final String title;

  /// Text to start the message box with.
  final String? draft;

  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> {
  late final Stream<List<StoredMessage>> _messages = app.store.watchMessages(
    conversation,
  );
  late final Stream<List<Node>> _nodes = app.store.watchAllNodes();
  late final Stream<TrustState> _trust = TrustedNodes.watch(app.store);
  late final Stream<Map<NodeKey, Verification>> _verifications = app.store
      .watchVerifications();

  AppController get app => widget.app;
  Conversation get conversation => widget.conversation;
  String get title => widget.title;

  StreamSubscription<List<StoredMessage>>? _readSub;
  int _readUpTo = -1;

  @override
  void initState() {
    super.initState();
    app.alerts?.open = conversation;
    unawaited(app.alerts?.clear(conversation));
    // Whatever arrives while the conversation is open counts as read.
    _readSub = app.store.watchMessages(conversation, limit: 1).listen((m) {
      final last = m.isEmpty ? 0 : m.last.id;
      if (last > _readUpTo) {
        _readUpTo = last;
        unawaited(app.store.markRead(conversation));
      }
    });
  }

  @override
  void dispose() {
    unawaited(_readSub?.cancel());
    if (app.alerts?.open == conversation) app.alerts?.open = null;
    super.dispose();
  }

  Future<void> _details(Message m) async {
    var hints = const <DeliveryHint>[];
    final c = conversation;
    if (m.outgoing && c is DirectConversation) {
      final recipient = await app.store.node(c.radioId, c.node);
      hints = diagnoseDelivery(m, recipient);
    }
    if (!mounted) return;
    await MessagePathCard.show(context, m, hints: hints);
  }

  Future<bool> _confirmDelete(String question) async {
    final l = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(question),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.radiosCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.deleteAction),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _deleteMessage(int id) async {
    if (await _confirmDelete(context.l10n.messageDeleteConfirm)) {
      await app.store.deleteMessage(id);
    }
  }

  Future<void> _messageActions(StoredMessage stored) async {
    final l = context.l10n;
    final m = stored.message;
    final canReport =
        !m.outgoing &&
        (m.from != null || (m.senderName ?? '').trim().isNotEmpty);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.forward),
              title: Text(l.forwardTitle),
              onTap: () => Navigator.pop(context, 'forward'),
            ),
            if (canReport)
              ListTile(
                key: const Key('message-sentinel-report'),
                leading: const Icon(Icons.flag_outlined),
                title: Text(l.sntReport),
                onTap: () => Navigator.pop(context, 'report'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(l.messageDeleteAction),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'report') {
      final from = m.from;
      final name = (m.senderName ?? '').trim();
      await showSentinelReportSheet(
        context,
        sentinel: app.sentinel,
        network: conversation.radioId.protocol,
        nodeId: from != null ? sentinelNodeId(from) : sentinelNameId(name),
        nodeName: name.isNotEmpty ? name : (from?.native ?? ''),
        messageExcerpt: m.text,
      );
      return;
    }
    if (choice == 'forward') {
      await showForwardSheet(
        context,
        app: app,
        message: stored.message,
        from: conversation,
      );
    } else {
      await _deleteMessage(stored.id);
    }
  }

  Future<void> _deleteConversation() async {
    final question = context.l10n.conversationDeleteConfirm(widget.title);
    if (!await _confirmDelete(question)) return;
    await app.store.deleteConversation(conversation);
    if (mounted) Navigator.of(context).pop();
  }

  /// The connected radio for this conversation, if any.
  RadioConnection? _ready() {
    final c = app.connectionForRadio(conversation.radioId);
    final ready =
        c != null &&
        c.radio?.id == conversation.radioId &&
        c.status.phase == SupervisorPhase.connected;
    return ready ? c : null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Flexible(child: Text(title, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            ProtocolBadge(conversation.radioId.protocol),
          ],
        ),
        actions: [
          MuteButton(store: app.store, conversation: conversation),
          PopupMenuButton<VoidCallback>(
            key: const Key('conversation-menu'),
            onSelected: (run) => run(),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: () => unawaited(
                  showExportSheet(
                    this.context,
                    store: app.store,
                    only: conversation,
                  ),
                ),
                child: Text(context.l10n.exportTitle),
              ),
              if (_ready() case final radio? when app.beacon.value == null)
                PopupMenuItem(
                  key: const Key('beacon-menu'),
                  value: () => unawaited(
                    showBeaconSheet(
                      this.context,
                      app: app,
                      connection: radio,
                      conversation: conversation,
                    ),
                  ),
                  child: Text(context.l10n.beaconTitle),
                ),
              PopupMenuItem(
                key: const Key('schedule-menu'),
                value: () => unawaited(
                  showScheduleSheet(
                    this.context,
                    scheduler: app.scheduler,
                    conversation: conversation,
                    maxBytes:
                        _ready()?.maxTextBytesFor(conversation) ??
                        (conversation.radioId.protocol == RadioProtocol.meshcore
                            ? MeshCoreLimits.maxTextBytes
                            : meshtasticMaxPayload),
                  ),
                ),
                child: Text(context.l10n.scheduleTitle),
              ),
              PopupMenuItem(
                value: () => unawaited(_deleteConversation()),
                child: Text(context.l10n.conversationDelete),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          BeaconBanner(app: app),
          Expanded(
            child: StreamBuilder<List<StoredMessage>>(
              stream: _messages,
              builder: (context, snap) {
                final messages = snap.data ?? const <StoredMessage>[];
                if (messages.isEmpty) {
                  return EmptyState(
                    context.l10n.conversationEmpty,
                    icon: Icons.chat_bubble_outline,
                  );
                }
                return StreamBuilder<List<Node>>(
                  stream: _nodes,
                  builder: (context, nodeSnap) =>
                      StreamBuilder<Map<NodeKey, Verification>>(
                        stream: _verifications,
                        builder: (context, vSnap) {
                          final nodes = {
                            for (final n in nodeSnap.data ?? const <Node>[])
                              if (n.radioId == conversation.radioId) n.key: n,
                          };
                          final clashes =
                              nameClashes(nodes.values)[conversation.radioId] ??
                              const <String>{};
                          final verified = vSnap.data ?? const {};
                          final favorites = favoriteKeys(
                            nodeSnap.data ?? const <Node>[],
                          );
                          return StreamBuilder<TrustState>(
                            stream: _trust,
                            builder: (context, tSnap) {
                              final trust = tSnap.data ?? const TrustState();
                              bool trusted(Node n) =>
                                  trust.trusts(n, favorites: favorites) ||
                                  trustOf(n, verified[n.key]) ==
                                      TrustStatus.verified;
                              return ListenableBuilder(
                                listenable: app.sentinel,
                                builder: (context, _) => _list(
                                  [
                                    for (final s in messages)
                                      if (!app.sentinel.hides(s.message)) s,
                                  ],
                                  nodes,
                                  clashes,
                                  verified,
                                  trusted,
                                ),
                              );
                            },
                          );
                        },
                      ),
                );
              },
            ),
          ),
          ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              return Composer(
                connection: _ready(),
                conversation: conversation,
                draft: widget.draft,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _list(
    List<StoredMessage> messages,
    Map<NodeKey, Node> nodes,
    Set<String> clashes,
    Map<NodeKey, Verification> verified,
    bool Function(Node) trusted,
  ) => ListView.builder(
    reverse: true,
    padding: const EdgeInsets.symmetric(vertical: 8),
    itemCount: messages.length,
    itemBuilder: (context, i) {
      final stored = messages[messages.length - 1 - i];
      final m = stored.message;
      final sender = m.from == null ? null : nodes[m.from];
      final label = m.senderName ?? sender?.displayName;
      final verifiedSender =
          m.authenticated &&
          sender != null &&
          trustOf(sender, verified[sender.key]) == TrustStatus.verified;
      final clash =
          !m.outgoing &&
          label != null &&
          clashes.contains(label.trim().toLowerCase());
      final imitated = m.outgoing || sender == null || clash
          ? null
          : Lookalike.imitated(sender, nodes.values, trusted);
      return ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final c = _ready();
          return MessageBubble(
            message: m,
            senderLabel: label,
            flagged: app.sentinel.banForMessage(m),
            verifiedSender: verifiedSender,
            nameClash: clash,
            lookalikeOf: imitated?.displayName,
            onResend: c == null ? null : () => c.resend(stored.id),
            onTap: () => _details(m),
            onLongPress: () => _messageActions(stored),
          );
        },
      );
    },
  );
}

/// One message, with sender, time, delivery and path facts.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.onResend,
    this.onTap,
    this.onLongPress,
    this.senderLabel,
    this.flagged,
    this.verifiedSender = false,
    this.nameClash = false,
    this.lookalikeOf,
  });

  final Message message;

  /// Who sent it, for incoming messages (name, or node name).
  final String? senderLabel;

  /// The moderators' ban on the sender, shown as a label (advisory).
  final SentinelBan? flagged;

  /// Proven by encryption to come from a node you verified.
  final bool verifiedSender;

  /// Another node on this mesh uses the same name.
  final bool nameClash;

  /// The name of a trusted node this sender's name looks like, if any.
  final String? lookalikeOf;

  /// Opens details; defaults to the path card without hints.
  final VoidCallback? onTap;

  /// Offers to delete the message.
  final VoidCallback? onLongPress;

  /// Sends a failed message again; null when its radio isn't connected.
  final VoidCallback? onResend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final m = message;
    final (icon, label) = deliveryLook(context, m.delivery);
    final path = pathSummary(context, m.path);
    final meta = [
      if (!m.outgoing && (senderLabel ?? m.senderName) != null)
        senderLabel ?? m.senderName!,
      ago(context, m.receivedAt),
      if (path.isNotEmpty) path,
    ].join(' · ');
    return Align(
      alignment: m.outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: Semantics(
        onTapHint: context.l10n.messageDetailsHint,
        onLongPressHint: onLongPress == null
            ? null
            : context.l10n.messageDeleteHint,
        child: GestureDetector(
          onTap: onTap ?? () => MessagePathCard.show(context, m),
          onLongPress: onLongPress,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 520),
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            decoration: BoxDecoration(
              color: m.outgoing
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (flagged case final ban?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: SentinelFlag(ban),
                  ),
                if (verifiedSender || nameClash || lookalikeOf != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          verifiedSender ? Icons.verified : Icons.warning_amber,
                          size: 14,
                          color: verifiedSender ? scheme.primary : scheme.error,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            switch ((verifiedSender, lookalikeOf)) {
                              (true, _) => context.l10n.trustVerifiedSender,
                              (false, final String other) =>
                                context.l10n.nameLookalike(other),
                              _ =>
                                '${context.l10n.nameClash}. ${m.conversation is ChannelConversation ? context.l10n.channelNotProven : ''}',
                            },
                            style: text.labelSmall?.copyWith(
                              color: verifiedSender
                                  ? scheme.primary
                                  : scheme.error,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (MecpMessage.tryParse(m.text) case final mecp?)
                  MecpCard(mecp, raw: m.text)
                else
                  Text(m.text),
                if (isSarnegMessage(m.text))
                  SarnegDecodeLine(text: m.text, at: m.receivedAt),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        meta,
                        style: text.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (m.outgoing) ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: label,
                        child: Icon(
                          icon,
                          size: 14,
                          semanticLabel: label,
                          color: m.delivery is Failed
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                if (m.delivery case Failed(:final reason)) ...[
                  Text(
                    context.l10n.deliveryFailed(reason),
                    style: text.labelSmall?.copyWith(color: scheme.error),
                  ),
                  if (onResend != null)
                    TextButton.icon(
                      onPressed: onResend,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: Text(context.l10n.sendAgain),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Text field with a byte counter, since radios limit bytes, not letters.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.connection,
    required this.conversation,
    this.draft,
  });

  /// Null when the radio for this conversation isn't connected.
  final RadioConnection? connection;
  final Conversation conversation;

  /// Text to start with.
  final String? draft;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  late final _controller = TextEditingController(text: widget.draft);
  bool _sending = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  int get _bytes => utf8.encode(_controller.text).length;

  /// Builds an emergency message into the box; sending stays a separate
  /// step, so a stray tap can't put out a MAYDAY.
  Future<void> _emergency(RadioConnection c) async {
    final radio = c.radio;
    var position = radio?.position;
    if (radio != null && position == null) {
      position = (await c.store.node(radio.id, radio.self))?.position;
    }
    if (!mounted) return;
    final text = await showMecpComposer(
      context,
      maxBytes: c.maxTextBytesFor(widget.conversation),
      position: position,
    );
    if (text != null && mounted) _controller.text = text;
  }

  /// Writes a SALUTE or 9-Line report into the message box.
  Future<void> _report(RadioConnection c) async {
    final radio = c.radio;
    var position = radio?.position;
    if (radio != null && position == null) {
      position = (await c.store.node(radio.id, radio.self))?.position;
    }
    if (!mounted) return;
    final text = await showReportComposer(
      context,
      maxBytes: c.maxTextBytesFor(widget.conversation),
      position: position == null
          ? null
          : '${position.latitude.toStringAsFixed(5)},'
                '${position.longitude.toStringAsFixed(5)}',
    );
    if (text != null && mounted) _controller.text = text;
  }

  Future<void> _send() async {
    final c = widget.connection;
    final text = _controller.text.trim();
    if (c == null || text.isEmpty || _sending) return;
    setState(() => _sending = true);
    _controller.clear();
    try {
      await c.sendText(widget.conversation, text);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _quickMessage() async {
    final msg = await showQuickMessagesSheet(context);
    if (msg != null && mounted) {
      final prev = _controller.text;
      _controller.text = prev.isEmpty ? msg : '$prev $msg';
      _controller.selection = TextSelection.fromPosition(
        TextPosition(offset: _controller.text.length),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final c = widget.connection;
    if (c == null) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(l.composerOffline, textAlign: TextAlign.center),
        ),
      );
    }
    final max = c.maxTextBytesFor(widget.conversation);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            final used = _bytes;
            final tooLong = used > max;
            return Row(
              children: [
                IconButton(
                  tooltip: l.mecpTitle,
                  color: meshColors(Theme.of(context)).sos,
                  icon: const Icon(Icons.sos),
                  onPressed: () => _emergency(c),
                ),
                IconButton(
                  tooltip: l.reportTitle,
                  icon: const Icon(Icons.assignment_outlined),
                  onPressed: () => _report(c),
                ),
                SarnegComposeButton(controller: _controller),
                IconButton(
                  tooltip: l.quickTooltip,
                  icon: const Icon(Icons.bolt_outlined),
                  onPressed: _quickMessage,
                ),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => tooLong ? null : _send(),
                    decoration: InputDecoration(
                      hintText: l.composerHint,
                      counterText: l.composerBytes(used, max),
                      errorText: tooLong ? l.composerBytes(used, max) : null,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: l.composerSend,
                  icon: const Icon(Icons.send),
                  onPressed: tooLong || value.text.trim().isEmpty || _sending
                      ? null
                      : _send,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
