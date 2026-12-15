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
                // Active-call mini-banner when browsing other tabs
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
                            'Live Call · ${ctrl.activeCallPeerName ?? 'Peer'} (${_formatDuration(ctrl.callDurationSeconds)})',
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
                icon: Icon(
                  ctrl.isInCall ? Icons.phone_in_talk : Icons.call_outlined,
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

        // Active-Session Dim Standby Overlay (keeps iOS & Android awake at low power)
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
                                ? 'On Call · ${_formatDuration(ctrl.callDurationSeconds)}'
                                : (ctrl.isOnlineLink ? 'Connected · Ready' : 'Standby'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 28,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (ctrl.peerDistanceMeters != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              'Peer ${GeoMath.formatDistance(ctrl.peerDistanceMeters!)} away',
                              style: const TextStyle(color: Colors.white70),
                            ),
                          ],
                          const SizedBox(height: 24),
                          const Text(
                            'Screen stays dimly awake so offline calls & messages arrive reliably.\nTap anywhere to wake.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white54, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Full-Screen Incoming Call Ring Overlay (Accept / Decline)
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
                      const Chip(
                        avatar: Icon(Icons.wifi, size: 16),
                        label: Text('Incoming Offline LAN Call'),
                      ),
                      Column(
                        children: [
                          CircleAvatar(
                            radius: 54,
                            backgroundColor: Colors.green.withValues(alpha: 0.16),
                            child: Text(
                              (ctrl.activeCallPeerName ?? 'P')[0].toUpperCase(),
                              style: theme.textTheme.displayMedium?.copyWith(
                                color: Colors.green,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            ctrl.activeCallPeerName ?? 'Peer',
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            ctrl.peerDistanceMeters != null
                                ? '${GeoMath.formatDistance(ctrl.peerDistanceMeters!)} away · Ringing...'
                                : 'Ringing over Wi-Fi hotspot...',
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
                                padding: const EdgeInsets.symmetric(vertical: 16),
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
                                padding: const EdgeInsets.symmetric(vertical: 16),
                              ),
                              onPressed: ctrl.acceptIncomingCall,
                              icon: const Icon(Icons.call),
                              label: const Text('Accept'),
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
