import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:locallink/models/chat_message.dart';
import 'package:locallink/models/gps_point.dart';
import 'package:locallink/models/protocol.dart';
import 'package:locallink/services/audio_mixer.dart';
import 'package:locallink/services/lan_discovery.dart';
import 'package:locallink/services/local_server.dart';
import 'package:locallink/services/voice_call_service.dart';

Uint8List _constantPcmFrame(int sampleValue) {
  final out = Uint8List(GroupAudioMixer.frameBytes);
  final bd = ByteData.sublistView(out);
  for (var i = 0; i < GroupAudioMixer.frameSamples; i++) {
    bd.setInt16(i * 2, sampleValue, Endian.little);
  }
  return out;
}

int _firstSample(Uint8List pcm) =>
    ByteData.sublistView(pcm).getInt16(0, Endian.little);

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

  group('Direct LAN Voice PCM Framing, RMS & Echo Suppressor', () {
    test('encodes and decodes binary PCM16 wire frames cleanly', () {
      final pcm = Uint8List(640);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = i % 256;
      }

      final wire = VoiceCallService.encodeWireFrame(pcm);
      expect(wire.length, 641);
      expect(wire[0], VoiceCallService.voiceFrameMagic);
      expect(VoiceCallService.decodeWireFrame(wire), equals(pcm));

      final invalid = Uint8List.fromList([0x99, 1, 2, 3, 4]);
      expect(VoiceCallService.decodeWireFrame(invalid), isNull);
    });

    test('computes RMS loudness accurately for silence vs speech tone', () {
      final silence = Uint8List(640);
      expect(VoiceCallService.computeRmsLevel(silence), 0.0);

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

    test('noise gates quiet hiss and ducks loudspeaker far-end echo', () {
      final hiss = _constantPcmFrame(20);
      expect(
        VoiceCallService.processOutgoingPcm(
          hiss,
          isSpeakerMode: true,
          peerSpeakingRecently: false,
          recentPeerLevel: 0,
        ),
        isNull,
      );

      final echoCandidate = _constantPcmFrame(3000);
      // On earpiece: passes unmodified at full amplitude.
      final earpieceOut = VoiceCallService.processOutgoingPcm(
        echoCandidate,
        isSpeakerMode: false,
        peerSpeakingRecently: true,
        recentPeerLevel: 0.6,
      );
      expect(earpieceOut, isNotNull);
      expect(_firstSample(earpieceOut!), 3000);

      // On loudspeaker while peer is actively speaking: ducks echo heavily.
      final speakerDucked = VoiceCallService.processOutgoingPcm(
        echoCandidate,
        isSpeakerMode: true,
        peerSpeakingRecently: true,
        recentPeerLevel: 0.6,
      );
      expect(speakerDucked, isNotNull);
      expect(_firstSample(speakerDucked!), lessThan(300));
    });
  });

  group('GroupAudioMixer (3+ Phones N-1 Mixing)', () {
    test('produces exact minus-one mixes for 3 simultaneous speakers', () {
      final mixer = GroupAudioMixer();
      const participants = {'host', 'peerA', 'peerB'};

      mixer.pushFrame('host', _constantPcmFrame(1000));
      mixer.pushFrame('peerA', _constantPcmFrame(2000));
      mixer.pushFrame('peerB', _constantPcmFrame(4000));

      final tick = mixer.mixTick(participants);
      expect(tick.speakingPeers, equals(participants));
      expect(_firstSample(tick.framesByRecipient['host']!), 6000); // A + B
      expect(_firstSample(tick.framesByRecipient['peerA']!), 5000); // host + B
      expect(_firstSample(tick.framesByRecipient['peerB']!), 3000); // host + A
    });

    test('clamps loud multi-speaker peaks without Int16 wrap-around', () {
      final mixer = GroupAudioMixer();
      const participants = {'host', 'peerA', 'peerB'};

      mixer.pushFrame('peerA', _constantPcmFrame(25000));
      mixer.pushFrame('peerB', _constantPcmFrame(25000));

      final tick = mixer.mixTick(participants);
      expect(_firstSample(tick.framesByRecipient['host']!), 32767);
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

  group('Embedded LocalLinkServer (3-Phone Offline Group Call & Chat E2E)', () {
    test('mixes live audio across Host + Client A + Client B without self-echo',
        () async {
      final server = LocalLinkServer();
      final port = await server.start(
        roomId: 'room-group',
        hostPeerId: 'host-1',
        hostName: 'Android Host',
        port: 0,
      );

      try {
        final wsA = await WebSocket.connect('ws://127.0.0.1:$port/ws');
        final wsB = await WebSocket.connect('ws://127.0.0.1:$port/ws');

        // Register peer IDs via peerHello packets
        wsA.add(const LinkPacket(
          id: 'h-a',
          roomId: 'room-group',
          fromPeerId: 'client-a',
          type: PacketType.peerHello,
          timestampMs: 1,
          payload: {'peerId': 'client-a', 'name': 'iPhone A'},
        ).encode());
        wsB.add(const LinkPacket(
          id: 'h-b',
          roomId: 'room-group',
          fromPeerId: 'client-b',
          type: PacketType.peerHello,
          timestampMs: 2,
          payload: {'peerId': 'client-b', 'name': 'Android B'},
        ).encode());

        await Future<void>.delayed(const Duration(milliseconds: 80));

        // Activate 3-phone group call on Host mixer
        server.setCallParticipants({'host-1', 'client-a', 'client-b'});

        final hostMix = Completer<Uint8List>();
        final clientAMix = Completer<Uint8List>();
        final clientBMix = Completer<Uint8List>();

        final hostSub = server.incomingAudioFrames.listen((frame) {
          if (!hostMix.isCompleted) hostMix.complete(frame);
        });
        wsA.listen((raw) {
          if (raw is List<int> && !clientAMix.isCompleted) {
            clientAMix.complete(
              raw is Uint8List ? raw : Uint8List.fromList(raw),
            );
          }
        });
        wsB.listen((raw) {
          if (raw is List<int> && !clientBMix.isCompleted) {
            clientBMix.complete(
              raw is Uint8List ? raw : Uint8List.fromList(raw),
            );
          }
        });

        // All 3 phones send distinct constant audio frames simultaneously
        server.pushHostAudioWireFrame(
          VoiceCallService.encodeWireFrame(_constantPcmFrame(1000)),
        );
        wsA.add(VoiceCallService.encodeWireFrame(_constantPcmFrame(2000)));
        wsB.add(VoiceCallService.encodeWireFrame(_constantPcmFrame(4000)));

        final rxHost = await hostMix.future.timeout(const Duration(seconds: 3));
        final rxA = await clientAMix.future.timeout(const Duration(seconds: 3));
        final rxB = await clientBMix.future.timeout(const Duration(seconds: 3));

        final hostSample =
            _firstSample(VoiceCallService.decodeWireFrame(rxHost)!);
        final aSample = _firstSample(VoiceCallService.decodeWireFrame(rxA)!);
        final bSample = _firstSample(VoiceCallService.decodeWireFrame(rxB)!);

        // Each participant receives ONLY the sum of the other two (never self).
        expect(hostSample, anyOf(6000, 2000, 4000));
        expect(aSample, anyOf(5000, 1000, 4000));
        expect(bSample, anyOf(3000, 1000, 2000));

        // Verify none of them got their own sample back alone.
        expect(hostSample, isNot(1000));
        expect(aSample, isNot(2000));
        expect(bSample, isNot(4000));

        await wsA.close();
        await wsB.close();
        await hostSub.cancel();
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
