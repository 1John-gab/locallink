import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/gps_point.dart';
import '../state/app_controller.dart';
import 'call_screen.dart';
import 'chat_screen.dart';
import 'connect_screen.dart';
import 'gps_screen.dart';

class HomeShell extends StatelessWidget {
  const HomeShell({super.key});

  String _formatDuration(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    const screens = [
      ConnectScreen(),
      ChatScreen(),
      CallScreen(),
      GpsScreen(),
    ];

    return Stack(
      children: [
        Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                // Active-call mini-banner when you're in a call & browsing other tabs
                if (ctrl.isInCall && ctrl.currentTabIndex != 2)
                  InkWell(
                    onTap: () => ctrl.setTab(2),
                    child: Container(
                      width: double.infinity,
                      color: Colors.green,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Group Call (${ctrl.callParticipantIds.length} in call) · ${_formatDuration(ctrl.callDurationSeconds)}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Text(
                            'Return',
                            style: TextStyle(
                              color: Colors.white,
                              decoration: TextDecoration.underline,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // Join-Anytime banner when a group call is running and you haven't joined yet
                if (ctrl.canJoinActiveGroupCall)
                  InkWell(
                    onTap: ctrl.joinActiveGroupCall,
                    child: Container(
                      width: double.infinity,
                      color: Colors.green.shade700,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 9,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Group Call Active (${ctrl.callParticipantIds.length} in call)',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Text(
                            'Tap to Join →',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                // Out-of-range auto-reconnect banner
                if (ctrl.isReconnecting)
                  Container(
                    width: double.infinity,
                    color: Colors.amber.shade700,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: const Text(
                      'Out of hotspot range · Auto-reconnecting...',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),

                Expanded(
                  child: IndexedStack(
                    index: ctrl.currentTabIndex,
                    children: screens,
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: ctrl.currentTabIndex,
            onDestinationSelected: ctrl.setTab,
            destinations: [
              NavigationDestination(
                icon: Icon(
                  ctrl.isOnlineLink ? Icons.wifi : Icons.wifi_tethering,
                ),
                label: 'Connect',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: ctrl.unreadChatCount > 0,
                  label: Text('${ctrl.unreadChatCount}'),
                  child: const Icon(Icons.chat_bubble_outline),
                ),
                selectedIcon: const Icon(Icons.chat_bubble),
                label: 'Chat',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: ctrl.isGroupCallActive,
                  label: Text('${ctrl.callParticipantIds.length}'),
                  child: Icon(
                    ctrl.isInCall ? Icons.phone_in_talk : Icons.call_outlined,
                  ),
                ),
                selectedIcon: const Icon(Icons.call),
                label: 'Call',
              ),
              const NavigationDestination(
                icon: Icon(Icons.explore_outlined),
                selectedIcon: Icon(Icons.explore),
                label: 'GPS',
              ),
            ],
          ),
        ),

        // Active-Session Dim Standby Overlay
        if (ctrl.standbyDimMode)
          Positioned.fill(
            child: Material(
              color: Colors.black.withValues(alpha: 0.94),
              child: InkWell(
                onTap: ctrl.toggleStandbyDimMode,
                child: SafeArea(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'ACTIVE SESSION STANDBY',
                            style: TextStyle(
                              color: Colors.white54,
                              letterSpacing: 2,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            ctrl.isInCall
                                ? 'In Call (${ctrl.callParticipantIds.length}) · ${_formatDuration(ctrl.callDurationSeconds)}'
                                : (ctrl.isOnlineLink
                                    ? 'Connected · ${ctrl.peers.length + 1} phones'
                                    : 'Standby'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 26,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          if (ctrl.farthestPeerDistanceMeters != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Farthest peer: ${GeoMath.formatDistance(ctrl.farthestPeerDistanceMeters!)}',
                              style: const TextStyle(color: Colors.white70),
                            ),
                          ],
                          const SizedBox(height: 24),
                          const Text(
                            'Screen stays dimly awake so offline calls & messages arrive reliably.\nTap anywhere to wake.',
                            textAlign: TextAlign.center,
                            style:
                                TextStyle(color: Colors.white54, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Full-Screen Incoming Group Call Ring Overlay (Join / Decline)
        if (ctrl.callPhase == CallPhase.incomingRinging)
          Positioned.fill(
            child: Material(
              color: cs.surface,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Chip(
                        avatar: const Icon(Icons.groups, size: 16),
                        label: Text(
                          ctrl.peers.length > 1
                              ? 'Incoming Offline Group Call'
                              : 'Incoming Offline LAN Call',
                        ),
                      ),
                      Column(
                        children: [
                          CircleAvatar(
                            radius: 54,
                            backgroundColor:
                                Colors.green.withValues(alpha: 0.16),
                            child: Text(
                              (ctrl.callStartedByName ?? 'P')[0].toUpperCase(),
                              style: theme.textTheme.displayMedium?.copyWith(
                                color: Colors.green,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            ctrl.callStartedByName ?? 'Peer',
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '${ctrl.callParticipantIds.length} in call · Ringing over hotspot...',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: cs.error,
                                foregroundColor: cs.onError,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                              ),
                              onPressed: ctrl.declineIncomingCall,
                              icon: const Icon(Icons.call_end),
                              label: const Text('Decline'),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.green,
                                foregroundColor: Colors.white,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                              ),
                              onPressed: ctrl.joinActiveGroupCall,
                              icon: const Icon(Icons.call),
                              label: const Text('Join Call'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
