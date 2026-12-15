import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/gps_point.dart';
import '../state/app_controller.dart';

class GpsScreen extends StatelessWidget {
  const GpsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<AppController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    final me = ctrl.localGps;
    final peerGps = ctrl.primaryPeerGps;
    final dist = ctrl.peerDistanceMeters;
    final bearing = ctrl.peerBearingDegrees;
    final heading = ctrl.compassHeadingDegrees ?? 0.0;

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
                    'Offline GPS Radar',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    me != null
                        ? 'Satellite GPS · ±${me.accuracyMeters.round()} m accuracy'
                        : 'Zero mobile data · Uses device GPS chip',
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
        const SizedBox(height: 16),

        // Live Compass Radar Canvas
        Center(
          child: SizedBox(
            width: 240,
            height: 240,
            child: CustomPaint(
              painter: _RadarPainter(
                ringColor: cs.outlineVariant,
                labelColor: cs.onSurfaceVariant,
                selfColor: cs.primary,
                peerColor: (dist != null && dist > 75)
                    ? Colors.orange
                    : Colors.green,
                distanceMeters: dist,
                bearingDegrees: bearing,
                deviceHeadingDegrees: heading,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Distance & Direction Summary
        Center(
          child: Column(
            children: [
              Text(
                dist != null && bearing != null
                    ? '${GeoMath.formatDistance(dist)} · ${GeoMath.cardinalDirection(bearing)} (${bearing.round()}°)'
                    : ctrl.gpsSharingEnabled
                        ? 'Waiting for both phones\' GPS fix...'
                        : 'Toggle GPS Sharing ON to track distance',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  fontFamily: dist != null ? 'monospace' : null,
                ),
                textAlign: TextAlign.center,
              ),
              if (ctrl.compassHeadingDegrees != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Phone heading: ${ctrl.compassHeadingDegrees!.round()}° ${GeoMath.cardinalDirection(ctrl.compassHeadingDegrees!)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Coordinates cards
        Row(
          children: [
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Your GPS',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        me != null
                            ? '${me.lat.toStringAsFixed(5)}\n${me.lng.toStringAsFixed(5)}'
                            : 'Not active',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ctrl.primaryPeer?.name ?? 'Peer GPS',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        peerGps != null
                            ? '${peerGps.lat.toStringAsFixed(5)}\n${peerGps.lng.toStringAsFixed(5)}'
                            : 'Not shared yet',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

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

class _RadarPainter extends CustomPainter {
  final Color ringColor;
  final Color labelColor;
  final Color selfColor;
  final Color peerColor;
  final double? distanceMeters;
  final double? bearingDegrees;
  final double deviceHeadingDegrees;

  const _RadarPainter({
    required this.ringColor,
    required this.labelColor,
    required this.selfColor,
    required this.peerColor,
    required this.distanceMeters,
    required this.bearingDegrees,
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

    // Draw cardinal labels rotated smoothly by compass heading.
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

    // Draw self dot at center.
    canvas.drawCircle(center, 6, Paint()..color = selfColor);

    // Draw peer vector & dot when both coordinates exist.
    if (distanceMeters != null && bearingDegrees != null) {
      final relRad =
          (bearingDegrees! - deviceHeadingDegrees - 90.0) * math.pi / 180.0;
      final norm = (distanceMeters! / 120.0).clamp(0.18, 0.94);
      final peerOffset = Offset(
        center.dx + math.cos(relRad) * maxRadius * norm,
        center.dy + math.sin(relRad) * maxRadius * norm,
      );

      canvas.drawLine(
        center,
        peerOffset,
        Paint()
          ..color = peerColor
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(peerOffset, 8, Paint()..color = peerColor);
      canvas.drawCircle(
        peerOffset,
        8,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) {
    return oldDelegate.distanceMeters != distanceMeters ||
        oldDelegate.bearingDegrees != bearingDegrees ||
        oldDelegate.deviceHeadingDegrees != deviceHeadingDegrees;
  }
}
