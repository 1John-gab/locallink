import 'dart:typed_data';

/// Result of a single 20 ms mixing tick across all active group-call peers.
class MixTickResult {
  /// Personalized "N-1" mixed PCM16 frame for each recipient who has at least
  /// one other active speaker in this tick (recipient never hears themselves).
  final Map<String, Uint8List> framesByRecipient;

  /// Peer IDs that contributed audible audio in this tick.
  final Set<String> speakingPeers;

  const MixTickResult({
    required this.framesByRecipient,
    required this.speakingPeers,
  });
}

/// Lightweight 20 ms N-1 PCM16 (16 kHz mono) group-call audio mixer.
///
/// Runs on the Host phone so 3, 4, 5+ phones can talk simultaneously over a
/// single Wi-Fi hotspot: each phone sends 1 stream (32 KB/s) and receives 1
/// cleanly mixed stream (32 KB/s) containing everyone else except itself.
class GroupAudioMixer {
  static const int frameSamples = 320; // 20 ms @ 16 kHz
  static const int frameBytes = frameSamples * 2; // 640 bytes
  static const int maxBufferedFramesPerPeer = 6; // 120 ms cap

  final Map<String, List<Uint8List>> _queues = {};

  /// Enqueues an incoming PCM16 frame for [peerId].
  void pushFrame(String peerId, Uint8List pcmBytes) {
    if (peerId.isEmpty || pcmBytes.length < 2) return;
    final queue = _queues.putIfAbsent(peerId, () => <Uint8List>[]);

    // Slice into standard 640-byte (20 ms) frames if a larger chunk arrives.
    var offset = 0;
    while (offset < pcmBytes.length) {
      final remaining = pcmBytes.length - offset;
      Uint8List chunk;
      if (remaining >= frameBytes) {
        chunk = Uint8List.sublistView(pcmBytes, offset, offset + frameBytes);
        offset += frameBytes;
      } else {
        chunk = Uint8List(frameBytes);
        chunk.setRange(0, remaining, pcmBytes, offset);
        offset = pcmBytes.length;
      }
      queue.add(chunk);
    }

    // Cap per-peer jitter buffer so latency never drifts.
    while (queue.length > maxBufferedFramesPerPeer) {
      queue.removeAt(0);
    }
  }

  /// Drops buffered audio for a peer that left the call or disconnected.
  void removePeer(String peerId) {
    _queues.remove(peerId);
  }

  void clear() {
    _queues.clear();
  }

  /// Produces one 20 ms N-1 mixed frame for every active participant.
  MixTickResult mixTick(Set<String> activeParticipants) {
    if (activeParticipants.length < 2) {
      return const MixTickResult(
        framesByRecipient: {},
        speakingPeers: {},
      );
    }

    // Remove stale queues for peers no longer in the call.
    _queues.removeWhere((id, _) => !activeParticipants.contains(id));

    // Pop 1 frame from each participant that has audio ready.
    final activeFrames = <String, Uint8List>{};
    final speakingPeers = <String>{};

    for (final peerId in activeParticipants) {
      final q = _queues[peerId];
      if (q != null && q.isNotEmpty) {
        final frame = q.removeAt(0);
        if (_hasAudibleSignal(frame)) {
          activeFrames[peerId] = frame;
          speakingPeers.add(peerId);
        }
      }
    }

    if (activeFrames.isEmpty) {
      return const MixTickResult(
        framesByRecipient: {},
        speakingPeers: {},
      );
    }

    final output = <String, Uint8List>{};

    for (final recipientId in activeParticipants) {
      final others = <Uint8List>[];
      for (final entry in activeFrames.entries) {
        if (entry.key != recipientId) {
          others.add(entry.value);
        }
      }
      if (others.isEmpty) continue;

      if (others.length == 1) {
        // Fast path: exactly one other speaker -> forward verbatim.
        output[recipientId] = others.first;
      } else {
        // Sum all other speakers with clamping to prevent Int16 wrap-around.
        output[recipientId] = _sumPcmFrames(others);
      }
    }

    return MixTickResult(
      framesByRecipient: output,
      speakingPeers: speakingPeers,
    );
  }

  static bool _hasAudibleSignal(Uint8List frame) {
    final bd = ByteData.sublistView(frame);
    final samples = frame.length ~/ 2;
    for (var i = 0; i < samples; i += 4) {
      if (bd.getInt16(i * 2, Endian.little).abs() > 16) {
        return true;
      }
    }
    return false;
  }

  static Uint8List _sumPcmFrames(List<Uint8List> frames) {
    final out = Uint8List(frameBytes);
    final outBd = ByteData.sublistView(out);
    final views = frames.map(ByteData.sublistView).toList(growable: false);

    for (var i = 0; i < frameSamples; i++) {
      final byteOffset = i * 2;
      var sum = 0;
      for (var f = 0; f < views.length; f++) {
        sum += views[f].getInt16(byteOffset, Endian.little);
      }
      if (sum > 32767) {
        sum = 32767;
      } else if (sum < -32768) {
        sum = -32768;
      }
      outBd.setInt16(byteOffset, sum, Endian.little);
    }
    return out;
  }
}
