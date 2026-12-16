import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/lan_discovery.dart';
import '../state/app_controller.dart';
import 'qr_scanner_screen.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final TextEditingController _ipController = TextEditingController();
  bool _seededLastIp = false;

  @override
  void dispose() {
    _ipController.dispose();
    super.dispose();
  }

  Future<void> _editNameDialog(BuildContext context, AppController ctrl) async {
    final textCtrl = TextEditingController(text: ctrl.deviceName);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Device Nickname'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'e.g. Sam Android or Alex iPhone',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      await ctrl.updateDeviceName(result);
    }
  }

  Future<void> _scanQr(BuildContext context, AppController ctrl) async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (scanned != null && scanned.isNotEmpty) {
      _ipController.text = scanned;
      await ctrl.connectToHost(scanned);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (!_seededLastIp && ctrl.lastHostInput.isNotEmpty) {
      _ipController.text = ctrl.lastHostInput;
      _seededLastIp = true;
    }

    final statusColor = ctrl.isOnlineLink
        ? Colors.green
        : (ctrl.connectionMode == ConnectionMode.hosting ||
                ctrl.connectionMode == ConnectionMode.reconnecting)
            ? Colors.orange
            : cs.outline;

    final statusTitle = switch (ctrl.connectionMode) {
      ConnectionMode.idle => 'Offline · Not Connected',
      ConnectionMode.hosting => ctrl.hasConnectedPeers
          ? 'Hosting · ${ctrl.peers.length} Peer Connected'
          : 'Hosting Room · Waiting for Peer',
      ConnectionMode.connecting => 'Connecting to Hotspot Host...',
      ConnectionMode.connected => 'Connected via Local Wi-Fi LAN',
      ConnectionMode.reconnecting => 'Out of Range · Reconnecting...',
    };

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Identity & Standby header
        Row(
          children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _editNameDialog(context, ctrl),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'LocalLink Offline',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Row(
                        children: [
                          Text(
                            ctrl.deviceName,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(Icons.edit, size: 14, color: cs.onSurfaceVariant),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton.outlined(
              tooltip: 'Dim Active-Session Standby',
              onPressed: ctrl.toggleStandbyDimMode,
              icon: const Icon(Icons.dark_mode_outlined),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // Connection status card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusTitle,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (ctrl.lastLatencyMs != null && ctrl.isOnlineLink)
                      Chip(
                        label: Text('${ctrl.lastLatencyMs} ms'),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Turn on either phone\'s Wi-Fi hotspot (mobile data can be OFF). Tap Host on one phone and Auto-Find on the other.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: ctrl.isHosting
                            ? ctrl.disconnect
                            : ctrl.startHosting,
                        icon: Icon(
                          ctrl.isHosting ? Icons.stop_circle_outlined : Icons.wifi_tethering,
                        ),
                        label: Text(ctrl.isHosting ? 'Stop Hosting' : 'Host Room'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: ctrl.isDiscovering
                            ? null
                            : () => ctrl.discoverHosts(autoConnectSingle: true),
                        icon: ctrl.isDiscovering
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.radar),
                        label: Text(ctrl.isDiscovering ? 'Scanning...' : 'Auto-Find'),
                      ),
                    ),
                  ],
                ),
                if (ctrl.connectionMode == ConnectionMode.connected ||
                    ctrl.connectionMode == ConnectionMode.reconnecting) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: ctrl.disconnect,
                      icon: const Icon(Icons.link_off),
                      label: const Text('Disconnect'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        if (ctrl.statusNotice != null) ...[
          const SizedBox(height: 10),
          MaterialBanner(
            content: Text(ctrl.statusNotice!),
            actions: [
              TextButton(
                onPressed: ctrl.clearNotice,
                child: const Text('Dismiss'),
              ),
            ],
          ),
        ],

        // Host QR Code & Local LAN IP Card
        if (ctrl.isHosting) ...[
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Host QR & LAN Address',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Refresh IP',
                        onPressed: ctrl.refreshLocalIp,
                        icon: const Icon(Icons.refresh, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (ctrl.localIp != null)
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: QrImageView(
                            data: LanDiscoveryService.buildQrPayload(
                              ctrl.localIp!,
                              ctrl.hostPort,
                            ),
                            size: 112,
                          ),
                        ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              ctrl.localIp != null
                                  ? '${ctrl.localIp}:${ctrl.hostPort}'
                                  : 'Turn on Wi-Fi Hotspot & tap Refresh',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'The other phone can tap Auto-Find or scan this QR code to pair instantly.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],

        // Connected Peers List
        if (ctrl.peers.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Connected Peers (${ctrl.peers.length})',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          ...ctrl.peers.values.map(
            (peer) => Card(
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(
                    peer.name.isNotEmpty ? peer.name[0].toUpperCase() : 'P',
                  ),
                ),
                title: Text(peer.name),
                subtitle: Text(
                  '${peer.platform.toUpperCase()} · ${peer.isHost ? 'Host' : 'Client'}',
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Chat',
                      onPressed: () => ctrl.setTab(1),
                      icon: const Icon(Icons.chat_bubble_outline),
                    ),
                    IconButton.filled(
                      tooltip: ctrl.isGroupCallActive
                          ? 'Join Group Call'
                          : 'Start Group Call',
                      onPressed: ctrl.startOrJoinGroupCall,
                      icon: const Icon(Icons.call),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],

        // Discovered Hosts (when scanning)
        if (ctrl.discoveredHosts.isNotEmpty && !ctrl.isHosting) ...[
          const SizedBox(height: 14),
          Text(
            'Found on Local Hotspot',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          ...ctrl.discoveredHosts.map(
            (host) => Card(
              child: ListTile(
                leading: const Icon(Icons.router),
                title: Text(host.hostName),
                subtitle: Text('${host.ip}:${host.port} · ${host.method} (${host.latencyMs}ms)'),
                trailing: FilledButton(
                  onPressed: () => ctrl.connectToHost('${host.ip}:${host.port}'),
                  child: const Text('Join'),
                ),
              ),
            ),
          ),
        ],

        // Layer 3: QR Scan & Manual IP Fallback
        if (!ctrl.isHosting) ...[
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Join Manually or Scan QR',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _ipController,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            hintText: '192.168.43.1 or 172.20.10.1',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.outlined(
                        tooltip: 'Scan QR Code',
                        onPressed: () => _scanQr(context, ctrl),
                        icon: const Icon(Icons.qr_code_scanner),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonal(
                      onPressed: () => ctrl.connectToHost(_ipController.text),
                      child: const Text('Connect to Host IP'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
