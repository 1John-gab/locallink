import 'dart:math' as math;

class GpsPoint {
  final String peerId;
  final double lat;
  final double lng;
  final double accuracyMeters;
  final double speedMps;
  final int timestampMs;

  const GpsPoint({
    required this.peerId,
    required this.lat,
    required this.lng,
    required this.accuracyMeters,
    this.speedMps = 0,
    required this.timestampMs,
  });

  Map<String, dynamic> toJson() => {
        'peerId': peerId,
        'lat': lat,
        'lng': lng,
        'accuracyMeters': accuracyMeters,
        'speedMps': speedMps,
        'timestampMs': timestampMs,
      };

  factory GpsPoint.fromJson(Map<String, dynamic> json) => GpsPoint(
        peerId: json['peerId'] as String? ?? '',
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble() ?? 0,
        speedMps: (json['speedMps'] as num?)?.toDouble() ?? 0,
        timestampMs: json['timestampMs'] as int? ?? 0,
      );
}

/// Offline geodetic calculations using pure math (no map API or internet needed).
class GeoMath {
  static const double _earthRadiusMeters = 6371000.0;

  static double _degToRad(double deg) => deg * math.pi / 180.0;
  static double _radToDeg(double rad) => rad * 180.0 / math.pi;

  /// Returns distance in meters between two GPS coordinates using Haversine formula.
  static double distanceMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    final dLat = _degToRad(lat2 - lat1);
    final dLng = _degToRad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_degToRad(lat1)) *
            math.cos(_degToRad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return _earthRadiusMeters * c;
  }

  /// Returns initial compass bearing in degrees [0, 360) from point 1 to point 2.
  static double bearingDegrees(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    final phi1 = _degToRad(lat1);
    final phi2 = _degToRad(lat2);
    final dLambda = _degToRad(lng2 - lng1);

    final y = math.sin(dLambda) * math.cos(phi2);
    final x = math.cos(phi1) * math.sin(phi2) -
        math.sin(phi1) * math.cos(phi2) * math.cos(dLambda);
    final theta = math.atan2(y, x);
    return (_radToDeg(theta) + 360.0) % 360.0;
  }

  /// Converts a bearing [0, 360) to an 8-point cardinal direction label.
  static String cardinalDirection(double degrees) {
    const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    final normalized = ((degrees % 360) + 360) % 360;
    return dirs[(normalized / 45.0).round() % 8];
  }

  /// Formats distance cleanly (e.g., "42 m" or "1.2 km").
  static String formatDistance(double meters) {
    if (meters < 1000) {
      return '${meters.round()} m';
    }
    return '${(meters / 1000).toStringAsFixed(2)} km';
  }
}
