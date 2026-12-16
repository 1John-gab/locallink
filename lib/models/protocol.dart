import 'dart:convert';

/// All message types exchanged over LocalLink's offline LAN WebSocket.
/// Supports 2 to 6+ phones in one room for chat, group voice calls, and GPS.
class PacketType {
  static const String peerHello = 'peer_hello';
  static const String peerList = 'peer_list';
  static const String chat = 'chat';
  static const String chatAck = 'chat_ack';
  static const String callInvite = 'call_invite';
  static const String callJoin = 'call_join';
  static const String callLeave = 'call_leave';
  static const String callDecline = 'call_decline';
  static const String callMute = 'call_mute';
  static const String callRoster = 'call_roster';
  static const String gpsUpdate = 'gps_update';
  static const String ping = 'ping';
  static const String pong = 'pong';
}

class PeerInfo {
  final String peerId;
  final String name;
  final String platform;
  final bool isHost;
  final int lastSeenMs;

  const PeerInfo({
    required this.peerId,
    required this.name,
    required this.platform,
    required this.isHost,
    required this.lastSeenMs,
  });

  PeerInfo copyWith({
    String? name,
    String? platform,
    bool? isHost,
    int? lastSeenMs,
  }) {
    return PeerInfo(
      peerId: peerId,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      isHost: isHost ?? this.isHost,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'peerId': peerId,
        'name': name,
        'platform': platform,
        'isHost': isHost,
        'lastSeenMs': lastSeenMs,
      };

  factory PeerInfo.fromJson(Map<String, dynamic> json) => PeerInfo(
        peerId: json['peerId'] as String? ?? '',
        name: json['name'] as String? ?? 'Unknown Device',
        platform: json['platform'] as String? ?? 'unknown',
        isHost: json['isHost'] as bool? ?? false,
        lastSeenMs: json['lastSeenMs'] as int? ?? 0,
      );
}

class LinkPacket {
  final String id;
  final String roomId;
  final String fromPeerId;
  final String toPeerId; // 'all' or a specific peerId
  final String type;
  final int timestampMs;
  final Map<String, dynamic> payload;

  const LinkPacket({
    required this.id,
    required this.roomId,
    required this.fromPeerId,
    this.toPeerId = 'all',
    required this.type,
    required this.timestampMs,
    this.payload = const {},
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'roomId': roomId,
        'fromPeerId': fromPeerId,
        'toPeerId': toPeerId,
        'type': type,
        'timestampMs': timestampMs,
        'payload': payload,
      };

  String encode() => jsonEncode(toJson());

  factory LinkPacket.fromJson(Map<String, dynamic> json) => LinkPacket(
        id: json['id'] as String? ?? '',
        roomId: json['roomId'] as String? ?? 'default',
        fromPeerId: json['fromPeerId'] as String? ?? '',
        toPeerId: json['toPeerId'] as String? ?? 'all',
        type: json['type'] as String? ?? '',
        timestampMs: json['timestampMs'] as int? ?? 0,
        payload: Map<String, dynamic>.from(
          (json['payload'] as Map?) ?? const {},
        ),
      );

  static LinkPacket? tryDecode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return LinkPacket.fromJson(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
