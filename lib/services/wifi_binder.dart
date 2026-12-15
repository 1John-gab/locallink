import 'dart:io';
import 'package:flutter/services.dart';

/// Binds the app process network traffic to Wi-Fi on Android so the OS
/// still routes sockets over an offline hotspot that reports "No Internet".
/// Safely no-ops on iOS and in unit tests.
class WifiBinder {
  static const MethodChannel _channel = MethodChannel('com.locallink/network');

  static Future<bool> bindToWifi() async {
    if (!Platform.isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>('bindToWifi');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> unbindWifi() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('unbindWifi');
    } catch (_) {}
  }
}
