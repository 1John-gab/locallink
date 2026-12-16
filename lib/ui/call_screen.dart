import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/gps_point.dart';
import '../services/voice_call_service.dart';
import '../state/app_controller.dart';

class CallScreen extends StatelessWidget {
  const CallScreen({super.key});

  String _formatDuration(int totalSeconds) {
    final m = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final peerCount = ctrl.peers.length;
    final farthest = ctrl.farthestPeerDistanceMeters;

    if (ctrl.callPhase == CallPhase.idle) {
      final activeCount = ctrl.callParticipantIds.length;
      final canJoin = ctrl.canJoinActiveGroupCall;

      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 44,
                backgroundColor: canJoin
                    ? Colors.green.withValues(alpha: 0.18)
                    : cs.surfaceContainerHighest,
                child: Icon(
                  peerCount > 1 || canJoin ? Icons.groups : Icons.call,
                  size: 40,
                  color: canJoin ? Colors.green : cs.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                canJoin
                    ? 'Group Call Active ($activeCount in call)'
                    : peerCount == 0
                        ? 'No Peers Connected'
                        : peerCount == 1
                            ? ctrl.primaryPeer!.name
                            : 'Group Room (${peerCount + 1} phones)',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                canJoin
                    ? 'Started by ${ctrl.callStartedByName ?? 'peer'} · Tap below to join live.'
                    : ctrl.isOnlineLink
                        ? 'Ready for 2–6+ live group call · Direct LAN Voice'
                        : 'Connect phones on a hotspot first',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              if (ctrl.callErrorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  ctrl.callErrorText!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 14,
                  ),
                ),
                onPressed: ctrl.isOnlineLink ? ctrl.startOrJoinGroupCall : null,
                icon: const Icon(Icons.call),
                label: Text(
                  canJoin
                      ? 'Join Group Call'
                      : (peerCount > 1 ? 'Start Group Call' : 'Call Now'),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Uses Earpiece by default to reduce echo, with Host N−1 mixing so 3+ phones can talk simultaneously (0 KB mobile data).',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (ctrl.callPhase == CallPhase.outgoingRinging) {
      return Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Chip(
              label: Text(
                peerCount > 1
                    ? 'Ringing $peerCount phones on LAN...'
                    : 'Calling via Local LAN...',
              ),
            ),
            Column(
              children: [
                CircleAvatar(
                  radius: 48,
                  backgroundColor: cs.primaryContainer,
                  child: Icon(
                    peerCount > 1 ? Icons.groups : Icons.phone_in_talk,
                    size: 42,
                    color: cs.onPrimaryContainer,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  peerCount > 1
                      ? 'Group Room (${peerCount + 1} phones)'
                      : (ctrl.primaryPeer?.name ?? 'Peer'),
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Waiting for someone to join...',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
              ),
              onPressed: () => ctrl.leaveCall(),
              icon: const Icon(Icons.call_end),
              label: const Text('Cancel Call'),
            ),
          ],
        ),
      );
    }

    final stats = ctrl.voiceStats;
    final micLevel = ctrl.isLocalMuted ? 0.0 : (stats?.micLevel ?? 0.0);
    final peerLevel = stats?.peerLevel ?? 0.0;
    final txKb = ((stats?.bytesSent ?? 0) / 1024).toStringAsFixed(1);
    final rxKb = ((stats?.bytesReceived ?? 0) / 1024).toStringAsFixed(1);
    final participants = ctrl.callParticipantIds.toList();
    final distances = ctrl.peerDistancesMeters;

    // Active Group Call UI
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          // Top status row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Chip(
                avatar: const Icon(Icons.graphic_eq, size: 16, color: Colors.green),
                label: Text(
                  'Group Call (${participants.length}) · ${_formatDuration(ctrl.callDurationSeconds)}',
                ),
                visualDensity: VisualDensity.compact,
              ),
              OutlinedButton.icon(
                onPressed: ctrl.toggleStandbyDimMode,
                icon: const Icon(Icons.dark_mode_outlined, size: 16),
                label: const Text('Dim'),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Live Range & Link Health Card
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _RangeStat(
                    label: 'Distance',
                    value: farthest != null ? GeoMath.formatDistance(farthest) : 'GPS Off',
                  ),
                  _RangeStat(
                    label: 'Max Tested',
                    value: ctrl.maxTestedDistanceMeters > 0
                        ? GeoMath.formatDistance(ctrl.maxTestedDistanceMeters)
                        : '—',
                  ),
                  _RangeStat(
                    label: 'Link',
                    value: ctrl.linkHealthLabel,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Live Participant Roster (scrolls cleanly for 2–6+ phones)
          Expanded(
            child: ListView.builder(
              itemCount: participants.length,
              itemBuilder: (context, index) {
                final pid = participants[index];
                final isMe = pid == ctrl.localPeerId;
                final isMuted = ctrl.mutedPeerIds.contains(pid) ||
                    (isMe && ctrl.isLocalMuted);
                final isSpeaking = !isMuted &&
                    (ctrl.speakingPeerIds.contains(pid) ||
                        (isMe && micLevel > 0.12));
                final peerDist = distances[pid];
                final displayName = ctrl.nameForPeer(pid);

                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      backgroundColor: isSpeaking
                          ? Colors.green.withValues(alpha: 0.22)
                          : cs.surfaceContainerHighest,
                      child: Icon(
                        isMuted
                            ? Icons.mic_off
                            : (isSpeaking ? Icons.graphic_eq : Icons.person),
                        color: isMuted
                            ? cs.error
                            : (isSpeaking ? Colors.green : cs.onSurfaceVariant),
                        size: 20,
                      ),
                    ),
                    title: Text(
                      displayName,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      isMuted
                          ? 'Muted'
                          : (isSpeaking ? 'Speaking...' : 'Listening'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: isSpeaking ? Colors.green : cs.onSurfaceVariant,
                      ),
                    ),
                    trailing: peerDist != null
                        ? Chip(
                            label: Text(GeoMath.formatDistance(peerDist)),
                            visualDensity: VisualDensity.compact,
                          )
                        : (isMe
                            ? const Chip(
                                label: Text('You'),
                                visualDensity: VisualDensity.compact,
                              )
                            : null),
                  ),
                );
              },
            ),
          ),

          // Live Mic & Mixed Incoming Audio Meters
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                _AudioLevelMeter(
                  label: 'You (Mic)',
                  level: micLevel,
                  color: ctrl.isLocalMuted ? cs.error : cs.primary,
                ),
                const SizedBox(height: 6),
                _AudioLevelMeter(
                  label: 'Room (In)',
                  level: peerLevel,
                  color: Colors.green,
                ),
                const SizedBox(height: 6),
                Text(
                  'Direct LAN · TX $txKb KB · RX $rxKb KB · ${ctrl.audioOutput.label}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: 'monospace',
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),

          // Call Controls
          Row(
            children: [
              Expanded(
                child: _CallControlButton(
                  icon: ctrl.isLocalMuted ? Icons.mic_off : Icons.mic,
                  label: ctrl.isLocalMuted ? 'Muted' : 'Mute',
                  highlighted: ctrl.isLocalMuted,
                  onTap: ctrl.toggleMute,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _CallControlButton(
                  icon: ctrl.audioOutput == AudioOutputMode.bluetooth
                      ? Icons.bluetooth_audio
                      : ctrl.audioOutput == AudioOutputMode.speaker
                          ? Icons.volume_up
                          : Icons.hearing,
                  label: ctrl.audioOutput.label,
                  onTap: ctrl.cycleAudioOutput,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _CallControlButton(
                  icon: Icons.explore_outlined,
                  label: farthest != null ? GeoMath.formatDistance(farthest) : 'GPS',
                  onTap: () => ctrl.setTab(3),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () => ctrl.leaveCall(),
              icon: const Icon(Icons.call_end),
              label: Text(
                participants.length > 2 ? 'Leave Group Call' : 'End Call',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RangeStat extends StatelessWidget {
  final String label;
  final String value;

  const _RangeStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: theme.textTheme.labelLarge?.copyWith(
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

class _AudioLevelMeter extends StatelessWidget {
  final String label;
  final double level;
  final Color color;

  const _AudioLevelMeter({
    required this.label,
    required this.level,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: level.clamp(0.0, 1.0),
              minHeight: 7,
              backgroundColor: cs.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
      ],
    );
  }
}

class _CallControlButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool highlighted;
  final VoidCallback onTap;

  const _CallControlButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: highlighted ? cs.error : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Icon(icon, color: highlighted ? cs.onError : cs.onSurface),
            const SizedBox(height: 4),
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: highlighted ? cs.onError : cs.onSurface,
                  ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
