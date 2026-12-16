import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/gps_point.dart';
import '../state/app_controller.dart';

class _RadarPeerPlot {
  final String name;
  final double distanceMeters;
  final double bearingDegrees;
  final Color color;

  const _RadarPeerPlot({
    required this.name,
    required this.distanceMeters,
    required this.bearingDegrees,
    required this.color,
  });
}

class GpsScreen extends StatelessWidget {
  const GpsScreen({super.key});

  static const List<Color> _peerPalette = [
    Colors.green,
    Colors.orange,
    Colors.purple,
    Colors.teal,
    Colors.pink,
  ];

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final me = ctrl.localGps;
    final distances = ctrl.peerDistancesMeters;
    final bearings = ctrl.peerBearingsDegrees;
    final farthest = ctrl.farthestPeerDistanceMeters;
    final heading = ctrl.compassHeadingDegrees ?? 0.0;

    final radarPeers = <_RadarPeerPlot>[];
    var colorIdx = 0;
    for (final entry in distances.entries) {
      final pid = entry.key;
      final brg = bearings[pid];
      if (brg == null) continue;
      radarPeers.add(
        _RadarPeerPlot(
          name: ctrl.peers[pid]?.name ?? 'Peer',
          distanceMeters: entry.value,
          bearingDegrees: brg,
          color: _peerPalette[colorIdx % _peerPalette.length],
        ),
      );
      colorIdx++;
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Offline GPS & Range Radar',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    me != null
                        ? 'Satellite GPS · ±${me.accuracyMeters.round()} m accuracy'
                        : 'Zero mobile data · Toggle ON to test call range in meters',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Switch.adaptive(
              value: ctrl.gpsSharingEnabled,
              onChanged: (v) => ctrl.setGpsSharing(v),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Range Limit Tester Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Hotspot Call Range Tester',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextButton(
                      onPressed: ctrl.maxTestedDistanceMeters > 0
                          ? ctrl.resetMaxTestedDistance
                          : null,
                      child: const Text('Reset Max'),
                    ),
                  ],
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _MetricColumn(
                      label: 'Farthest Peer',
                      value: farthest != null
                          ? GeoMath.formatDistance(farthest)
                          : '—',
                    ),
                    _MetricColumn(
                      label: 'Max Reached',
                      value: ctrl.maxTestedDistanceMeters > 0
                          ? GeoMath.formatDistance(ctrl.maxTestedDistanceMeters)
                          : '—',
                    ),
                    _MetricColumn(
                      label: 'Link Health',
                      value: ctrl.linkHealthLabel,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Live Multi-Peer Compass Radar Canvas
        Center(
          child: SizedBox(
            width: 240,
            height: 240,
            child: CustomPaint(
              painter: _RadarPainter(
                ringColor: cs.outlineVariant,
                labelColor: cs.onSurfaceVariant,
                selfColor: cs.primary,
                peers: radarPeers,
                deviceHeadingDegrees: heading,
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),

        if (ctrl.compassHeadingDegrees != null)
          Center(
            child: Text(
              'Phone heading: ${ctrl.compassHeadingDegrees!.round()}° ${GeoMath.cardinalDirection(ctrl.compassHeadingDegrees!)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: 12),

        // Per-Peer Distance List (supports 1 to 6+ peers cleanly)
        if (radarPeers.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                ctrl.gpsSharingEnabled
                    ? 'Waiting for peers to toggle GPS Sharing ON (step outdoors for quick satellite lock)...'
                    : 'Toggle GPS Sharing ON on all phones to measure live meter distance.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          ...radarPeers.map(
            (p) => Card(
              child: ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: p.color,
                  child: Text(
                    p.name.isNotEmpty ? p.name[0].toUpperCase() : 'P',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                title: Text(p.name),
                subtitle: Text(
                  '${GeoMath.cardinalDirection(p.bearingDegrees)} (${p.bearingDegrees.round()}°)',
                ),
                trailing: Text(
                  GeoMath.formatDistance(p.distanceMeters),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 12),

        FilledButton.icon(
          onPressed: () async {
            await ctrl.sendChatMessage('', attachGpsPin: true);
            if (ctrl.localGps != null) {
              ctrl.setTab(1);
            }
          },
          icon: const Icon(Icons.location_on),
          label: const Text('Drop Offline Location Pin in Chat'),
        ),
      ],
    );
  }
}

class _MetricColumn extends StatelessWidget {
  final String label;
  final String value;

  const _MetricColumn({required this.label, required this.value});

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
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

class _RadarPainter extends CustomPainter {
  final Color ringColor;
  final Color labelColor;
  final Color selfColor;
  final List<_RadarPeerPlot> peers;
  final double deviceHeadingDegrees;

  const _RadarPainter({
    required this.ringColor,
    required this.labelColor,
    required this.selfColor,
    required this.peers,
    required this.deviceHeadingDegrees,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = (math.min(size.width, size.height) / 2) - 22;

    final ringPaint = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final factor in [0.33, 0.66, 1.0]) {
      canvas.drawCircle(center, maxRadius * factor, ringPaint);
    }

    canvas.drawLine(
      Offset(center.dx - maxRadius, center.dy),
      Offset(center.dx + maxRadius, center.dy),
      ringPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - maxRadius),
      Offset(center.dx, center.dy + maxRadius),
      ringPaint,
    );

    final cardinals = [('N', 0.0), ('E', 90.0), ('S', 180.0), ('W', 270.0)];
    for (final (label, deg) in cardinals) {
      final relRad = (deg - deviceHeadingDegrees - 90.0) * math.pi / 180.0;
      final pos = Offset(
        center.dx + math.cos(relRad) * (maxRadius + 13),
        center.dy + math.sin(relRad) * (maxRadius + 13),
      );
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: label == 'N' ? selfColor : labelColor,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
    }

    canvas.drawCircle(center, 6, Paint()..color = selfColor);

    // Dynamic range scale (at least 120 m, scales up automatically if farther).
    var scaleMax = 120.0;
    for (final p in peers) {
      if (p.distanceMeters > scaleMax) scaleMax = p.distanceMeters * 1.1;
    }

    for (final p in peers) {
      final relRad =
          (p.bearingDegrees - deviceHeadingDegrees - 90.0) * math.pi / 180.0;
      final norm = (p.distanceMeters / scaleMax).clamp(0.18, 0.94);
      final peerOffset = Offset(
        center.dx + math.cos(relRad) * maxRadius * norm,
        center.dy + math.sin(relRad) * maxRadius * norm,
      );

      canvas.drawLine(
        center,
        peerOffset,
        Paint()
          ..color = p.color.withValues(alpha: 0.75)
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(peerOffset, 7, Paint()..color = p.color);
      canvas.drawCircle(
        peerOffset,
        7,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) => true;
}
