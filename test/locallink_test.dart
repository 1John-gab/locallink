import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:locallink/models/chat_message.dart';
import 'package:locallink/models/gps_point.dart';
import 'package:locallink/models/protocol.dart';
import 'package:locallink/services/lan_discovery.dart';
import 'package:locallink/services/local_server.dart';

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

  group('Offline GeoMath', () {
    test('calculates accurate Haversine distance and bearing', () {
      // ~111.19 meters north per 0.001 deg latitude
      final dist = GeoMath.distanceMeters(14.5990, 120.9840, 14.6000, 120.9840);
      expect(dist, inInclusiveRange(108, 114));

      final north = GeoMath.bearingDegrees(14.5990, 120.9840, 14.6000, 120.9840);
      expect(GeoMath.cardinalDirection(north), 'N');

      final east = GeoMath.bearingDegrees(14.5990, 120.9840, 14.5990, 120.9850);
      expect(GeoMath.cardinalDirection(east), 'E');

      expect(GeoMath.formatDistance(42.4), '42 m');
      expect(GeoMath.formatDistance(1450), '1.45 km');
    });
  });

  group('LAN Discovery Endpoint Parser', () {
    test('parses QR payload, WebSocket URL, and raw IP strings', () {
      final qr = LanDiscoveryService.parseEndpoint('locallink://172.20.10.1:8765');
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

  group('Embedded LocalLinkServer (Offline End-to-End)', () {
    test('responds to /health probe and relays WebSocket chat packets', () async {
      final server = LocalLinkServer();
      final port = await server.start(
        roomId: 'room-test',
        hostPeerId: 'host-1',
        hostName: 'Android Host',
        port: 0, // ephemeral test port
      );

      try {
        // 1. Verify /health endpoint used by Gateway Auto-Probe
        final discovery = LanDiscoveryService();
        final host = await discovery.probeHost('127.0.0.1', port: port);
        expect(host, isNotNull);
        expect(host!.hostName, 'Android Host');
        expect(host.roomId, 'room-test');

        // 2. Verify live WebSocket client -> host and host -> client packet flow
        final hostReceived = Completer<LinkPacket>();
        final sub = server.incomingPackets.listen((pkt) {
          if (!hostReceived.isCompleted) hostReceived.complete(pkt);
        });

        final ws = await WebSocket.connect('ws://127.0.0.1:$port/ws');
        final clientReceived = Completer<LinkPacket>();
        ws.listen((raw) {
          if (raw is String && !clientReceived.isCompleted) {
            final decoded = LinkPacket.tryDecode(raw);
            if (decoded != null) clientReceived.complete(decoded);
          }
        });

        // Client sends chat packet to host
        ws.add(const LinkPacket(
          id: 'c-1',
          roomId: 'room-test',
          fromPeerId: 'ios-client',
          toPeerId: 'all',
          type: PacketType.chat,
          timestampMs: 12345,
          payload: {'text': 'Ping from iPhone!'},
        ).encode());

        final fromClient = await hostReceived.future.timeout(
          const Duration(seconds: 3),
        );
        expect(fromClient.fromPeerId, 'ios-client');
        expect(fromClient.payload['text'], 'Ping from iPhone!');

        // Host replies directly to client
        server.sendFromHost(const LinkPacket(
          id: 'h-1',
          roomId: 'room-test',
          fromPeerId: 'host-1',
          toPeerId: 'ios-client',
          type: PacketType.chatAck,
          timestampMs: 12346,
          payload: {'messageId': 'c-1'},
        ));

        final fromHost = await clientReceived.future.timeout(
          const Duration(seconds: 3),
        );
        expect(fromHost.type, PacketType.chatAck);
        expect(fromHost.payload['messageId'], 'c-1');

        await ws.close();
        await sub.cancel();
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
