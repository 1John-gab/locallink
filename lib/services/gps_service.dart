import 'dart:async';

import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';

import '../models/gps_point.dart';

/// Offline satellite GPS + compass heading service.
/// Works without cellular data or Wi-Fi internet by reading hardware sensors directly.
class GpsTrackingService {
  StreamSubscription<Position>? _positionSub;
  StreamSubscription<CompassEvent>? _compassSub;

  bool get isTracking => _positionSub != null;

  Future<bool> ensureLocationPermission() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return false;

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always;
  }

  Future<bool> startTracking({
    required String localPeerId,
    required void Function(GpsPoint point) onPosition,
    required void Function(double headingDegrees) onHeading,
  }) async {
    final granted = await ensureLocationPermission();
    if (!granted) return false;

    await stopTracking();

    // Emit an initial position quickly when available.
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      onPosition(_toPoint(localPeerId, pos));
    } catch (_) {}

    _positionSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 2,
      ),
    ).listen(
      (pos) => onPosition(_toPoint(localPeerId, pos)),
      onError: (_) {},
    );

    try {
      _compassSub = FlutterCompass.events?.listen(
        (event) {
          final h = event.heading;
          if (h != null && !h.isNaN) {
            onHeading((h + 360.0) % 360.0);
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Some devices lack a magnetometer; radar gracefully defaults to North-up.
    }

    return true;
  }

  GpsPoint _toPoint(String peerId, Position pos) {
    return GpsPoint(
      peerId: peerId,
      lat: pos.latitude,
      lng: pos.longitude,
      accuracyMeters: pos.accuracy,
      speedMps: pos.speed < 0 ? 0 : pos.speed,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> stopTracking() async {
    await _positionSub?.cancel();
    _positionSub = null;
    await _compassSub?.cancel();
    _compassSub = null;
  }

  Future<void> dispose() async {
    await stopTracking();
  }
}
