import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/foundation.dart';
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

class CallAudioStats {
  final String iceState;
  final int bytesSent;
  final int bytesReceived;

  const CallAudioStats({
    required this.iceState,
    required this.bytesSent,
    required this.bytesReceived,
  });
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
  AudioOutputMode _currentOutput = AudioOutputMode.speaker;
  String _iceStateLabel = 'new';

  final ap.AudioPlayer _ringtonePlayer = ap.AudioPlayer();
  Timer? _statsTimer;

  void Function(Map<String, dynamic> icePayload)? onLocalIceCandidate;
  void Function(RTCPeerConnectionState state)? onConnectionStateChanged;
  void Function(RTCIceConnectionState state)? onIceConnectionStateChanged;
  void Function(CallAudioStats stats)? onStatsUpdated;

  /// Strictly offline LAN configuration: host ICE candidates only.
  static const Map<String, dynamic> _offlineRtcConfig = {
    'iceServers': <Map<String, dynamic>>[],
    'sdpSemantics': 'unified-plan',
  };

  /// Native Android/iOS SDP constraints for audio-only live calls.
  static const Map<String, dynamic> _sdpConstraints = {
    'mandatory': {
      'OfferToReceiveAudio': true,
      'OfferToReceiveVideo': false,
    },
    'optional': <Map<String, dynamic>>[],
  };

  /// Native audio capture constraints (hardware AEC/NS/AGC enabled by default).
  static const Map<String, dynamic> _audioMediaConstraints = {
    'audio': true,
    'video': false,
  };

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

  /// Configures Android AudioManager and iOS AVAudioSession for two-way VoIP
  /// BEFORE opening the microphone or WebRTC peer connection.
  Future<void> prepareAudioForCall({
    AudioOutputMode output = AudioOutputMode.speaker,
  }) async {
    _currentOutput = output;
    await stopRingtone();
    if (kIsWeb) return;

    try {
      if (Platform.isAndroid) {
        await Helper.setAndroidAudioConfiguration(
          AndroidAudioConfiguration(
            manageAudioFocus: true,
            androidAudioMode: AndroidAudioMode.inCommunication,
            androidAudioFocusMode: AndroidAudioFocusMode.gain,
            androidAudioStreamType: AndroidAudioStreamType.voiceCall,
            androidAudioAttributesUsageType:
                AndroidAudioAttributesUsageType.voiceCommunication,
            androidAudioAttributesContentType:
                AndroidAudioAttributesContentType.speech,
            forceHandleAudioRouting: true,
          ),
        );
      } else if (Platform.isIOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playAndRecord,
            appleAudioCategoryOptions: {
              AppleAudioCategoryOption.allowBluetooth,
              AppleAudioCategoryOption.allowBluetoothA2DP,
              if (output == AudioOutputMode.speaker)
                AppleAudioCategoryOption.defaultToSpeaker,
            },
            appleAudioMode: AppleAudioMode.voiceChat,
          ),
        );
        await Helper.ensureAudioSession();
      }
    } catch (_) {}
  }

  Future<void> _ensurePeerConnection() async {
    if (_peerConnection != null) return;

    await prepareAudioForCall(output: _currentOutput);
    _remoteDescriptionSet = false;
    _iceStateLabel = 'new';

    final pc = await createPeerConnection(_offlineRtcConfig);
    _peerConnection = pc;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
      onLocalIceCandidate?.call({
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
        if (candidate.usernameFragment != null)
          'usernameFragment': candidate.usernameFragment,
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      onConnectionStateChanged?.call(state);
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      _iceStateLabel = _shortIceState(state);
      onIceConnectionStateChanged?.call(state);
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        // Re-lock audio session & speakerphone after native ADM starts.
        Future<void>.delayed(const Duration(milliseconds: 250), () async {
          if (_peerConnection == null) return;
          if (!kIsWeb && Platform.isIOS) {
            try {
              await Helper.ensureAudioSession();
            } catch (_) {}
          }
          await setAudioOutput(_currentOutput);
        });
      }
    };

    pc.onTrack = (RTCTrackEvent event) async {
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
      }
      if (event.track.kind == 'audio') {
        event.track.enabled = true;
        try {
          await Helper.setVolume(1.0, event.track);
          if (!kIsWeb && Platform.isIOS) {
            await Helper.ensureAudioSession();
          }
          await setAudioOutput(_currentOutput);
        } catch (_) {}
      }
    };

    _localStream = await navigator.mediaDevices.getUserMedia(
      _audioMediaConstraints,
    );
    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = true;
      try {
        await Helper.setMicrophoneMute(false, track);
      } catch (_) {}
      await pc.addTrack(track, _localStream!);
    }
    try {
      await Helper.setMicrophoneMuted(false);
    } catch (_) {}

    _startStatsPolling();
  }

  /// Caller creates an audio-only SDP offer after peer accepts the call.
  Future<Map<String, dynamic>> createOffer() async {
    await _ensurePeerConnection();
    final offer = await _peerConnection!.createOffer(_sdpConstraints);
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

    final answer = await _peerConnection!.createAnswer(_sdpConstraints);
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

  /// Adds remote LAN ICE candidate (buffered safely until remote SDP is set).
  Future<void> addRemoteIceCandidate(Map<String, dynamic> icePayload) async {
    final candidate = RTCIceCandidate(
      icePayload['candidate'] as String?,
      icePayload['sdpMid'] as String?,
      icePayload['sdpMLineIndex'] as int?,
      usernameFragment: icePayload['usernameFragment'] as String?,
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
    if (_peerConnection == null || _pendingRemoteIce.isEmpty) return;
    final queued = List<RTCIceCandidate>.from(_pendingRemoteIce);
    _pendingRemoteIce.clear();
    for (final c in queued) {
      try {
        await _peerConnection!.addCandidate(c);
      } catch (_) {}
    }
  }

  Future<void> setMuted(bool muted) async {
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = !muted;
        try {
          await Helper.setMicrophoneMute(muted, track);
        } catch (_) {}
      }
    }
    try {
      await Helper.setMicrophoneMuted(muted);
    } catch (_) {}
  }

  Future<void> setAudioOutput(AudioOutputMode mode) async {
    _currentOutput = mode;
    if (kIsWeb) return;
    try {
      if (Platform.isIOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playAndRecord,
            appleAudioCategoryOptions: {
              AppleAudioCategoryOption.allowBluetooth,
              AppleAudioCategoryOption.allowBluetoothA2DP,
              if (mode == AudioOutputMode.speaker)
                AppleAudioCategoryOption.defaultToSpeaker,
            },
            appleAudioMode: AppleAudioMode.voiceChat,
          ),
        );
      }
      switch (mode) {
        case AudioOutputMode.speaker:
          await Helper.setSpeakerphoneOn(true);
          break;
        case AudioOutputMode.earpiece:
          await Helper.setSpeakerphoneOn(false);
          break;
        case AudioOutputMode.bluetooth:
          await Helper.setSpeakerphoneOnButPreferBluetooth();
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

  void _startStatsPolling() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final pc = _peerConnection;
      if (pc == null) return;
      try {
        final reports = await pc.getStats();
        var sent = 0;
        var recv = 0;
        for (final report in reports) {
          if (report.type == 'outbound-rtp') {
            final bytes = report.values['bytesSent'];
            if (bytes is num) sent += bytes.toInt();
          } else if (report.type == 'inbound-rtp') {
            final bytes = report.values['bytesReceived'];
            if (bytes is num) recv += bytes.toInt();
          }
        }
        onStatsUpdated?.call(
          CallAudioStats(
            iceState: _iceStateLabel,
            bytesSent: sent,
            bytesReceived: recv,
          ),
        );
      } catch (_) {}
    });
  }

  String _shortIceState(RTCIceConnectionState state) {
    return switch (state) {
      RTCIceConnectionState.RTCIceConnectionStateNew => 'new',
      RTCIceConnectionState.RTCIceConnectionStateChecking => 'checking',
      RTCIceConnectionState.RTCIceConnectionStateConnected => 'connected',
      RTCIceConnectionState.RTCIceConnectionStateCompleted => 'connected',
      RTCIceConnectionState.RTCIceConnectionStateFailed => 'failed',
      RTCIceConnectionState.RTCIceConnectionStateDisconnected => 'disconnected',
      RTCIceConnectionState.RTCIceConnectionStateClosed => 'closed',
      RTCIceConnectionState.RTCIceConnectionStateCount => 'unknown',
    };
  }

  Future<void> closeCall() async {
    _statsTimer?.cancel();
    _statsTimer = null;
    await stopRingtone();
    _pendingRemoteIce.clear();
    _remoteDescriptionSet = false;
    _iceStateLabel = 'new';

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

    if (!kIsWeb && Platform.isAndroid) {
      try {
        await Helper.clearAndroidCommunicationDevice();
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    await closeCall();
    await _ringtonePlayer.dispose();
  }
}
