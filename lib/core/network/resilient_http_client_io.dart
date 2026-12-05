import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart';
import 'package:http/io_client.dart';

class _CachedResolution {
  _CachedResolution(this.addresses, this.expiresAt);
  final List<InternetAddress> addresses;
  final DateTime expiresAt;

  bool get isValid => DateTime.now().isBefore(expiresAt);
}

class _ResilientDnsResolver {
  final Map<String, _CachedResolution> _cache = {};
  HttpClient? _dohClient;

  HttpClient _getDohClient() {
    return _dohClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
  }

  Future<List<InternetAddress>> _resolveViaDoh(String host) async {
    final endpoints = [
      Uri.https('1.1.1.1', '/dns-query', {'name': host, 'type': 'A'}),
      Uri.https('8.8.8.8', '/resolve', {'name': host, 'type': 'A'}),
    ];

    final client = _getDohClient();
    for (final endpoint in endpoints) {
      try {
        final req = await client.getUrl(endpoint);
        req.headers.set('accept', 'application/dns-json');
        final res = await req.close().timeout(const Duration(seconds: 5));
        if (res.statusCode != 200) continue;

        final body = await res.transform(utf8.decoder).join();
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) continue;

        final answers = decoded['Answer'];
        if (answers is! List) continue;

        final ips = <InternetAddress>[];
        for (final item in answers) {
          if (item is Map<String, dynamic> && item['type'] == 1) {
            final data = item['data']?.toString().trim();
            if (data != null) {
              final parsed = InternetAddress.tryParse(data);
              if (parsed != null) ips.add(parsed);
            }
          }
        }
        if (ips.isNotEmpty) return ips;
      } catch (_) {
        // Try next DoH endpoint.
      }
    }
    return const [];
  }

  Future<List<InternetAddress>> resolveHost(String host) async {
    final directIp = InternetAddress.tryParse(host);
    if (directIp != null) return [directIp];

    final cached = _cache[host];
    if (cached != null && cached.isValid) {
      return cached.addresses;
    }

    List<InternetAddress> addresses = const [];
    try {
      addresses = await InternetAddress.lookup(
        host,
        type: InternetAddressType.IPv4,
      ).timeout(const Duration(seconds: 4));
    } catch (_) {
      // Fall through to DoH / fallback lookup.
    }

    if (addresses.isEmpty) {
      final dohAddresses = await _resolveViaDoh(host);
      if (dohAddresses.isNotEmpty) {
        addresses = dohAddresses;
      }
    }

    if (addresses.isEmpty) {
      addresses = await InternetAddress.lookup(host);
    }

    if (addresses.isNotEmpty) {
      _cache[host] = _CachedResolution(
        addresses,
        DateTime.now().add(const Duration(minutes: 10)),
      );
    }

    return addresses;
  }

  HttpClient configureClient(HttpClient inner) {
    inner.connectionTimeout = const Duration(seconds: 15);
    inner.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      final targetHost = proxyHost ?? uri.host;
      final targetPort = proxyPort ??
          (uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80));

      final addresses = await resolveHost(targetHost);
      final target = addresses.isNotEmpty ? addresses.first : targetHost;
      final task = await Socket.startConnect(target, targetPort);

      if (uri.scheme == 'https' && proxyHost == null) {
        return ConnectionTask.fromSocket(
          task.socket.then(
            (socket) => SecureSocket.secure(socket, host: uri.host),
          ),
          task.cancel,
        );
      }
      return task;
    };
    return inner;
  }
}

final _sharedResolver = _ResilientDnsResolver();

class _ResilientHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    return _sharedResolver.configureClient(client);
  }
}

/// Installs global `HttpOverrides` so WebSockets, Google Fonts, and Supabase
/// benefit from IPv4-first + DoH DNS fallback on mobile networks.
void installResilientHttpOverrides() {
  // Initialize the internal DoH client before overriding global HttpOverrides.
  _sharedResolver._getDohClient();
  HttpOverrides.global = _ResilientHttpOverrides();
}

/// Creates an IO HTTP client resilient to mobile DNS and IPv6 issues.
Client? createResilientHttpClient() {
  return IOClient(_sharedResolver.configureClient(HttpClient()));
}
