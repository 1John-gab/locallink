import 'dart:convert';

enum MessageDeliveryStatus {
  queued,
  delivered,
}

class GpsPin {
  final double lat;
  final double lng;
  final double? accuracyMeters;
  final double? distanceMeters;
  final String? direction;

  const GpsPin({
    required this.lat,
    required this.lng,
    this.accuracyMeters,
    this.distanceMeters,
    this.direction,
  });

  Map<String, dynamic> toJson() => {
        'lat': lat,
        'lng': lng,
        if (accuracyMeters != null) 'accuracyMeters': accuracyMeters,
        if (distanceMeters != null) 'distanceMeters': distanceMeters,
        if (direction != null) 'direction': direction,
      };

  factory GpsPin.fromJson(Map<String, dynamic> json) => GpsPin(
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble(),
        distanceMeters: (json['distanceMeters'] as num?)?.toDouble(),
        direction: json['direction'] as String?,
      );
}

class ChatMessage {
  final String id;
  final String roomId;
  final String senderId;
  final String senderName;
  final String text;
  final int timestampMs;
  final MessageDeliveryStatus status;
  final GpsPin? pin;

  const ChatMessage({
    required this.id,
    required this.roomId,
    required this.senderId,
    required this.senderName,
    required this.text,
    required this.timestampMs,
    required this.status,
    this.pin,
  });

  ChatMessage copyWith({
    MessageDeliveryStatus? status,
  }) {
    return ChatMessage(
      id: id,
      roomId: roomId,
      senderId: senderId,
      senderName: senderName,
      text: text,
      timestampMs: timestampMs,
      status: status ?? this.status,
      pin: pin,
    );
  }

  Map<String, dynamic> toPayload() => {
        'id': id,
        'senderName': senderName,
        'text': text,
        'timestampMs': timestampMs,
        if (pin != null) 'pin': pin!.toJson(),
      };

  Map<String, Object?> toDbMap() => {
        'id': id,
        'room_id': roomId,
        'sender_id': senderId,
        'sender_name': senderName,
        'text': text,
        'timestamp_ms': timestampMs,
        'status': status.name,
        'pin_json': pin != null ? jsonEncode(pin!.toJson()) : null,
      };

  factory ChatMessage.fromDbMap(Map<String, Object?> map) {
    final pinRaw = map['pin_json'] as String?;
    GpsPin? parsedPin;
    if (pinRaw != null && pinRaw.isNotEmpty) {
      try {
        parsedPin = GpsPin.fromJson(
          jsonDecode(pinRaw) as Map<String, dynamic>,
        );
      } catch (_) {}
    }
    return ChatMessage(
      id: map['id'] as String,
      roomId: map['room_id'] as String? ?? 'default',
      senderId: map['sender_id'] as String,
      senderName: map['sender_name'] as String? ?? 'Peer',
      text: map['text'] as String? ?? '',
      timestampMs: map['timestamp_ms'] as int? ?? 0,
      status: (map['status'] as String?) == MessageDeliveryStatus.queued.name
          ? MessageDeliveryStatus.queued
          : MessageDeliveryStatus.delivered,
      pin: parsedPin,
    );
  }
}
