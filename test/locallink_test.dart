import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:locallink/models/chat_message.dart';
import 'package:locallink/models/gps_point.dart';
import 'package:locallink/models/protocol.dart';
import 'package:locallink/services/lan_discovery.dart';
import 'package:locallink/services/local_server.dart';
import 'package:locallink/services/voice_call_service.dart';

void main() {
  group('Protocol & Chat Models', () {
    test('LinkPacket encodes and decodes cleanly', () {
      const original = LinkPacket(
        id: 'pkt-1',
        roomId: 'room-alpha',
        fromPeerId: 'peer-a',
        toPeerId: 'peer-b',
        type: PacketType.chat,
        timestampMs: 1700000000000,
        payload: {'text': 'Hello offline!'},
      );

      final decoded = LinkPacket.tryDecode(original.encode());
      expect(decoded, isNotNull);
      expect(decoded!.id, 'pkt-1');
      expect(decoded.roomId, 'room-alpha');
      expect(decoded.fromPeerId, 'peer-a');
      expect(decoded.toPeerId, 'peer-b');
      expect(decoded.type, PacketType.chat);
      expect(decoded.payload['text'], 'Hello offline!');
    });

    test('ChatMessage round-trips with GpsPin for SQLite storage', () {
      const msg = ChatMessage(
        id: 'msg-42',
        roomId: 'room-1',
        senderId: 'peer-a',
        senderName: 'Sam',
        text: 'Meet here',
        timestampMs: 1700000005000,
        status: MessageDeliveryStatus.queued,
        pin: GpsPin(
          lat: 14.5995,
          lng: 120.9842,
          accuracyMeters: 5.0,
          distanceMeters: 42.0,
          direction: 'NE',
        ),
      );

      final restored = ChatMessage.fromDbMap(msg.toDbMap());
      expect(restored.id, msg.id);
      expect(restored.text, 'Meet here');
      expect(restored.status, MessageDeliveryStatus.queued);
      expect(restored.pin, isNotNull);
      expect(restored.pin!.lat, closeTo(14.5995, 0.0001));
      expect(restored.pin!.direction, 'NE');
    });
  });

  group('Direct LAN Voice PCM Framing & RMS Metering', () {
    test('encodes and decodes binary PCM16 wire frames cleanly', () {
      final pcm = Uint8List(640);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = i % 256;
      }

      final wire = VoiceCallService.encodeWireFrame(pcm);
      expect(wire.length, 641);
      expect(wire[0], VoiceCallService.voiceFrameMagic);

      final decoded = VoiceCallService.decodeWireFrame(wire);
      expect(decoded, isNotNull);
      expect(decoded, equals(pcm));

      // Invalid magic header is rejected.
      final invalid = Uint8List.fromList([0x99, 1, 2, 3, 4]);
      expect(VoiceCallService.decodeWireFrame(invalid), isNull);
    });

    test('computes RMS loudness accurately for silence vs speech tone', () {
      final silence = Uint8List(640);
      expect(VoiceCallService.computeRmsLevel(silence), 0.0);

      // Generate a 440 Hz tone at ~50% amplitude (16 kHz, 320 samples).
      final toneBytes = ByteData(640);
      for (var i = 0; i < 320; i++) {
        final sample =
            (math.sin(2 * math.pi * 440 * i / 16000) * 16000).round();
        toneBytes.setInt16(i * 2, sample, Endian.little);
      }
      final level = VoiceCallService.computeRmsLevel(
        toneBytes.buffer.asUint8List(),
      );
      expect(level, greaterThan(0.5));
      expect(level, lessThanOrEqualTo(1.0));
    });
  });

  group('Offline GeoMath', () {
    test('calculates accurate Haversine distance and bearing', () {
      final dist = GeoMath.distanceMeters(14.5990, 120.9840, 14.6000, 120.9840);
      expect(dist, inInclusiveRange(108, 114));

      final north =
          GeoMath.bearingDegrees(14.5990, 120.9840, 14.6000, 120.9840);
      expect(GeoMath.cardinalDirection(north), 'N');

      final east = GeoMath.bearingDegrees(14.5990, 120.9840, 14.5990, 120.9850);
      expect(GeoMath.cardinalDirection(east), 'E');

      expect(GeoMath.formatDistance(42.4), '42 m');
      expect(GeoMath.formatDistance(1450), '1.45 km');
    });
  });

  group('LAN Discovery Endpoint Parser', () {
    test('parses QR payload, WebSocket URL, and raw IP strings', () {
      final qr =
          LanDiscoveryService.parseEndpoint('locallink://172.20.10.1:8765');
      expect(qr, isNotNull);
      expect(qr!.ip, '172.20.10.1');
      expect(qr.port, 8765);
      expect(qr.wsUrl, 'ws://172.20.10.1:8765/ws');

      final rawIp = LanDiscoveryService.parseEndpoint('192.168.43.1');
      expect(rawIp, isNotNull);
      expect(rawIp!.ip, '192.168.43.1');
      expect(rawIp.port, LocalLinkServer.defaultPort);
    });
  });

  group('Embedded LocalLinkServer (Offline Chat & Voice End-to-End)', () {
    test('responds to /health probe and relays chat + binary voice both ways',
        () async {
      final server = LocalLinkServer();
      final port = await server.start(
        roomId: 'room-test',
        hostPeerId: 'host-1',
        hostName: 'Android Host',
        port: 0,
      );

      try {
        // 1. Verify /health endpoint used by Gateway Auto-Probe
        final discovery = LanDiscoveryService();
        final host = await discovery.probeHost('127.0.0.1', port: port);
        expect(host, isNotNull);
        expect(host!.hostName, 'Android Host');
        expect(host.roomId, 'room-test');

        // 2. Verify live JSON chat + binary PCM voice flow over the same socket
        final hostChatReceived = Completer<LinkPacket>();
        final hostAudioReceived = Completer<Uint8List>();
        final pktSub = server.incomingPackets.listen((pkt) {
          if (pkt.type == PacketType.chat && !hostChatReceived.isCompleted) {
            hostChatReceived.complete(pkt);
          }
        });
        final audioSub = server.incomingAudioFrames.listen((frame) {
          if (!hostAudioReceived.isCompleted) {
            hostAudioReceived.complete(frame);
          }
        });

        final ws = await WebSocket.connect('ws://127.0.0.1:$port/ws');
        final clientChatAck = Completer<LinkPacket>();
        final clientAudioReceived = Completer<Uint8List>();
        ws.listen((raw) {
          if (raw is List<int> && !clientAudioReceived.isCompleted) {
            clientAudioReceived.complete(
              raw is Uint8List ? raw : Uint8List.fromList(raw),
            );
          } else if (raw is String && !clientChatAck.isCompleted) {
            final decoded = LinkPacket.tryDecode(raw);
            if (decoded != null) clientChatAck.complete(decoded);
          }
        });

        // Client sends chat packet
        ws.add(const LinkPacket(
          id: 'c-1',
          roomId: 'room-test',
          fromPeerId: 'ios-client',
          toPeerId: 'all',
          type: PacketType.chat,
          timestampMs: 12345,
          payload: {'text': 'Ping from iPhone!'},
        ).encode());

        final fromClient = await hostChatReceived.future.timeout(
          const Duration(seconds: 3),
        );
        expect(fromClient.fromPeerId, 'ios-client');
        expect(fromClient.payload['text'], 'Ping from iPhone!');

        // Host replies with chatAck
        server.sendFromHost(const LinkPacket(
          id: 'h-1',
          roomId: 'room-test',
          fromPeerId: 'host-1',
          toPeerId: 'ios-client',
          type: PacketType.chatAck,
          timestampMs: 12346,
          payload: {'messageId': 'c-1'},
        ));

        final fromHost = await clientChatAck.future.timeout(
          const Duration(seconds: 3),
        );
        expect(fromHost.type, PacketType.chatAck);

        // Client sends binary PCM16 voice frame -> Host receives it verbatim
        final clientPcm = Uint8List.fromList(List.generate(640, (i) => i & 0xFF));
        final clientWire = VoiceCallService.encodeWireFrame(clientPcm);
        ws.add(clientWire);

        final rxAtHost = await hostAudioReceived.future.timeout(
          const Duration(seconds: 3),
        );
        expect(rxAtHost, equals(clientWire));
        expect(VoiceCallService.decodeWireFrame(rxAtHost), equals(clientPcm));

        // Host sends binary PCM16 voice frame -> Client receives it verbatim
        final hostPcm =
            Uint8List.fromList(List.generate(640, (i) => (255 - i) & 0xFF));
        final hostWire = VoiceCallService.encodeWireFrame(hostPcm);
        server.sendAudioFromHost(hostWire, toPeerId: 'ios-client');

        final rxAtClient = await clientAudioReceived.future.timeout(
          const Duration(seconds: 3),
        );
        expect(rxAtClient, equals(hostWire));
        expect(VoiceCallService.decodeWireFrame(rxAtClient), equals(hostPcm));

        await ws.close();
        await pktSub.cancel();
        await audioSub.cancel();
      } finally {
        await server.dispose();
      }
    });

    test('health JSON contains valid app signature', () async {
      final server = LocalLinkServer();
      final port = await server.start(
        roomId: 'r2',
        hostPeerId: 'h2',
        hostName: 'Test Phone',
        port: 0,
      );
      try {
        final client = HttpClient();
        final req = await client.get('127.0.0.1', port, '/health');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final body = jsonDecode(await res.transform(utf8.decoder).join())
            as Map<String, dynamic>;
        expect(body['app'], 'locallink');
        expect(body['hostName'], 'Test Phone');
        client.close();
      } finally {
        await server.dispose();
      }
    });
  });
}
