import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/chat_message.dart';
import '../models/gps_point.dart';
import '../models/protocol.dart';
import '../services/chat_storage.dart';
import '../services/gps_service.dart';
import '../services/lan_discovery.dart';
import '../services/local_server.dart';
import '../services/voice_call_service.dart';
import '../services/wifi_binder.dart';

enum ConnectionMode {
  idle,
  hosting,
  connecting,
  connected,
  reconnecting,
}

enum CallPhase {
  idle,
  outgoingRinging,
  incomingRinging,
  connecting,
  active,
}

class AppController extends ChangeNotifier {
  static const String _prefPeerId = 'locallink_peer_id';
  static const String _prefDeviceName = 'locallink_device_name';
  static const String _prefLastHost = 'locallink_last_host';

  final Uuid _uuid = const Uuid();
  final LocalLinkServer _server = LocalLinkServer();
  final LanDiscoveryService _discovery = LanDiscoveryService();
  final ChatStorageService _chatStorage = ChatStorageService();
  final VoiceCallService _voice = VoiceCallService();
  final GpsTrackingService _gps = GpsTrackingService();

  // Identity
  String localPeerId = '';
  String deviceName = 'My Phone';
  String roomId = 'room-1';
  String lastHostInput = '';

  // Navigation & overlays
  int currentTabIndex = 0; // 0: Connect, 1: Chat, 2: Call, 3: GPS
  bool standbyDimMode = false;
  int unreadChatCount = 0;
  String? statusNotice;

  // Connection state
  ConnectionMode connectionMode = ConnectionMode.idle;
  String? localIp;
  int hostPort = LocalLinkServer.defaultPort;
  String? connectedHostEndpoint;
  bool isDiscovering = false;
  List<DiscoveredHost> discoveredHosts = [];
  final Map<String, PeerInfo> peers = {};
  int? lastLatencyMs;

  WebSocketChannel? _clientChannel;
  StreamSubscription<dynamic>? _clientSub;
  StreamSubscription<LinkPacket>? _serverPacketSub;
  StreamSubscription<Uint8List>? _serverAudioSub;
  StreamSubscription<String>? _serverDisconnectSub;
  StreamSubscription<Set<String>>? _serverSpeakingSub;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  int _lastPingSentMs = 0;

  // Chat state
  final List<ChatMessage> messages = [];

  // Group Call state (supports 2 to 6+ phones in one call)
  CallPhase callPhase = CallPhase.idle;
  bool isGroupCallActive = false;
  String? callStartedByPeerId;
  String? callStartedByName;
  final Set<String> callParticipantIds = {};
  final Set<String> mutedPeerIds = {};
  final Set<String> speakingPeerIds = {};
  int callDurationSeconds = 0;
  bool isLocalMuted = false;
  AudioOutputMode audioOutput = AudioOutputMode.earpiece;
  VoiceStreamStats? voiceStats;
  String? callErrorText;
  Timer? _callDurationTimer;
  Timer? _ringTimeoutTimer;

  // GPS, Compass & Range Test state
  bool gpsSharingEnabled = false;
  GpsPoint? localGps;
  final Map<String, GpsPoint> peerGpsMap = {};
  double? compassHeadingDegrees;
  double maxTestedDistanceMeters = 0.0;
  int _lastGpsBroadcastMs = 0;

  bool get isHosting => connectionMode == ConnectionMode.hosting;
  bool get hasConnectedPeers => peers.isNotEmpty;
  bool get isOnlineLink =>
      (connectionMode == ConnectionMode.connected ||
          connectionMode == ConnectionMode.hosting) &&
      peers.isNotEmpty;
  bool get isReconnecting => connectionMode == ConnectionMode.reconnecting;
  bool get isInCall =>
      callPhase == CallPhase.connecting || callPhase == CallPhase.active;
  bool get canJoinActiveGroupCall =>
      isOnlineLink &&
      isGroupCallActive &&
      !isInCall &&
      callPhase != CallPhase.incomingRinging &&
      callPhase != CallPhase.outgoingRinging;

  PeerInfo? get primaryPeer => peers.isEmpty ? null : peers.values.first;

  String nameForPeer(String peerId) {
    if (peerId == localPeerId) return '$deviceName (You)';
    return peers[peerId]?.name ?? 'Peer';
  }

  /// Distance in meters from this phone to each peer that has shared GPS.
  Map<String, double> get peerDistancesMeters {
    final me = localGps;
    if (me == null) return const {};
    final map = <String, double>{};
    for (final entry in peerGpsMap.entries) {
      map[entry.key] = GeoMath.distanceMeters(
        me.lat,
        me.lng,
        entry.value.lat,
        entry.value.lng,
      );
    }
    return map;
  }

  /// Compass bearing [0, 360) from this phone to each peer with GPS.
  Map<String, double> get peerBearingsDegrees {
    final me = localGps;
    if (me == null) return const {};
    final map = <String, double>{};
    for (final entry in peerGpsMap.entries) {
      map[entry.key] = GeoMath.bearingDegrees(
        me.lat,
        me.lng,
        entry.value.lat,
        entry.value.lng,
      );
    }
    return map;
  }

  GpsPoint? get primaryPeerGps {
    final p = primaryPeer;
    if (p != null && peerGpsMap.containsKey(p.peerId)) {
      return peerGpsMap[p.peerId];
    }
    return peerGpsMap.isEmpty ? null : peerGpsMap.values.first;
  }

  double? get peerDistanceMeters {
    final distances = peerDistancesMeters;
    if (distances.isEmpty) return null;
    final p = primaryPeer;
    if (p != null && distances.containsKey(p.peerId)) {
      return distances[p.peerId];
    }
    return distances.values.first;
  }

  double? get farthestPeerDistanceMeters {
    final distances = peerDistancesMeters;
    if (distances.isEmpty) return null;
    var maxDist = 0.0;
    for (final d in distances.values) {
      if (d > maxDist) maxDist = d;
    }
    return maxDist;
  }

  double? get peerBearingDegrees {
    final bearings = peerBearingsDegrees;
    if (bearings.isEmpty) return null;
    final p = primaryPeer;
    if (p != null && bearings.containsKey(p.peerId)) {
      return bearings[p.peerId];
    }
    return bearings.values.first;
  }

  String get linkHealthLabel {
    if (isReconnecting) return 'Out of Range';
    if (!isOnlineLink) return 'Offline';
    final ms = lastLatencyMs;
    if (ms == null) return 'Connected';
    if (ms < 45) return 'Strong ($ms ms)';
    if (ms < 120) return 'Fair ($ms ms)';
    return 'Edge ($ms ms)';
  }

  String get _platformTag {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return Platform.operatingSystem;
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      localPeerId = prefs.getString(_prefPeerId) ?? _uuid.v4();
      await prefs.setString(_prefPeerId, localPeerId);

      deviceName = prefs.getString(_prefDeviceName) ??
          (_platformTag == 'ios' ? 'My iPhone' : 'My Android');
      lastHostInput = prefs.getString(_prefLastHost) ?? '';
    } catch (_) {
      localPeerId = _uuid.v4();
      deviceName = 'LocalLink Phone';
    }

    final saved = await _chatStorage.loadMessages();
    messages
      ..clear()
      ..addAll(saved);

    _wireVoiceCallbacks();
    _serverPacketSub = _server.incomingPackets.listen(_handleIncomingPacket);
    _serverAudioSub = _server.incomingAudioFrames.listen(_handleIncomingAudio);
    _serverDisconnectSub = _server.peerDisconnected.listen(_handlePeerLeft);
    _serverSpeakingSub = _server.speakingPeersStream.listen((speakers) {
      if (!isHosting || !isGroupCallActive) return;
      speakingPeerIds
        ..clear()
        ..addAll(speakers);
      _broadcastCallRoster();
      notifyListeners();
    });

    await refreshLocalIp();
    notifyListeners();
  }

  void _wireVoiceCallbacks() {
    _voice.onOutgoingAudioFrame = (Uint8List wireFrame) {
      if (callPhase != CallPhase.active) return;
      _sendAudioFrame(wireFrame);
    };

    _voice.onStatsUpdated = (VoiceStreamStats stats) {
      voiceStats = stats;
      notifyListeners();
    };
  }

  void setTab(int index) {
    currentTabIndex = index;
    if (index == 1) {
      unreadChatCount = 0;
    }
    notifyListeners();
  }

  void clearNotice() {
    statusNotice = null;
    notifyListeners();
  }

  void resetMaxTestedDistance() {
    maxTestedDistanceMeters = farthestPeerDistanceMeters ?? 0.0;
    notifyListeners();
  }

  void _updateMaxTestedDistance() {
    if (!isOnlineLink) return;
    final farthest = farthestPeerDistanceMeters;
    if (farthest != null && farthest > maxTestedDistanceMeters) {
      maxTestedDistanceMeters = farthest;
    }
  }

  Future<void> updateDeviceName(String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    deviceName = trimmed;
    _server.updateHostName(trimmed);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefDeviceName, trimmed);
    } catch (_) {}
    if (isOnlineLink) {
      _sendHello();
    }
    notifyListeners();
  }

  Future<void> refreshLocalIp() async {
    localIp = await _discovery.getBestLocalIp();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // CONNECTION: HOST & CLIENT (EITHER PHONE'S HOTSPOT, 2 TO 6+ PHONES)
  // ---------------------------------------------------------------------------

  Future<void> startHosting() async {
    await _closeClientOnly();
    _reconnectTimer?.cancel();
    peers.clear();
    _resetGroupCallMeta();

    try {
      hostPort = await _server.start(
        roomId: roomId,
        hostPeerId: localPeerId,
        hostName: deviceName,
      );
      localIp = await _discovery.getBestLocalIp();
      connectionMode = ConnectionMode.hosting;
      statusNotice =
          'Hosting offline room on ${localIp ?? 'this hotspot'}:$hostPort';
      notifyListeners();
    } catch (e) {
      connectionMode = ConnectionMode.idle;
      statusNotice = 'Could not start host server: $e';
      notifyListeners();
    }
  }

  Future<void> discoverHosts({bool autoConnectSingle = false}) async {
    isDiscovering = true;
    statusNotice = null;
    notifyListeners();

    await WifiBinder.bindToWifi();
    localIp = await _discovery.getBestLocalIp();
    discoveredHosts = await _discovery.discoverHosts(port: hostPort);
    isDiscovering = false;

    if (discoveredHosts.isEmpty) {
      statusNotice =
          'No host found automatically. Make sure the other phone tapped Host, or scan its QR code.';
      notifyListeners();
      return;
    }

    notifyListeners();
    if (autoConnectSingle && discoveredHosts.length == 1) {
      final host = discoveredHosts.first;
      await connectToHost('${host.ip}:${host.port}');
    }
  }

  Future<bool> connectToHost(String rawEndpoint) async {
    final parsed = LanDiscoveryService.parseEndpoint(rawEndpoint);
    if (parsed == null) {
      statusNotice = 'Enter a valid host IP (e.g., 192.168.43.1 or 172.20.10.1)';
      notifyListeners();
      return false;
    }

    await _server.stop();
    await _closeClientOnly();
    _reconnectTimer?.cancel();
    _resetGroupCallMeta();

    connectedHostEndpoint = '${parsed.ip}:${parsed.port}';
    lastHostInput = connectedHostEndpoint!;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefLastHost, lastHostInput);
    } catch (_) {}

    connectionMode = ConnectionMode.connecting;
    statusNotice = 'Connecting to ${parsed.ip}:${parsed.port}...';
    notifyListeners();

    await WifiBinder.bindToWifi();
    final ok = await _openClientSocket(parsed);
    if (!ok) {
      connectionMode = ConnectionMode.idle;
      statusNotice =
          'Could not reach ${parsed.ip}:${parsed.port}. Verify both phones are on the same hotspot.';
      notifyListeners();
    }
    return ok;
  }

  Future<bool> _openClientSocket(ParsedEndpoint endpoint) async {
    try {
      final channel = WebSocketChannel.connect(Uri.parse(endpoint.wsUrl));
      await channel.ready.timeout(const Duration(seconds: 4));

      _clientChannel = channel;
      connectionMode = ConnectionMode.connected;
      statusNotice = 'Connected offline to ${endpoint.ip}';

      _clientSub = channel.stream.listen(
        (dynamic raw) {
          if (raw is List<int>) {
            final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
            _handleIncomingAudio(bytes);
            return;
          }
          if (raw is! String) return;
          final packet = LinkPacket.tryDecode(raw);
          if (packet != null) {
            _handleIncomingPacket(packet);
          }
        },
        onDone: _handleClientDropped,
        onError: (_) => _handleClientDropped(),
        cancelOnError: true,
      );

      _sendHello();
      _startHeartbeat();
      await _flushQueuedMessages();
      notifyListeners();
      return true;
    } catch (_) {
      await _closeClientOnly();
      return false;
    }
  }

  void _handleClientDropped() {
    if (connectionMode == ConnectionMode.idle ||
        connectionMode == ConnectionMode.hosting) {
      return;
    }
    _closeClientOnly();
    peers.clear();
    connectionMode = ConnectionMode.reconnecting;
    statusNotice = 'Hotspot link lost — auto-reconnecting...';
    notifyListeners();

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (connectionMode != ConnectionMode.reconnecting) {
        _reconnectTimer?.cancel();
        return;
      }
      final target = connectedHostEndpoint;
      if (target == null) return;
      final parsed = LanDiscoveryService.parseEndpoint(target);
      if (parsed == null) return;
      await WifiBinder.bindToWifi();
      final ok = await _openClientSocket(parsed);
      if (ok) {
        _reconnectTimer?.cancel();
      }
    });
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (connectionMode != ConnectionMode.connected) return;
      _lastPingSentMs = DateTime.now().millisecondsSinceEpoch;
      _sendPacket(type: PacketType.ping);
    });
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    if (callPhase != CallPhase.idle) {
      await leaveCall(notifyPeer: false);
    }
    await _server.stop();
    await _closeClientOnly();
    await WifiBinder.unbindWifi();
    peers.clear();
    peerGpsMap.clear();
    _resetGroupCallMeta();
    connectionMode = ConnectionMode.idle;
    lastLatencyMs = null;
    statusNotice = 'Disconnected';
    notifyListeners();
  }

  void _resetGroupCallMeta() {
    isGroupCallActive = false;
    callStartedByPeerId = null;
    callStartedByName = null;
    callParticipantIds.clear();
    mutedPeerIds.clear();
    speakingPeerIds.clear();
  }

  Future<void> _closeClientOnly() async {
    _heartbeatTimer?.cancel();
    await _clientSub?.cancel();
    _clientSub = null;
    try {
      await _clientChannel?.sink.close();
    } catch (_) {}
    _clientChannel = null;
  }

  void _sendHello({String toPeerId = 'all'}) {
    _sendPacket(
      type: PacketType.peerHello,
      toPeerId: toPeerId,
      payload: PeerInfo(
        peerId: localPeerId,
        name: deviceName,
        platform: _platformTag,
        isHost: isHosting,
        lastSeenMs: DateTime.now().millisecondsSinceEpoch,
      ).toJson(),
    );
  }

  void _sendPacket({
    required String type,
    String toPeerId = 'all',
    Map<String, dynamic> payload = const {},
  }) {
    final packet = LinkPacket(
      id: _uuid.v4(),
      roomId: roomId,
      fromPeerId: localPeerId,
      toPeerId: toPeerId,
      type: type,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );

    if (isHosting) {
      _server.sendFromHost(packet);
    } else if (_clientChannel != null &&
        connectionMode == ConnectionMode.connected) {
      try {
        _clientChannel!.sink.add(packet.encode());
      } catch (_) {}
    }
  }

  void _sendAudioFrame(Uint8List wireFrame) {
    if (isHosting) {
      _server.pushHostAudioWireFrame(wireFrame);
    } else if (_clientChannel != null &&
        connectionMode == ConnectionMode.connected) {
      try {
        _clientChannel!.sink.add(wireFrame);
      } catch (_) {}
    }
  }

  void _handleIncomingAudio(Uint8List wireFrame) {
    if (callPhase != CallPhase.active) return;
    _voice.playIncomingWireFrame(wireFrame);
  }

  void _handlePeerLeft(String peerId) {
    final leftName = peers[peerId]?.name ?? 'A peer';
    peers.remove(peerId);
    peerGpsMap.remove(peerId);

    if (isHosting) {
      final wasInCall = callParticipantIds.remove(peerId);
      mutedPeerIds.remove(peerId);
      speakingPeerIds.remove(peerId);
      if (wasInCall) {
        _syncHostCallState(notice: '$leftName left the hotspot.');
      }
      _broadcastPeerList();
    }
    notifyListeners();
  }

  Future<void> _handleIncomingPacket(LinkPacket packet) async {
    if (packet.fromPeerId == localPeerId) return;

    switch (packet.type) {
      case PacketType.peerHello:
        final peer = PeerInfo.fromJson(packet.payload).copyWith(
          lastSeenMs: DateTime.now().millisecondsSinceEpoch,
        );
        final isNewPeer = !peers.containsKey(peer.peerId);
        peers[peer.peerId] = peer;
        if (isHosting) {
          if (isNewPeer) {
            _sendHello(toPeerId: peer.peerId);
          }
          _broadcastPeerList();
          if (isGroupCallActive) {
            // Immediately inform late-joining phones so they can tap Join Anytime.
            _broadcastCallRoster(toPeerId: peer.peerId);
          }
        }
        await _flushQueuedMessages();
        if (gpsSharingEnabled && localGps != null) {
          _sendPacket(
            type: PacketType.gpsUpdate,
            toPeerId: peer.peerId,
            payload: localGps!.toJson(),
          );
        }
        notifyListeners();
        break;

      case PacketType.peerList:
        final list = (packet.payload['peers'] as List?) ?? const [];
        final updated = <String, PeerInfo>{};
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final p = PeerInfo.fromJson(item);
            if (p.peerId != localPeerId && p.peerId.isNotEmpty) {
              updated[p.peerId] = p;
            }
          }
        }
        peers
          ..clear()
          ..addAll(updated);
        peerGpsMap.removeWhere((id, _) => !peers.containsKey(id));
        notifyListeners();
        break;

      case PacketType.ping:
        _sendPacket(type: PacketType.pong, toPeerId: packet.fromPeerId);
        break;

      case PacketType.pong:
        if (_lastPingSentMs > 0) {
          lastLatencyMs =
              DateTime.now().millisecondsSinceEpoch - _lastPingSentMs;
          notifyListeners();
        }
        break;

      case PacketType.chat:
        final payload = packet.payload;
        final msgId = (payload['id'] as String?) ?? packet.id;
        final existing = messages.any((m) => m.id == msgId);
        if (!existing) {
          GpsPin? pin;
          if (payload['pin'] is Map) {
            pin = GpsPin.fromJson(
              Map<String, dynamic>.from(payload['pin'] as Map),
            );
          }
          final msg = ChatMessage(
            id: msgId,
            roomId: packet.roomId,
            senderId: packet.fromPeerId,
            senderName: (payload['senderName'] as String?) ??
                peers[packet.fromPeerId]?.name ??
                'Peer',
            text: (payload['text'] as String?) ?? '',
            timestampMs: (payload['timestampMs'] as int?) ?? packet.timestampMs,
            status: MessageDeliveryStatus.delivered,
            pin: pin,
          );
          messages.add(msg);
          await _chatStorage.saveMessage(msg);
          if (currentTabIndex != 1) {
            unreadChatCount++;
          }
        }
        _sendPacket(
          type: PacketType.chatAck,
          toPeerId: packet.fromPeerId,
          payload: {'messageId': msgId},
        );
        notifyListeners();
        break;

      case PacketType.chatAck:
        final ackId = packet.payload['messageId'] as String?;
        if (ackId != null) {
          final idx = messages.indexWhere((m) => m.id == ackId);
          if (idx != -1) {
            messages[idx] = messages[idx].copyWith(
              status: MessageDeliveryStatus.delivered,
            );
            await _chatStorage.markDelivered(ackId);
            notifyListeners();
          }
        }
        break;

      case PacketType.callInvite:
        final callerName = (packet.payload['callerName'] as String?) ??
            peers[packet.fromPeerId]?.name ??
            'Peer';
        isGroupCallActive = true;
        callStartedByPeerId = packet.fromPeerId;
        callStartedByName = callerName;
        callParticipantIds.add(packet.fromPeerId);

        if (isHosting) {
          _server.setCallParticipants(callParticipantIds);
          _broadcastCallRoster();
        }

        if (callPhase == CallPhase.idle) {
          callErrorText = null;
          callPhase = CallPhase.incomingRinging;
          standbyDimMode = false;
          await _voice.startRingtone();
        }
        notifyListeners();
        break;

      case PacketType.callJoin:
        callParticipantIds.add(packet.fromPeerId);
        isGroupCallActive = true;
        if (isHosting) {
          _syncHostCallState();
        }
        if (callPhase == CallPhase.outgoingRinging &&
            callParticipantIds.length >= 2) {
          _ringTimeoutTimer?.cancel();
          callPhase = CallPhase.connecting;
          notifyListeners();
          await _activateVoiceEngine();
        }
        notifyListeners();
        break;

      case PacketType.callLeave:
        callParticipantIds.remove(packet.fromPeerId);
        mutedPeerIds.remove(packet.fromPeerId);
        speakingPeerIds.remove(packet.fromPeerId);
        if (isHosting) {
          _syncHostCallState();
        }
        notifyListeners();
        break;

      case PacketType.callDecline:
        // In a 3+ room, one peer declining doesn't cancel the call if other
        // peers are still connected or already joined.
        if (peers.length <= 1 && callPhase == CallPhase.outgoingRinging) {
          statusNotice =
              'Call declined by ${peers[packet.fromPeerId]?.name ?? 'peer'}';
          await leaveCall(notifyPeer: true);
        }
        break;

      case PacketType.callMute:
        final isMuted = (packet.payload['muted'] as bool?) ?? false;
        if (isMuted) {
          mutedPeerIds.add(packet.fromPeerId);
        } else {
          mutedPeerIds.remove(packet.fromPeerId);
        }
        if (isHosting) {
          _broadcastCallRoster();
        }
        notifyListeners();
        break;

      case PacketType.callRoster:
        final active = (packet.payload['active'] as bool?) ?? false;
        final rawParticipants =
            (packet.payload['participants'] as List?) ?? const [];
        final rawMuted = (packet.payload['mutedPeers'] as List?) ?? const [];
        final rawSpeaking =
            (packet.payload['speakingPeers'] as List?) ?? const [];

        isGroupCallActive = active;
        callStartedByPeerId = packet.payload['startedBy'] as String?;
        callStartedByName = packet.payload['startedByName'] as String?;

        callParticipantIds
          ..clear()
          ..addAll(rawParticipants.whereType<String>());
        mutedPeerIds
          ..clear()
          ..addAll(rawMuted.whereType<String>());
        speakingPeerIds
          ..clear()
          ..addAll(rawSpeaking.whereType<String>());

        if (!active) {
          // Group call ended on Host (fewer than 2 participants remained).
          if (callPhase != CallPhase.idle) {
            await _teardownLocalCall();
            statusNotice = 'Group call ended';
          }
        } else if (callPhase == CallPhase.outgoingRinging &&
            callParticipantIds.length >= 2) {
          _ringTimeoutTimer?.cancel();
          callPhase = CallPhase.connecting;
          notifyListeners();
          await _activateVoiceEngine();
        }
        notifyListeners();
        break;

      case PacketType.gpsUpdate:
        try {
          final point = GpsPoint.fromJson(packet.payload);
          if (point.peerId.isNotEmpty) {
            peerGpsMap[point.peerId] = point;
            _updateMaxTestedDistance();
            notifyListeners();
          }
        } catch (_) {}
        break;
    }
  }

  /// Host-only helper that keeps the N-1 mixer and all connected phones' call
  /// roster in lockstep as peers join, leave, or disconnect.
  void _syncHostCallState({String? notice}) {
    if (!isHosting) return;

    // If call is active with >= 2 people, keep mixer running.
    // If only 1 person remains AND nobody is currently ringing outgoing, end the room call.
    final keepAliveForRinging =
        callPhase == CallPhase.outgoingRinging && callParticipantIds.length == 1;

    if (callParticipantIds.length >= 2) {
      isGroupCallActive = true;
      _server.setCallParticipants(callParticipantIds);
      if (callPhase == CallPhase.outgoingRinging &&
          callParticipantIds.contains(localPeerId)) {
        _ringTimeoutTimer?.cancel();
        callPhase = CallPhase.connecting;
        _activateVoiceEngine();
      }
      _broadcastCallRoster();
    } else if (keepAliveForRinging) {
      isGroupCallActive = true;
      _server.setCallParticipants(callParticipantIds);
      _broadcastCallRoster();
    } else {
      isGroupCallActive = false;
      callParticipantIds.clear();
      mutedPeerIds.clear();
      speakingPeerIds.clear();
      _server.setCallParticipants(const {});
      _broadcastCallRoster();
      if (callPhase != CallPhase.idle) {
        _teardownLocalCall();
        statusNotice = notice ?? 'Group call ended';
      }
    }
  }

  void _broadcastCallRoster({String toPeerId = 'all'}) {
    if (!isHosting) return;
    _sendPacket(
      type: PacketType.callRoster,
      toPeerId: toPeerId,
      payload: {
        'active': isGroupCallActive,
        'startedBy': callStartedByPeerId,
        'startedByName': callStartedByName,
        'participants': callParticipantIds.toList(),
        'mutedPeers': mutedPeerIds.toList(),
        'speakingPeers': speakingPeerIds.toList(),
      },
    );
  }

  void _broadcastPeerList() {
    final all = [
      PeerInfo(
        peerId: localPeerId,
        name: deviceName,
        platform: _platformTag,
        isHost: true,
        lastSeenMs: DateTime.now().millisecondsSinceEpoch,
      ),
      ...peers.values,
    ];
    _sendPacket(
      type: PacketType.peerList,
      payload: {'peers': all.map((p) => p.toJson()).toList()},
    );
  }

  // ---------------------------------------------------------------------------
  // CHAT & OFFLINE QUEUING
  // ---------------------------------------------------------------------------

  Future<void> sendChatMessage(String text, {bool attachGpsPin = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty && !attachGpsPin) return;

    GpsPin? pin;
    if (attachGpsPin) {
      if (localGps == null) {
        await setGpsSharing(true);
      }
      final g = localGps;
      if (g != null) {
        final dist = peerDistanceMeters;
        final brg = peerBearingDegrees;
        pin = GpsPin(
          lat: g.lat,
          lng: g.lng,
          accuracyMeters: g.accuracyMeters,
          distanceMeters: dist,
          direction: brg != null ? GeoMath.cardinalDirection(brg) : null,
        );
      } else {
        statusNotice = 'Waiting for satellite GPS fix before dropping pin...';
        notifyListeners();
        return;
      }
    }

    final msg = ChatMessage(
      id: _uuid.v4(),
      roomId: roomId,
      senderId: localPeerId,
      senderName: deviceName,
      text: trimmed.isNotEmpty ? trimmed : 'Shared offline GPS location pin',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      status: MessageDeliveryStatus.queued,
      pin: pin,
    );

    messages.add(msg);
    await _chatStorage.saveMessage(msg);
    notifyListeners();

    if (isOnlineLink) {
      _sendPacket(type: PacketType.chat, payload: msg.toPayload());
    }
  }

  Future<void> _flushQueuedMessages() async {
    if (!isOnlineLink) return;
    for (final msg in messages) {
      if (msg.senderId == localPeerId &&
          msg.status == MessageDeliveryStatus.queued) {
        _sendPacket(type: PacketType.chat, payload: msg.toPayload());
      }
    }
  }

  Future<void> clearChatHistory() async {
    messages.clear();
    await _chatStorage.clearAll();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 3+ GROUP PHONE CALL (DIRECT NATIVE PCM16 + HOST N-1 AUDIO MIXER)
  // ---------------------------------------------------------------------------

  /// Starts a new group call (ringing all connected peers) OR joins an already-active call.
  Future<void> startOrJoinGroupCall() async {
    if (!isOnlineLink) {
      statusNotice = 'Connect at least one peer on the hotspot before calling.';
      notifyListeners();
      return;
    }

    if (isGroupCallActive && callParticipantIds.isNotEmpty) {
      await joinActiveGroupCall();
      return;
    }

    final micGranted = await _ensureMicPermission();
    if (!micGranted) {
      statusNotice = 'Microphone permission is required for live calls.';
      notifyListeners();
      return;
    }

    isGroupCallActive = true;
    callStartedByPeerId = localPeerId;
    callStartedByName = deviceName;
    callParticipantIds
      ..clear()
      ..add(localPeerId);
    mutedPeerIds.clear();
    speakingPeerIds.clear();

    callPhase = CallPhase.outgoingRinging;
    callDurationSeconds = 0;
    voiceStats = null;
    callErrorText = null;
    isLocalMuted = false;
    currentTabIndex = 2;
    notifyListeners();

    if (isHosting) {
      _server.setCallParticipants(callParticipantIds);
      _broadcastCallRoster();
    }

    _sendPacket(
      type: PacketType.callInvite,
      toPeerId: 'all',
      payload: {'callerName': deviceName},
    );

    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = Timer(const Duration(seconds: 30), () {
      if (callPhase == CallPhase.outgoingRinging) {
        statusNotice = 'No one answered the group call';
        leaveCall(notifyPeer: true);
      }
    });
  }

  /// Joins an ongoing group call immediately (from Incoming Ring screen or Join banner).
  Future<void> joinActiveGroupCall() async {
    await _voice.stopRingtone();

    final micGranted = await _ensureMicPermission();
    if (!micGranted) {
      statusNotice = 'Microphone permission denied.';
      if (callPhase == CallPhase.incomingRinging) {
        await declineIncomingCall();
      }
      return;
    }

    callPhase = CallPhase.connecting;
    voiceStats = null;
    callErrorText = null;
    isLocalMuted = false;
    callParticipantIds.add(localPeerId);
    currentTabIndex = 2;
    notifyListeners();

    if (isHosting) {
      _syncHostCallState();
    } else {
      _sendPacket(
        type: PacketType.callJoin,
        toPeerId: 'all',
        payload: {'peerName': deviceName},
      );
    }

    await _activateVoiceEngine();
  }

  Future<void> _activateVoiceEngine() async {
    try {
      await _voice.startCallAudio(output: audioOutput);
      callPhase = CallPhase.active;
      callErrorText = null;
      _startCallTimer();
      notifyListeners();
    } catch (e) {
      callErrorText = 'Audio error: $e';
      statusNotice = callErrorText;
      await leaveCall(notifyPeer: true);
    }
  }

  Future<void> declineIncomingCall() async {
    await _voice.stopRingtone();
    callPhase = CallPhase.idle;
    _sendPacket(type: PacketType.callDecline, toPeerId: 'all');
    notifyListeners();
  }

  /// Leaves the group call cleanly. If 2+ other phones remain in the call,
  /// they keep talking uninterrupted!
  Future<void> leaveCall({bool notifyPeer = true}) async {
    callParticipantIds.remove(localPeerId);
    mutedPeerIds.remove(localPeerId);
    speakingPeerIds.remove(localPeerId);

    if (notifyPeer) {
      _sendPacket(type: PacketType.callLeave, toPeerId: 'all');
    }

    await _teardownLocalCall();

    if (isHosting) {
      _syncHostCallState();
    }
    notifyListeners();
  }

  Future<void> _teardownLocalCall() async {
    _ringTimeoutTimer?.cancel();
    _callDurationTimer?.cancel();
    await _voice.stopRingtone();
    await _voice.stopCallAudio();
    callPhase = CallPhase.idle;
    callDurationSeconds = 0;
    voiceStats = null;
    isLocalMuted = false;
  }

  Future<void> toggleMute() async {
    isLocalMuted = !isLocalMuted;
    await _voice.setMuted(isLocalMuted);
    if (isLocalMuted) {
      mutedPeerIds.add(localPeerId);
    } else {
      mutedPeerIds.remove(localPeerId);
    }
    if (isHosting) {
      _broadcastCallRoster();
    } else {
      _sendPacket(
        type: PacketType.callMute,
        toPeerId: 'all',
        payload: {'muted': isLocalMuted},
      );
    }
    notifyListeners();
  }

  Future<void> cycleAudioOutput() async {
    const order = AudioOutputMode.values;
    audioOutput = order[(order.indexOf(audioOutput) + 1) % order.length];
    await _voice.setAudioOutput(audioOutput);
    notifyListeners();
  }

  void _startCallTimer() {
    _callDurationTimer?.cancel();
    callDurationSeconds = 0;
    _callDurationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      callDurationSeconds++;
      notifyListeners();
    });
  }

  Future<bool> _ensureMicPermission() async {
    try {
      if (!kIsWeb && Platform.isIOS) {
        return await _voice.requestIosMicPermission();
      }
      final status = await Permission.microphone.request();
      return status.isGranted;
    } catch (_) {
      return true;
    }
  }

  // ---------------------------------------------------------------------------
  // OFFLINE GPS & COMPASS RADAR
  // ---------------------------------------------------------------------------

  Future<void> setGpsSharing(bool enabled) async {
    if (!enabled) {
      gpsSharingEnabled = false;
      await _gps.stopTracking();
      notifyListeners();
      return;
    }

    final started = await _gps.startTracking(
      localPeerId: localPeerId,
      onPosition: (point) {
        localGps = point;
        _updateMaxTestedDistance();
        final now = DateTime.now().millisecondsSinceEpoch;
        if (isOnlineLink && now - _lastGpsBroadcastMs >= 2000) {
          _lastGpsBroadcastMs = now;
          _sendPacket(type: PacketType.gpsUpdate, payload: point.toJson());
        }
        notifyListeners();
      },
      onHeading: (heading) {
        compassHeadingDegrees = heading;
        notifyListeners();
      },
    );

    gpsSharingEnabled = started;
    if (!started) {
      statusNotice = 'Enable Location Services & permission for offline GPS.';
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // ACTIVE-SESSION DIM STANDBY MODE
  // ---------------------------------------------------------------------------

  Future<void> toggleStandbyDimMode() async {
    standbyDimMode = !standbyDimMode;
    try {
      if (standbyDimMode) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
    notifyListeners();
  }

  @override
  void dispose() {
    _ringTimeoutTimer?.cancel();
    _callDurationTimer?.cancel();
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _serverPacketSub?.cancel();
    _serverAudioSub?.cancel();
    _serverDisconnectSub?.cancel();
    _serverSpeakingSub?.cancel();
    _clientSub?.cancel();
    _server.dispose();
    _voice.dispose();
    _gps.dispose();
    _chatStorage.dispose();
    super.dispose();
  }
}
