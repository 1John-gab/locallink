import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/chat_message.dart';
import '../models/gps_point.dart';
import '../state/app_controller.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send(AppController ctrl, {bool withPin = false}) async {
    final text = _inputCtrl.text;
    if (text.trim().isEmpty && !withPin) return;
    _inputCtrl.clear();
    await ctrl.sendChatMessage(text, attachGpsPin: withPin);
    _scrollToBottom();
  }

  String _formatTimestamp(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final peer = ctrl.primaryPeer;
    final dist = ctrl.farthestPeerDistanceMeters;
    final headerTitle = ctrl.peers.length > 1
        ? 'Group Room (${ctrl.peers.length + 1} phones)'
        : (peer?.name ?? 'Offline Room Chat');

    return Column(
      children: [
        // Header bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: cs.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headerTitle,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      ctrl.isOnlineLink
                          ? 'Offline LAN${dist != null ? ' · ${GeoMath.formatDistance(dist)}' : ''}'
                          : 'Offline · Messages queue until connected',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: ctrl.isOnlineLink ? Colors.green : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (ctrl.messages.isNotEmpty)
                IconButton(
                  tooltip: 'Clear chat history',
                  onPressed: ctrl.clearChatHistory,
                  icon: const Icon(Icons.delete_outline, size: 20),
                ),
              FilledButton.icon(
                onPressed: ctrl.isOnlineLink ? ctrl.startOrJoinGroupCall : null,
                icon: const Icon(Icons.call, size: 18),
                label: Text(
                  ctrl.canJoinActiveGroupCall ? 'Join' : 'Call',
                ),
              ),
            ],
          ),
        ),

        // Messages list
        Expanded(
          child: ctrl.messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No messages yet.\nSend a message or drop an offline GPS pin below.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.all(14),
                  itemCount: ctrl.messages.length,
                  itemBuilder: (context, index) {
                    final msg = ctrl.messages[index];
                    final isMine = msg.senderId == ctrl.localPeerId;
                    return Align(
                      alignment:
                          isMine ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 290),
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: isMine
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: isMine
                                    ? cs.primary
                                    : cs.surfaceContainerHighest,
                                borderRadius: BorderRadius.only(
                                  topLeft: const Radius.circular(18),
                                  topRight: const Radius.circular(18),
                                  bottomLeft: Radius.circular(isMine ? 18 : 4),
                                  bottomRight: Radius.circular(isMine ? 4 : 18),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (!isMine)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 2),
                                      child: Text(
                                        msg.senderName,
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          color: cs.primary,
                                        ),
                                      ),
                                    ),
                                  Text(
                                    msg.text,
                                    style: TextStyle(
                                      color: isMine
                                          ? cs.onPrimary
                                          : cs.onSurface,
                                    ),
                                  ),
                                  if (msg.pin != null) ...[
                                    const SizedBox(height: 8),
                                    InkWell(
                                      onTap: () => ctrl.setTab(3),
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.location_on,
                                              size: 16,
                                              color: isMine
                                                  ? cs.onPrimary
                                                  : cs.primary,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '${msg.pin!.lat.toStringAsFixed(4)}, ${msg.pin!.lng.toStringAsFixed(4)}',
                                              style: theme.textTheme.labelSmall?.copyWith(
                                                color: isMine
                                                    ? cs.onPrimary
                                                    : cs.onSurface,
                                                fontFamily: 'monospace',
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              'Radar →',
                                              style: theme.textTheme.labelSmall?.copyWith(
                                                color: isMine
                                                    ? cs.onPrimary
                                                    : cs.primary,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${_formatTimestamp(msg.timestampMs)}${isMine ? (msg.status == MessageDeliveryStatus.delivered ? ' · ✓✓' : ' · Queued') : ''}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),

        // Input bar
        SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: cs.outlineVariant)),
            ),
            child: Row(
              children: [
                IconButton.outlined(
                  tooltip: 'Drop Offline GPS Pin',
                  onPressed: () => _send(ctrl, withPin: true),
                  icon: const Icon(Icons.location_on_outlined),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(ctrl),
                    decoration: const InputDecoration(
                      hintText: 'Message offline...',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: 'Send',
                  onPressed: () => _send(ctrl),
                  icon: const Icon(Icons.send),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
