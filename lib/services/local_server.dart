import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/protocol.dart';
import 'audio_mixer.dart';
import 'voice_call_service.dart';

/// Embedded offline HTTP + WebSocket + UDP beacon server + 20 ms N-1 Group Audio Mixer
/// running directly inside the Host phone (zero laptop or internet required).
class LocalLinkServer {
  static const int defaultPort = 8765;
  static const int discoveryUdpPort = 8766;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpBeacon;
  Timer? _beaconTimer;
  Timer? _mixTimer;

  final Map<WebSocket, String?> _clientPeerIds = {};
  final GroupAudioMixer _mixer = GroupAudioMixer();
  final Set<String> _callParticipants = {};
  Set<String> _lastSpeakingPeers = {};

  final StreamController<LinkPacket> _incomingController =
      StreamController<LinkPacket>.broadcast();
  final StreamController<Uint8List> _incomingAudioController =
      StreamController<Uint8List>.broadcast();
  final StreamController<String> _peerDisconnectedController =
      StreamController<String>.broadcast();
  final StreamController<Set<String>> _speakingPeersController =
      StreamController<Set<String>>.broadcast();

  String _roomId = 'room-1';
  String _hostPeerId = '';
  String _hostName = 'Host';
  int _port = defaultPort;

  bool get isRunning => _httpServer != null;
  int get port => _port;
  int get connectedClientCount => _clientPeerIds.length;
  Set<String> get callParticipants => Set.unmodifiable(_callParticipants);

  Stream<LinkPacket> get incomingPackets => _incomingController.stream;
  Stream<Uint8List> get incomingAudioFrames => _incomingAudioController.stream;
  Stream<String> get peerDisconnected => _peerDisconnectedController.stream;
  Stream<Set<String>> get speakingPeersStream => _speakingPeersController.stream;

  Future<int> start({
    required String roomId,
    required String hostPeerId,
    required String hostName,
    int port = defaultPort,
  }) async {
    await stop();
    _roomId = roomId;
    _hostPeerId = hostPeerId;
    _hostName = hostName;

    _httpServer = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
      shared: true,
    );
    _port = _httpServer!.port;

    _httpServer!.listen(_handleHttpRequest, onError: (_) {});
    await _startUdpBeacon();
    return _port;
  }

  void updateHostName(String hostName) {
    _hostName = hostName;
  }

  /// Updates the authoritative set of peers currently in the group voice call.
  /// Automatically starts/stops the 20 ms N-1 mixer loop as needed.
  void setCallParticipants(Set<String> participants) {
    _callParticipants
      ..clear()
      ..addAll(participants);

    if (_callParticipants.length >= 2) {
      _mixTimer ??= Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => _runMixTick(),
      );
    } else {
      _stopMixer();
    }
  }

  /// Feeds the Host phone's own microphone PCM16 frame into the N-1 group mixer.
  void pushHostAudioWireFrame(Uint8List wireFrame) {
    if (!_callParticipants.contains(_hostPeerId)) return;
    final pcm = VoiceCallService.decodeWireFrame(wireFrame);
    if (pcm != null) {
      _mixer.pushFrame(_hostPeerId, pcm);
    }
  }

  void _runMixTick() {
    if (_callParticipants.length < 2) {
      _stopMixer();
      return;
    }

    final result = _mixer.mixTick(_callParticipants);

    for (final entry in result.framesByRecipient.entries) {
      final recipientId = entry.key;
      final wireFrame = VoiceCallService.encodeWireFrame(entry.value);
      if (recipientId == _hostPeerId) {
        if (!_incomingAudioController.isClosed) {
          _incomingAudioController.add(wireFrame);
        }
      } else {
        _sendBinaryToPeerClient(recipientId, wireFrame);
      }
    }

    if (!_setEquals(_lastSpeakingPeers, result.speakingPeers)) {
      _lastSpeakingPeers = Set<String>.from(result.speakingPeers);
      if (!_speakingPeersController.isClosed) {
        _speakingPeersController.add(_lastSpeakingPeers);
      }
    }
  }

  void _stopMixer() {
    _mixTimer?.cancel();
    _mixTimer = null;
    _mixer.clear();
    if (_lastSpeakingPeers.isNotEmpty) {
      _lastSpeakingPeers = {};
      if (!_speakingPeersController.isClosed) {
        _speakingPeersController.add(const {});
      }
    }
  }

  bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  Future<void> _handleHttpRequest(HttpRequest request) async {
    if (request.uri.path == '/health') {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'app': 'locallink',
          'roomId': _roomId,
          'hostPeerId': _hostPeerId,
          'hostName': _hostName,
          'port': _port,
          'peerCount': _clientPeerIds.length + 1,
        }));
      await request.response.close();
      return;
    }

    if (request.uri.path == '/ws' &&
        WebSocketTransformer.isUpgradeRequest(request)) {
      try {
        final socket = await WebSocketTransformer.upgrade(request);
        _registerClient(socket);
      } catch (_) {
        try {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
        } catch (_) {}
      }
      return;
    }

    request.response
      ..statusCode = HttpStatus.notFound
      ..write('LocalLink offline endpoint');
    await request.response.close();
  }

  void _registerClient(WebSocket socket) {
    _clientPeerIds[socket] = null;

    socket.listen(
      (dynamic raw) {
        if (raw is List<int>) {
          final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
          final senderPeerId = _clientPeerIds[socket];
          if (senderPeerId != null &&
              _callParticipants.contains(senderPeerId)) {
            final pcm = VoiceCallService.decodeWireFrame(bytes);
            if (pcm != null) {
              _mixer.pushFrame(senderPeerId, pcm);
            }
          }
          return;
        }
        if (raw is! String) return;
        final packet = LinkPacket.tryDecode(raw);
        if (packet == null) return;

        if (packet.fromPeerId.isNotEmpty) {
          _clientPeerIds[socket] = packet.fromPeerId;
        }

        // Relay JSON packets to other clients if broadcast or directed to another client.
        if (packet.toPeerId == 'all') {
          _relayToClients(packet, excludeSocket: socket);
        } else if (packet.toPeerId != _hostPeerId) {
          _sendToPeerClient(packet.toPeerId, packet);
        }

        // Deliver to Host app controller when addressed to host or broadcast.
        if (packet.toPeerId == 'all' || packet.toPeerId == _hostPeerId) {
          if (!_incomingController.isClosed) {
            _incomingController.add(packet);
          }
        }
      },
      onDone: () => _handleClientClosed(socket),
      onError: (_) => _handleClientClosed(socket),
      cancelOnError: true,
    );
  }

  void _handleClientClosed(WebSocket socket) {
    final removedPeerId = _clientPeerIds.remove(socket);
    if (removedPeerId != null && removedPeerId.isNotEmpty) {
      _callParticipants.remove(removedPeerId);
      _mixer.removePeer(removedPeerId);
      if (_callParticipants.length < 2) {
        _stopMixer();
      }
      if (!_peerDisconnectedController.isClosed) {
        _peerDisconnectedController.add(removedPeerId);
      }
    }
  }

  /// Sends a JSON packet originating from the Host to connected client(s).
  void sendFromHost(LinkPacket packet) {
    if (packet.toPeerId == 'all') {
      _relayToClients(packet);
    } else {
      _sendToPeerClient(packet.toPeerId, packet);
    }
  }

  void _sendBinaryToPeerClient(String peerId, Uint8List frame) {
    for (final entry in _clientPeerIds.entries) {
      if (entry.value == peerId && entry.key.readyState == WebSocket.open) {
        try {
          entry.key.add(frame);
        } catch (_) {}
        return;
      }
    }
  }

  void _relayToClients(LinkPacket packet, {WebSocket? excludeSocket}) {
    final encoded = packet.encode();
    final stale = <WebSocket>[];
    for (final socket in _clientPeerIds.keys) {
      if (socket == excludeSocket) continue;
      if (socket.readyState == WebSocket.open) {
        try {
          socket.add(encoded);
        } catch (_) {
          stale.add(socket);
        }
      } else {
        stale.add(socket);
      }
    }
    for (final socket in stale) {
      _handleClientClosed(socket);
    }
  }

  void _sendToPeerClient(String peerId, LinkPacket packet) {
    final encoded = packet.encode();
    for (final entry in _clientPeerIds.entries) {
      if (entry.value == peerId && entry.key.readyState == WebSocket.open) {
        try {
          entry.key.add(encoded);
        } catch (_) {}
        return;
      }
    }
  }

  Future<void> _startUdpBeacon() async {
    try {
      _udpBeacon = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udpBeacon!.broadcastEnabled = true;

      void broadcastNow() {
        final sock = _udpBeacon;
        if (sock == null) return;
        final payload = utf8.encode(jsonEncode({
          'app': 'locallink',
          'roomId': _roomId,
          'hostPeerId': _hostPeerId,
          'hostName': _hostName,
          'port': _port,
        }));
        try {
          sock.send(
            payload,
            InternetAddress('255.255.255.255'),
            discoveryUdpPort,
          );
        } catch (_) {}
      }

      broadcastNow();
      _beaconTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => broadcastNow(),
      );
    } catch (_) {
      // Broadcast sockets can be restricted on some hotspots;
      // Gateway Auto-Probe and QR fallback continue to work cleanly.
    }
  }

  Future<void> stop() async {
    _stopMixer();
    _callParticipants.clear();
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _udpBeacon?.close();
    _udpBeacon = null;

    final sockets = _clientPeerIds.keys.toList();
    _clientPeerIds.clear();
    for (final s in sockets) {
      try {
        await s.close();
      } catch (_) {}
    }

    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  Future<void> dispose() async {
    await stop();
    await _incomingController.close();
    await _incomingAudioController.close();
    await _peerDisconnectedController.close();
    await _speakingPeersController.close();
  }
}
