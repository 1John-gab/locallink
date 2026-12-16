import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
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
import '../services/webrtc_call_service.dart';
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
  final WebRtcCallService _rtc = WebRtcCallService();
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
  StreamSubscription<String>? _serverDisconnectSub;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  int _lastPingSentMs = 0;

  // Chat state
  final List<ChatMessage> messages = [];

  // Call state
  CallPhase callPhase = CallPhase.idle;
  String? activeCallPeerId;
  String? activeCallPeerName;
  int callDurationSeconds = 0;
  bool isLocalMuted = false;
  bool isPeerMuted = false;
  AudioOutputMode audioOutput = AudioOutputMode.speaker;
  CallAudioStats? callAudioStats;
  String iceConnectionLabel = 'connecting';
  Timer? _callDurationTimer;
  Timer? _ringTimeoutTimer;

  // GPS & Compass state
  bool gpsSharingEnabled = false;
  GpsPoint? localGps;
  final Map<String, GpsPoint> peerGpsMap = {};
  double? compassHeadingDegrees;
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

  PeerInfo? get primaryPeer => peers.isEmpty ? null : peers.values.first;

  GpsPoint? get primaryPeerGps {
    final p = primaryPeer;
    if (p != null && peerGpsMap.containsKey(p.peerId)) {
      return peerGpsMap[p.peerId];
    }
    return peerGpsMap.isEmpty ? null : peerGpsMap.values.first;
  }

  double? get peerDistanceMeters {
    final me = localGps;
    final them = primaryPeerGps;
    if (me == null || them == null) return null;
    return GeoMath.distanceMeters(me.lat, me.lng, them.lat, them.lng);
  }

  double? get peerBearingDegrees {
    final me = localGps;
    final them = primaryPeerGps;
    if (me == null || them == null) return null;
    return GeoMath.bearingDegrees(me.lat, me.lng, them.lat, them.lng);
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

    _wireRtcCallbacks();
    _serverPacketSub = _server.incomingPackets.listen(_handleIncomingPacket);
    _serverDisconnectSub = _server.peerDisconnected.listen(_handlePeerLeft);

    await refreshLocalIp();
    notifyListeners();
  }

  void _wireRtcCallbacks() {
    _rtc.onLocalIceCandidate = (icePayload) {
      final target = activeCallPeerId;
      if (target == null) return;
      _sendPacket(
        type: PacketType.webrtcIce,
        toPeerId: target,
        payload: icePayload,
      );
    };

    _rtc.onConnectionStateChanged = (rtcState) {
      if (rtcState == RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
          callPhase == CallPhase.connecting) {
        callPhase = CallPhase.active;
        _startCallTimer();
        notifyListeners();
      } else if (rtcState ==
              RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          rtcState ==
              RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        if (callPhase == CallPhase.active) {
          statusNotice = 'Audio link weak — waiting for hotspot signal...';
          notifyListeners();
        }
      }
    };

    _rtc.onIceConnectionStateChanged = (iceState) {
      iceConnectionLabel = switch (iceState) {
        RTCIceConnectionState.RTCIceConnectionStateConnected ||
        RTCIceConnectionState.RTCIceConnectionStateCompleted =>
          'connected',
        RTCIceConnectionState.RTCIceConnectionStateChecking => 'checking',
        RTCIceConnectionState.RTCIceConnectionStateFailed => 'failed',
        RTCIceConnectionState.RTCIceConnectionStateDisconnected => 'disconnected',
        _ => 'connecting',
      };
      notifyListeners();
    };

    _rtc.onStatsUpdated = (stats) {
      callAudioStats = stats;
      iceConnectionLabel = stats.iceState;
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
  // CONNECTION: HOST & CLIENT (EITHER PHONE'S HOTSPOT)
  // ---------------------------------------------------------------------------

  Future<void> startHosting() async {
    await _closeClientOnly();
    _reconnectTimer?.cancel();
    peers.clear();

    try {
      hostPort = await _server.start(
        roomId: roomId,
        hostPeerId: localPeerId,
        hostName: deviceName,
      );
      localIp = await _discovery.getBestLocalIp();
      connectionMode = ConnectionMode.hosting;
      statusNotice = 'Hosting offline room on ${localIp ?? 'this hotspot'}:$hostPort';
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
      await endCall(notifyPeer: false);
    }
    await _server.stop();
    await _closeClientOnly();
    await WifiBinder.unbindWifi();
    peers.clear();
    connectionMode = ConnectionMode.idle;
    lastLatencyMs = null;
    statusNotice = 'Disconnected';
    notifyListeners();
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

  void _handlePeerLeft(String peerId) {
    peers.remove(peerId);
    peerGpsMap.remove(peerId);
    if (activeCallPeerId == peerId && callPhase != CallPhase.idle) {
      endCall(notifyPeer: false);
      statusNotice = 'Call ended: peer disconnected from hotspot.';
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
        if (isHosting && isNewPeer) {
          _sendHello(toPeerId: peer.peerId);
          _broadcastPeerList();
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
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final p = PeerInfo.fromJson(item);
            if (p.peerId != localPeerId && p.peerId.isNotEmpty) {
              peers[p.peerId] = p;
            }
          }
        }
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
            pin = GpsPin.fromJson(Map<String, dynamic>.from(payload['pin'] as Map));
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
        if (callPhase != CallPhase.idle) {
          _sendPacket(
            type: PacketType.callDecline,
            toPeerId: packet.fromPeerId,
            payload: {'reason': 'busy'},
          );
          return;
        }
        activeCallPeerId = packet.fromPeerId;
        activeCallPeerName = (packet.payload['callerName'] as String?) ??
            peers[packet.fromPeerId]?.name ??
            'Peer';
        callPhase = CallPhase.incomingRinging;
        standbyDimMode = false;
        await _rtc.startRingtone();
        notifyListeners();
        break;

      case PacketType.callAccept:
        if (callPhase == CallPhase.outgoingRinging &&
            packet.fromPeerId == activeCallPeerId) {
          _ringTimeoutTimer?.cancel();
          callPhase = CallPhase.connecting;
          notifyListeners();
          try {
            final offer = await _rtc.createOffer();
            await _rtc.setAudioOutput(audioOutput);
            _sendPacket(
              type: PacketType.webrtcOffer,
              toPeerId: packet.fromPeerId,
              payload: offer,
            );
          } catch (e) {
            statusNotice = 'Mic/WebRTC error: $e';
            await endCall(notifyPeer: true);
          }
        }
        break;

      case PacketType.callDecline:
        if (packet.fromPeerId == activeCallPeerId) {
          statusNotice = 'Call declined by ${activeCallPeerName ?? 'peer'}';
          await endCall(notifyPeer: false);
        }
        break;

      case PacketType.callEnd:
        if (packet.fromPeerId == activeCallPeerId) {
          statusNotice = 'Call ended';
          await endCall(notifyPeer: false);
        }
        break;

      case PacketType.callMute:
        if (packet.fromPeerId == activeCallPeerId) {
          isPeerMuted = (packet.payload['muted'] as bool?) ?? false;
          notifyListeners();
        }
        break;

      case PacketType.webrtcOffer:
        if (packet.fromPeerId == activeCallPeerId) {
          try {
            final answer = await _rtc.handleOfferAndCreateAnswer(packet.payload);
            await _rtc.setAudioOutput(audioOutput);
            _sendPacket(
              type: PacketType.webrtcAnswer,
              toPeerId: packet.fromPeerId,
              payload: answer,
            );
            callPhase = CallPhase.active;
            _startCallTimer();
            notifyListeners();
          } catch (e) {
            statusNotice = 'Could not answer call audio: $e';
            await endCall(notifyPeer: true);
          }
        }
        break;

      case PacketType.webrtcAnswer:
        if (packet.fromPeerId == activeCallPeerId) {
          await _rtc.handleAnswer(packet.payload);
          callPhase = CallPhase.active;
          _startCallTimer();
          notifyListeners();
        }
        break;

      case PacketType.webrtcIce:
        if (packet.fromPeerId == activeCallPeerId) {
          await _rtc.addRemoteIceCandidate(packet.payload);
        }
        break;

      case PacketType.gpsUpdate:
        try {
          final point = GpsPoint.fromJson(packet.payload);
          if (point.peerId.isNotEmpty) {
            peerGpsMap[point.peerId] = point;
            notifyListeners();
          }
        } catch (_) {}
        break;
    }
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
  // LIVE PHONE CALL (OFFLINE WEBRTC)
  // ---------------------------------------------------------------------------

  Future<void> startCall({PeerInfo? target}) async {
    final peer = target ?? primaryPeer;
    if (peer == null) {
      statusNotice = 'Connect to a peer on the hotspot before calling.';
      notifyListeners();
      return;
    }

    final micGranted = await _ensureMicPermission();
    if (!micGranted) {
      statusNotice = 'Microphone permission is required for live calls.';
      notifyListeners();
      return;
    }

    activeCallPeerId = peer.peerId;
    activeCallPeerName = peer.name;
    callPhase = CallPhase.outgoingRinging;
    callDurationSeconds = 0;
    callAudioStats = null;
    iceConnectionLabel = 'connecting';
    isLocalMuted = false;
    isPeerMuted = false;
    currentTabIndex = 2;
    notifyListeners();

    await _rtc.prepareAudioForCall(output: audioOutput);

    _sendPacket(
      type: PacketType.callInvite,
      toPeerId: peer.peerId,
      payload: {'callerName': deviceName},
    );

    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = Timer(const Duration(seconds: 30), () {
      if (callPhase == CallPhase.outgoingRinging) {
        statusNotice = 'No answer from ${peer.name}';
        endCall(notifyPeer: true);
      }
    });
  }

  Future<void> acceptIncomingCall() async {
    if (callPhase != CallPhase.incomingRinging || activeCallPeerId == null) {
      return;
    }
    await _rtc.stopRingtone();

    final micGranted = await _ensureMicPermission();
    if (!micGranted) {
      statusNotice = 'Microphone permission denied.';
      await declineIncomingCall();
      return;
    }

    callPhase = CallPhase.connecting;
    callAudioStats = null;
    iceConnectionLabel = 'connecting';
    currentTabIndex = 2;
    notifyListeners();

    await _rtc.prepareAudioForCall(output: audioOutput);

    _sendPacket(
      type: PacketType.callAccept,
      toPeerId: activeCallPeerId!,
    );
  }

  Future<void> declineIncomingCall() async {
    final target = activeCallPeerId;
    await _rtc.stopRingtone();
    if (target != null) {
      _sendPacket(type: PacketType.callDecline, toPeerId: target);
    }
    await endCall(notifyPeer: false);
  }

  Future<void> endCall({bool notifyPeer = true}) async {
    _ringTimeoutTimer?.cancel();
    _callDurationTimer?.cancel();
    final target = activeCallPeerId;
    if (notifyPeer && target != null) {
      _sendPacket(type: PacketType.callEnd, toPeerId: target);
    }
    await _rtc.closeCall();
    callPhase = CallPhase.idle;
    activeCallPeerId = null;
    activeCallPeerName = null;
    callDurationSeconds = 0;
    callAudioStats = null;
    iceConnectionLabel = 'connecting';
    isLocalMuted = false;
    isPeerMuted = false;
    notifyListeners();
  }

  Future<void> toggleMute() async {
    isLocalMuted = !isLocalMuted;
    await _rtc.setMuted(isLocalMuted);
    if (activeCallPeerId != null) {
      _sendPacket(
        type: PacketType.callMute,
        toPeerId: activeCallPeerId!,
        payload: {'muted': isLocalMuted},
      );
    }
    notifyListeners();
  }

  Future<void> cycleAudioOutput() async {
    const order = AudioOutputMode.values;
    audioOutput = order[(order.indexOf(audioOutput) + 1) % order.length];
    await _rtc.setAudioOutput(audioOutput);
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
    _serverDisconnectSub?.cancel();
    _clientSub?.cancel();
    _server.dispose();
    _rtc.dispose();
    _gps.dispose();
    _chatStorage.dispose();
    super.dispose();
  }
}
