import 'package:http/http.dart';

/// No-op on web/non-IO platforms.
void installResilientHttpOverrides() {}

/// Web/non-IO stub uses default browser fetch client.
Client? createResilientHttpClient() => null;
