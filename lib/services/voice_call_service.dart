import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum AudioOutputMode {
  earpiece,
  speaker,
  bluetooth,
}

extension AudioOutputModeLabel on AudioOutputMode {
  String get label {
    switch (this) {
      case AudioOutputMode.speaker:
        return 'Speaker';
      case AudioOutputMode.earpiece:
        return 'Earpiece';
      case AudioOutputMode.bluetooth:
        return 'Bluetooth';
    }
  }

  String get nativeValue {
    switch (this) {
      case AudioOutputMode.speaker:
        return 'speaker';
      case AudioOutputMode.earpiece:
        return 'earpiece';
      case AudioOutputMode.bluetooth:
        return 'bluetooth';
    }
  }
}

class VoiceStreamStats {
  final int bytesSent;
  final int bytesReceived;
  final double micLevel; // 0.0 .. 1.0
  final double peerLevel; // 0.0 .. 1.0

  const VoiceStreamStats({
    required this.bytesSent,
    required this.bytesReceived,
    required this.micLevel,
    required this.peerLevel,
  });
}

/// Direct native LAN voice engine (16 kHz mono PCM16) over LocalLink's WebSocket.
/// Includes a gentle noise gate and loudspeaker far-end echo suppressor so 2–6+
/// phones can talk cleanly on both Earpiece and Speakerphone.
class VoiceCallService {
  static const int voiceFrameMagic = 0x01;
  static const double _noiseGateThreshold = 0.015;
  static const int _speakerEchoTailMs = 180;
  static const MethodChannel _methodChannel =
      MethodChannel('com.locallink/voice');
  static const EventChannel _micEventChannel =
      EventChannel('com.locallink/voice_mic');

  final ap.AudioPlayer _ringtonePlayer = ap.AudioPlayer();
  StreamSubscription<dynamic>? _micSub;
  Timer? _statsTimer;

  bool _running = false;
  AudioOutputMode _currentOutput = AudioOutputMode.earpiece;
  int _bytesSent = 0;
  int _bytesReceived = 0;
  double _micLevel = 0.0;
  double _peerLevel = 0.0;
  int _lastPeerSpeechMs = 0;
  double _recentPeerLevel = 0.0;

  void Function(Uint8List wireFrame)? onOutgoingAudioFrame;
  void Function(VoiceStreamStats stats)? onStatsUpdated;

  bool get isRunning => _running;

  /// Wraps raw PCM16 bytes with the 1-byte LocalLink voice magic header.
  static Uint8List encodeWireFrame(Uint8List pcmBytes) {
    final frame = Uint8List(pcmBytes.length + 1);
    frame[0] = voiceFrameMagic;
    frame.setRange(1, frame.length, pcmBytes);
    return frame;
  }

  /// Extracts raw PCM16 bytes from a LocalLink binary voice frame, or null if invalid.
  static Uint8List? decodeWireFrame(Uint8List wireFrame) {
    if (wireFrame.length < 3 || wireFrame[0] != voiceFrameMagic) return null;
    return Uint8List.sublistView(wireFrame, 1);
  }

  /// Computes normalized RMS loudness [0.0, 1.0] from 16-bit little-endian PCM bytes.
  static double computeRmsLevel(Uint8List pcmBytes) {
    final sampleCount = pcmBytes.length ~/ 2;
    if (sampleCount == 0) return 0.0;
    final bd = ByteData.sublistView(pcmBytes);
    var sumSquares = 0.0;
    for (var i = 0; i < sampleCount; i++) {
      final sample = bd.getInt16(i * 2, Endian.little) / 32768.0;
      sumSquares += sample * sample;
    }
    final rms = math.sqrt(sumSquares / sampleCount);
    return (rms * 3.5).clamp(0.0, 1.0);
  }

  /// Applies gentle noise gating and loudspeaker far-end echo ducking.
  /// Returns null when gated to silence (saves hotspot bandwidth & keeps group mix clean).
  static Uint8List? processOutgoingPcm(
    Uint8List pcmBytes, {
    required bool isSpeakerMode,
    required bool peerSpeakingRecently,
    required double recentPeerLevel,
  }) {
    final level = computeRmsLevel(pcmBytes);
    if (level < _noiseGateThreshold) {
      return null;
    }

    // On loudspeaker, duck outgoing mic while far-end audio is playing out of
    // our speaker unless the local user speaks noticeably louder (double-talk).
    if (isSpeakerMode &&
        peerSpeakingRecently &&
        level < recentPeerLevel * 1.35) {
      return scalePcm(pcmBytes, 0.08);
    }

    return pcmBytes;
  }

  static Uint8List scalePcm(Uint8List pcmBytes, double gain) {
    final out = Uint8List(pcmBytes.length);
    final srcBd = ByteData.sublistView(pcmBytes);
    final dstBd = ByteData.sublistView(out);
    final count = pcmBytes.length ~/ 2;
    for (var i = 0; i < count; i++) {
      final v = (srcBd.getInt16(i * 2, Endian.little) * gain).round();
      dstBd.setInt16(i * 2, v.clamp(-32768, 32767), Endian.little);
    }
    return out;
  }

  Future<bool> requestIosMicPermission() async {
    if (kIsWeb || !Platform.isIOS) return true;
    try {
      final granted = await _methodChannel.invokeMethod<bool>(
        'requestMicPermission',
      );
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> startRingtone() async {
    try {
      await _ringtonePlayer.setAudioContext(
        ap.AudioContext(
          android: const ap.AudioContextAndroid(
            isSpeakerphoneOn: true,
            stayAwake: true,
            contentType: ap.AndroidContentType.sonification,
            usageType: ap.AndroidUsageType.notificationRingtone,
            audioFocus: ap.AndroidAudioFocus.gainTransientMayDuck,
          ),
          iOS: ap.AudioContextIOS(
            category: ap.AVAudioSessionCategory.playAndRecord,
            options: const {
              ap.AVAudioSessionOptions.defaultToSpeaker,
              ap.AVAudioSessionOptions.allowBluetooth,
              ap.AVAudioSessionOptions.mixWithOthers,
            },
          ),
        ),
      );
      await _ringtonePlayer.setReleaseMode(ap.ReleaseMode.loop);
      await _ringtonePlayer.play(ap.AssetSource('sounds/ringtone.wav'));
    } catch (_) {}
  }

  Future<void> stopRingtone() async {
    try {
      await _ringtonePlayer.stop();
      await _ringtonePlayer.release();
    } catch (_) {}
  }

  Future<void> startCallAudio({
    required AudioOutputMode output,
  }) async {
    await stopRingtone();
    await stopCallAudio();

    _currentOutput = output;
    _bytesSent = 0;
    _bytesReceived = 0;
    _micLevel = 0.0;
    _peerLevel = 0.0;
    _lastPeerSpeechMs = 0;
    _recentPeerLevel = 0.0;

    _micSub = _micEventChannel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (!_running || event is! Uint8List || event.isEmpty) return;
        final now = DateTime.now().millisecondsSinceEpoch;
        final peerRecent = (now - _lastPeerSpeechMs) <= _speakerEchoTailMs;
        final processed = processOutgoingPcm(
          event,
          isSpeakerMode: _currentOutput == AudioOutputMode.speaker,
          peerSpeakingRecently: peerRecent,
          recentPeerLevel: _recentPeerLevel,
        );
        if (processed == null) {
          _micLevel *= 0.5;
          return;
        }
        _micLevel = computeRmsLevel(processed);
        final wire = encodeWireFrame(processed);
        _bytesSent += wire.length;
        onOutgoingAudioFrame?.call(wire);
      },
      onError: (_) {},
    );

    await _methodChannel.invokeMethod<bool>('start', {
      'route': output.nativeValue,
    });
    _running = true;

    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!_running) return;
      onStatsUpdated?.call(
        VoiceStreamStats(
          bytesSent: _bytesSent,
          bytesReceived: _bytesReceived,
          micLevel: _micLevel,
          peerLevel: _peerLevel,
        ),
      );
      _micLevel *= 0.65;
      _peerLevel *= 0.65;
    });
  }

  void playIncomingWireFrame(Uint8List wireFrame) {
    if (!_running) return;
    final pcm = decodeWireFrame(wireFrame);
    if (pcm == null || pcm.isEmpty) return;

    _bytesReceived += wireFrame.length;
    final level = computeRmsLevel(pcm);
    _peerLevel = level;
    if (level > 0.05) {
      _lastPeerSpeechMs = DateTime.now().millisecondsSinceEpoch;
      _recentPeerLevel = level;
    }
    _methodChannel.invokeMethod<void>('play', {'pcm': pcm}).catchError((_) {});
  }

  Future<void> setMuted(bool muted) async {
    if (muted) _micLevel = 0.0;
    try {
      await _methodChannel.invokeMethod<void>('setMuted', {'muted': muted});
    } catch (_) {}
  }

  Future<void> setAudioOutput(AudioOutputMode mode) async {
    _currentOutput = mode;
    try {
      await _methodChannel.invokeMethod<void>('setRoute', {
        'route': mode.nativeValue,
      });
    } catch (_) {}
  }

  Future<void> stopCallAudio() async {
    _running = false;
    _statsTimer?.cancel();
    _statsTimer = null;
    await _micSub?.cancel();
    _micSub = null;
    _micLevel = 0.0;
    _peerLevel = 0.0;
    try {
      await _methodChannel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  Future<void> dispose() async {
    await stopRingtone();
    await stopCallAudio();
    await _ringtonePlayer.dispose();
  }
}
