import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:network_info_plus/network_info_plus.dart';

import 'local_server.dart';

class DiscoveredHost {
  final String ip;
  final int port;
  final String hostName;
  final String roomId;
  final String method;
  final int latencyMs;

  const DiscoveredHost({
    required this.ip,
    required this.port,
    required this.hostName,
    required this.roomId,
    required this.method,
    required this.latencyMs,
  });

  String get wsUrl => 'ws://$ip:$port/ws';
}

class ParsedEndpoint {
  final String ip;
  final int port;

  const ParsedEndpoint({required this.ip, required this.port});

  String get wsUrl => 'ws://$ip:$port/ws';
}

/// 3-Layer Offline Hotspot Discovery:
///   1. Wi-Fi Gateway Auto-Probe (works even when iOS blocks broadcasts)
///   2. UDP Broadcast Beacon Listener (handles reverse-direction hosting)
///   3. QR Code & Manual IP parser
class LanDiscoveryService {
  final NetworkInfo _networkInfo = NetworkInfo();

  /// Returns the best local IPv4 address for sharing via QR code or display.
  Future<String?> getBestLocalIp() async {
    try {
      final wifiIp = await _networkInfo.getWifiIP();
      if (wifiIp != null && _isValidPrivateIpv4(wifiIp)) {
        return wifiIp;
      }
    } catch (_) {}

    final all = await getAllLocalIpv4s();
    if (all.isEmpty) return null;
    // Prefer common hotspot/Wi-Fi subnets (172.20.10.x iOS, 192.168.x.x Android).
    for (final ip in all) {
      if (ip.startsWith('172.20.10.') || ip.startsWith('192.168.')) {
        return ip;
      }
    }
    return all.first;
  }

  Future<List<String>> getAllLocalIpv4s() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (_isValidPrivateIpv4(addr.address)) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return ips;
  }

  /// Runs Layer 1 (Gateway Auto-Probe) and Layer 2 (UDP Broadcast) in parallel.
  Future<List<DiscoveredHost>> discoverHosts({
    int port = LocalLinkServer.defaultPort,
  }) async {
    final found = <String, DiscoveredHost>{};
    final localIps = (await getAllLocalIpv4s()).toSet();

    final candidates = <String>{
      '172.20.10.1', // iPhone Personal Hotspot gateway
      '192.168.43.1', // Classic Android Hotspot gateway
      '192.168.137.1', // Windows / some Android hotspots
      '192.168.49.1', // Wi-Fi Direct / P2P group owner
    };

    try {
      final gateway = await _networkInfo.getWifiGatewayIP();
      if (gateway != null && _isValidPrivateIpv4(gateway)) {
        candidates.add(gateway);
      }
    } catch (_) {}

    // Add `.1` gateway of every local subnet this phone is attached to.
    for (final ip in localIps) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        candidates.add('${parts[0]}.${parts[1]}.${parts[2]}.1');
      }
    }

    // Remove own local IPs so we don't discover ourselves.
    candidates.removeAll(localIps);

    // Run Gateway probes and UDP beacon listener concurrently.
    await Future.wait([
      Future.wait(
        candidates.map((ip) async {
          final host = await probeHost(ip, port: port, method: 'Gateway Probe');
          if (host != null) {
            found['${host.ip}:${host.port}'] = host;
          }
        }),
      ),
      _listenUdpBeacons(
        duration: const Duration(milliseconds: 2200),
        excludeIps: localIps,
        onFound: (host) {
          found.putIfAbsent('${host.ip}:${host.port}', () => host);
        },
      ),
    ]);

    final results = found.values.toList()
      ..sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
    return results;
  }

  /// Directly checks `http://<ip>:<port>/health` to confirm a LocalLink host.
  Future<DiscoveredHost?> probeHost(
    String ip, {
    int port = LocalLinkServer.defaultPort,
    String method = 'Direct Probe',
    Duration timeout = const Duration(milliseconds: 750),
  }) async {
    final sw = Stopwatch()..start();
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client
          .getUrl(Uri.parse('http://$ip:$port/health'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) return null;

      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['app'] != 'locallink') return null;

      sw.stop();
      return DiscoveredHost(
        ip: ip,
        port: (decoded['port'] as int?) ?? port,
        hostName: (decoded['hostName'] as String?) ?? 'LocalLink Host',
        roomId: (decoded['roomId'] as String?) ?? 'room-1',
        method: method,
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _listenUdpBeacons({
    required Duration duration,
    required Set<String> excludeIps,
    required void Function(DiscoveredHost host) onFound,
  }) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        LocalLinkServer.discoveryUdpPort,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;

      final completer = Completer<void>();
      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        final senderIp = dg.address.address;
        if (excludeIps.contains(senderIp)) return;

        try {
          final decoded = jsonDecode(utf8.decode(dg.data));
          if (decoded is Map<String, dynamic> && decoded['app'] == 'locallink') {
            onFound(DiscoveredHost(
              ip: senderIp,
              port: (decoded['port'] as int?) ?? LocalLinkServer.defaultPort,
              hostName: (decoded['hostName'] as String?) ?? 'LocalLink Host',
              roomId: (decoded['roomId'] as String?) ?? 'room-1',
              method: 'LAN Beacon',
              latencyMs: 10,
            ));
          }
        } catch (_) {}
      });

      Timer(duration, () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;
      await sub.cancel();
    } catch (_) {
      // Safe fallback when UDP listen port is unavailable.
    } finally {
      socket?.close();
    }
  }

  /// Layer 3 parser for QR codes (`locallink://ip:port`) or manual IP strings.
  static ParsedEndpoint? parseEndpoint(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.contains('://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null && uri.host.isNotEmpty) {
        return ParsedEndpoint(
          ip: uri.host,
          port: uri.hasPort ? uri.port : LocalLinkServer.defaultPort,
        );
      }
    }

    final parts = trimmed.split(':');
    final host = parts[0].trim();
    if (host.isEmpty) return null;
    final port = parts.length > 1
        ? (int.tryParse(parts[1].trim()) ?? LocalLinkServer.defaultPort)
        : LocalLinkServer.defaultPort;
    return ParsedEndpoint(ip: host, port: port);
  }

  static String buildQrPayload(String ip, int port) => 'locallink://$ip:$port';

  static bool _isValidPrivateIpv4(String ip) {
    if (ip == '0.0.0.0' || ip.startsWith('127.') || ip.startsWith('169.254.')) {
      return false;
    }
    return InternetAddress.tryParse(ip)?.type == InternetAddressType.IPv4;
  }
}
