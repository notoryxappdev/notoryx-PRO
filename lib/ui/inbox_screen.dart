import 'package:flutter/material.dart' hide Radio;

import '../app/app_controller.dart';
import '../mesh/model.dart';
import '../radio/radio_link.dart';
import '../store/mesh_store.dart';
import 'common.dart';
import 'node_avatar.dart';
import 'conversation_screen.dart';
import 'mute_menu.dart';

/// Every channel and direct conversation, on both meshes, in one list.
class InboxScreen extends StatelessWidget {
  const InboxScreen({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final store = app.store;
    return StreamBuilder<List<Channel>>(
      stream: store.watchAllChannels(),
      builder: (context, channelSnap) =>
          StreamBuilder<List<ConversationSummary>>(
            stream: store.watchConversations(),
            builder: (context, convSnap) => StreamBuilder<List<Node>>(
              stream: store.watchAllNodes(),
              builder: (context, nodeSnap) => StreamBuilder<Map<String, int>>(
                stream: store.watchUnread(),
                builder: (context, unreadSnap) =>
                    StreamBuilder<Map<String, DateTime>>(
                      stream: store.watchMutes(),
                      builder: (context, muteSnap) =>
                          StreamBuilder<List<Radio>>(
                            stream: store.watchRadios(),
                            builder: (context, radioSnap) => _InboxList(
                              app: app,
                              radios: radioSnap.data ?? const [],
                              channels: channelSnap.data ?? const [],
                              summaries: convSnap.data ?? const [],
                              nodes: nodeSnap.data ?? const [],
                              unread: unreadSnap.data ?? const {},
                              mutes: muteSnap.data ?? const {},
                            ),
                          ),
                    ),
              ),
            ),
          ),
    );
  }
}

class _InboxList extends StatelessWidget {
  const _InboxList({
    required this.app,
    required this.channels,
    required this.summaries,
    required this.nodes,
    required this.unread,
    required this.mutes,
    this.radios = const [],
  });

  /// Saved radios, to tell conversations apart when one mesh has several.
  final List<Radio> radios;

  final AppController app;
  final List<Channel> channels;
  final List<ConversationSummary> summaries;
  final List<Node> nodes;
  final Map<String, int> unread;
  final Map<String, DateTime> mutes;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final latest = {for (final s in summaries) s.conversation: s.last};
    final names = {for (final n in nodes) '${n.radioId}|${n.key}': n};
    final direct = summaries
        .where((s) => s.conversation is DirectConversation)
        .toList();
    if (channels.isEmpty && direct.isEmpty) {
      return EmptyState(l.inboxEmpty);
    }
    final now = DateTime.now();
    final perMesh = <RadioProtocol, int>{};
    for (final r in radios) {
      perMesh[r.protocol] = (perMesh[r.protocol] ?? 0) + 1;
    }
    final radioNames = {for (final r in radios) r.id: r.name};
    String? via(RadioId id) =>
        (perMesh[id.protocol] ?? 0) > 1 ? radioNames[id] : null;
    final channelRows = [...channels]
      ..sort((a, b) {
        final ia = latest[ChannelConversation(a.radioId, a.index)]?.id ?? -1;
        final ib = latest[ChannelConversation(b.radioId, b.index)]?.id ?? -1;
        return ib.compareTo(ia);
      });
    return ListView(
      children: [
        if (channelRows.isNotEmpty) _Header(l.inboxChannelsHeader),
        for (final c in channelRows)
          _ConversationTile(
            app: app,
            conversation: ChannelConversation(c.radioId, c.index),
            title: c.name,
            icon: c.isPrimary ? Icons.public : Icons.tag,
            last: latest[ChannelConversation(c.radioId, c.index)],
            via: via(c.radioId),
            unread: unread[ChannelConversation(c.radioId, c.index).key] ?? 0,
            muted: mutedAt(
              mutes[ChannelConversation(c.radioId, c.index).key],
              now,
            ),
          ),
        if (direct.isNotEmpty) _Header(l.inboxDirectHeader),
        for (final s in direct)
          _ConversationTile(
            app: app,
            conversation: s.conversation,
            title: _directTitle(s.conversation as DirectConversation, names),
            icon: Icons.person_outline,
            last: s.last,
            via: via(s.conversation.radioId),
            unread: unread[s.conversation.key] ?? 0,
            muted: mutedAt(mutes[s.conversation.key], now),
          ),
      ],
    );
  }

  static String _directTitle(DirectConversation c, Map<String, Node> names) =>
      names['${c.radioId}|${c.node}']?.displayName ?? c.node.short;
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.app,
    required this.conversation,
    required this.title,
    required this.icon,
    required this.last,
    this.unread = 0,
    this.muted = false,
    this.via,
  });

  /// Which radio, when one mesh has several.
  final String? via;
  final int unread;
  final bool muted;

  final AppController app;
  final Conversation conversation;
  final String title;
  final IconData icon;
  final StoredMessage? last;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final m = last?.message;
    final preview = m == null
        ? l.inboxNoMessages
        : m.outgoing
        ? l.youPrefix(m.text)
        : (m.senderName != null ? '${m.senderName}: ${m.text}' : m.text);
    // Large text needs the row's full width, so the time joins the preview.
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final bold = unread > 0
        ? const TextStyle(fontWeight: FontWeight.bold)
        : null;
    return ListTile(
      leading: switch (conversation) {
        DirectConversation(:final node) => NodeAvatar(
          app: app,
          nodeKey: node.toString(),
          icon: icon,
        ),
        _ => Icon(icon),
      },
      title: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(title, style: bold),
          ProtocolBadge(conversation.radioId.protocol),
          if (via case final name?)
            Text(
              l.inboxVia(name),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (muted)
            Icon(
              Icons.notifications_off_outlined,
              size: 16,
              semanticLabel: l.mutedLabel,
            ),
          if (unread > 0)
            Semantics(
              label: l.unreadCount(unread),
              child: ExcludeSemantics(
                child: Badge(
                  label: Text(unread > 99 ? '99+' : '$unread'),
                  backgroundColor: muted
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : null,
                ),
              ),
            ),
        ],
      ),
      subtitle: Text(
        m != null && largeText
            ? '${ago(context, m.receivedAt)} · $preview'
            : preview,
        maxLines: largeText ? 2 : 1,
        overflow: TextOverflow.ellipsis,
        style: bold,
      ),
      trailing: m == null || largeText
          ? null
          : Text(ago(context, m.receivedAt)),
      onLongPress: () => showConversationOptions(
        context,
        store: app.store,
        conversation: conversation,
        title: title,
        muted: muted,
      ),
      onTap: () async {
        final saved = await app.store.preference(
          'draft.${conversation.key}',
        );
        if (!context.mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ConversationScreen(
              app: app,
              conversation: conversation,
              title: title,
              draft: (saved?.isNotEmpty ?? false) ? saved : null,
            ),
          ),
        );
      },
    );
  }
}
