import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

enum AudioOutputMode {
  speaker,
  earpiece,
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
}

/// Offline LAN WebRTC engine for full-duplex live phone calls.
/// Uses `iceServers: []` so media connects directly across the local hotspot
/// with zero internet / STUN / TURN servers required.
class WebRtcCallService {
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  final List<RTCIceCandidate> _pendingRemoteIce = [];
  bool _remoteDescriptionSet = false;

  final AudioPlayer _ringtonePlayer = AudioPlayer();

  void Function(Map<String, dynamic> icePayload)? onLocalIceCandidate;
  void Function(RTCPeerConnectionState state)? onConnectionStateChanged;

  /// Strictly offline LAN configuration: host ICE candidates only.
  static const Map<String, dynamic> _offlineRtcConfig = {
    'iceServers': <Map<String, dynamic>>[],
    'sdpSemantics': 'unified-plan',
  };

  static const Map<String, dynamic> _audioMediaConstraints = {
    'audio': {
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
    },
    'video': false,
  };

  Future<void> startRingtone() async {
    try {
      await _ringtonePlayer.setReleaseMode(ReleaseMode.loop);
      await _ringtonePlayer.play(AssetSource('sounds/ringtone.wav'));
    } catch (_) {}
  }

  Future<void> stopRingtone() async {
    try {
      await _ringtonePlayer.stop();
    } catch (_) {}
  }

  Future<void> _ensurePeerConnection() async {
    if (_peerConnection != null) return;

    _pendingRemoteIce.clear();
    _remoteDescriptionSet = false;

    final pc = await createPeerConnection(_offlineRtcConfig);
    _peerConnection = pc;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
      onLocalIceCandidate?.call({
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      onConnectionStateChanged?.call(state);
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
      }
    };

    _localStream = await navigator.mediaDevices.getUserMedia(
      _audioMediaConstraints,
    );
    for (final track in _localStream!.getAudioTracks()) {
      await pc.addTrack(track, _localStream!);
    }
  }

  /// Caller creates an audio-only SDP offer after peer accepts the call.
  Future<Map<String, dynamic>> createOffer() async {
    await _ensurePeerConnection();
    final offer = await _peerConnection!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    await _peerConnection!.setLocalDescription(offer);
    return {
      'sdp': offer.sdp,
      'type': offer.type,
    };
  }

  /// Callee accepts remote SDP offer and returns its SDP answer.
  Future<Map<String, dynamic>> handleOfferAndCreateAnswer(
    Map<String, dynamic> offerPayload,
  ) async {
    await _ensurePeerConnection();
    final remoteDesc = RTCSessionDescription(
      offerPayload['sdp'] as String?,
      offerPayload['type'] as String?,
    );
    await _peerConnection!.setRemoteDescription(remoteDesc);
    _remoteDescriptionSet = true;
    await _flushPendingIce();

    final answer = await _peerConnection!.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    await _peerConnection!.setLocalDescription(answer);
    return {
      'sdp': answer.sdp,
      'type': answer.type,
    };
  }

  /// Caller applies remote SDP answer to complete audio handshake.
  Future<void> handleAnswer(Map<String, dynamic> answerPayload) async {
    if (_peerConnection == null) return;
    final remoteDesc = RTCSessionDescription(
      answerPayload['sdp'] as String?,
      answerPayload['type'] as String?,
    );
    await _peerConnection!.setRemoteDescription(remoteDesc);
    _remoteDescriptionSet = true;
    await _flushPendingIce();
  }

  /// Adds remote LAN ICE candidate (buffered until remote SDP is applied).
  Future<void> addRemoteIceCandidate(Map<String, dynamic> icePayload) async {
    final candidate = RTCIceCandidate(
      icePayload['candidate'] as String?,
      icePayload['sdpMid'] as String?,
      icePayload['sdpMLineIndex'] as int?,
    );
    if (_peerConnection == null || !_remoteDescriptionSet) {
      _pendingRemoteIce.add(candidate);
      return;
    }
    try {
      await _peerConnection!.addCandidate(candidate);
    } catch (_) {}
  }

  Future<void> _flushPendingIce() async {
    if (_peerConnection == null) return;
    for (final c in _pendingRemoteIce) {
      try {
        await _peerConnection!.addCandidate(c);
      } catch (_) {}
    }
    _pendingRemoteIce.clear();
  }

  void setMuted(bool muted) {
    final stream = _localStream;
    if (stream == null) return;
    for (final track in stream.getAudioTracks()) {
      track.enabled = !muted;
    }
  }

  Future<void> setAudioOutput(AudioOutputMode mode) async {
    try {
      switch (mode) {
        case AudioOutputMode.speaker:
          await Helper.setSpeakerphoneOn(true);
          break;
        case AudioOutputMode.earpiece:
          await Helper.setSpeakerphoneOn(false);
          break;
        case AudioOutputMode.bluetooth:
          await Helper.setSpeakerphoneOn(false);
          final devices = await Helper.enumerateDevices('audiooutput');
          for (final device in devices) {
            final lower = device.label.toLowerCase();
            if (lower.contains('bluetooth') ||
                lower.contains('headset') ||
                lower.contains('airpods')) {
              await Helper.selectAudioOutput(device.deviceId);
              break;
            }
          }
          break;
      }
    } catch (_) {}
  }

  Future<void> closeCall() async {
    await stopRingtone();
    _pendingRemoteIce.clear();
    _remoteDescriptionSet = false;

    try {
      if (_localStream != null) {
        for (final track in _localStream!.getTracks()) {
          await track.stop();
        }
        await _localStream!.dispose();
      }
    } catch (_) {}
    _localStream = null;

    try {
      await _remoteStream?.dispose();
    } catch (_) {}
    _remoteStream = null;

    try {
      await _peerConnection?.close();
      await _peerConnection?.dispose();
    } catch (_) {}
    _peerConnection = null;
  }

  Future<void> dispose() async {
    await closeCall();
    await _ringtonePlayer.dispose();
  }
}
