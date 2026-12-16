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
    final peer = ctrl.primaryPeer;
    final dist = ctrl.peerDistanceMeters;

    if (ctrl.callPhase == CallPhase.idle) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 44,
                backgroundColor: cs.surfaceContainerHighest,
                child: Text(
                  peer != null && peer.name.isNotEmpty
                      ? peer.name[0].toUpperCase()
                      : '?',
                  style: theme.textTheme.headlineLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                peer?.name ?? 'No Peer Connected',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                ctrl.isOnlineLink
                    ? 'Ready for live full-duplex call · Direct LAN Voice'
                    : 'Connect both phones on a hotspot first',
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
                onPressed: ctrl.isOnlineLink ? () => ctrl.startCall() : null,
                icon: const Icon(Icons.call),
                label: const Text('Call Now'),
              ),
              const SizedBox(height: 16),
              Text(
                'Streams live 16 kHz voice directly over your hotspot link with hardware echo cancellation (0 KB mobile data).',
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
            const Chip(label: Text('Calling via Local LAN...')),
            Column(
              children: [
                CircleAvatar(
                  radius: 48,
                  backgroundColor: cs.primaryContainer,
                  child: Text(
                    (ctrl.activeCallPeerName ?? 'P')[0].toUpperCase(),
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  ctrl.activeCallPeerName ?? 'Peer',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Ringing on peer device...',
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
              onPressed: () => ctrl.endCall(),
              icon: const Icon(Icons.call_end),
              label: const Text('Cancel Call'),
            ),
          ],
        ),
      );
    }

    final stats = ctrl.voiceStats;
    final micLevel = ctrl.isLocalMuted ? 0.0 : (stats?.micLevel ?? 0.0);
    final peerLevel = ctrl.isPeerMuted ? 0.0 : (stats?.peerLevel ?? 0.0);
    final txKb = ((stats?.bytesSent ?? 0) / 1024).toStringAsFixed(1);
    final rxKb = ((stats?.bytesReceived ?? 0) / 1024).toStringAsFixed(1);

    // Connecting / Active Call UI
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Chip(
                avatar: Icon(Icons.graphic_eq, size: 16, color: Colors.green),
                label: Text('LAN Voice · Direct'),
                visualDensity: VisualDensity.compact,
              ),
              OutlinedButton.icon(
                onPressed: ctrl.toggleStandbyDimMode,
                icon: const Icon(Icons.dark_mode_outlined, size: 16),
                label: const Text('Dim'),
              ),
            ],
          ),
          Column(
            children: [
              CircleAvatar(
                radius: 46,
                backgroundColor: Colors.green.withValues(alpha: 0.16),
                child: Text(
                  (ctrl.activeCallPeerName ?? 'P')[0].toUpperCase(),
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: Colors.green,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                ctrl.activeCallPeerName ?? 'Peer',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                ctrl.callPhase == CallPhase.connecting
                    ? 'Starting audio...'
                    : _formatDuration(ctrl.callDurationSeconds),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontFamily: 'monospace',
                  color: Colors.green,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                ctrl.isPeerMuted
                    ? 'Peer microphone is muted'
                    : 'Live two-way voice${ctrl.lastLatencyMs != null ? ' · ${ctrl.lastLatencyMs} ms' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),

              // Live Mic & Peer Speaker Level Meters
              SizedBox(
                width: 240,
                child: Column(
                  children: [
                    _AudioLevelMeter(
                      label: 'You (Mic)',
                      level: micLevel,
                      color: ctrl.isLocalMuted ? cs.error : cs.primary,
                    ),
                    const SizedBox(height: 8),
                    _AudioLevelMeter(
                      label: 'Peer (In)',
                      level: peerLevel,
                      color: Colors.green,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Direct LAN · TX $txKb KB · RX $rxKb KB',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: 'monospace',
                    color: (stats != null && stats.bytesReceived > 0)
                        ? Colors.green
                        : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          Column(
            children: [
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
                      label: dist != null ? GeoMath.formatDistance(dist) : 'GPS',
                      onTap: () => ctrl.setTab(3),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.error,
                    foregroundColor: cs.onError,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () => ctrl.endCall(),
                  icon: const Icon(Icons.call_end),
                  label: const Text('End Call'),
                ),
              ),
            ],
          ),
        ],
      ),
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
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        decoration: BoxDecoration(
          color: highlighted ? cs.error : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Icon(icon, color: highlighted ? cs.onError : cs.onSurface),
            const SizedBox(height: 6),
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
