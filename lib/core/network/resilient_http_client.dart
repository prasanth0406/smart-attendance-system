import 'package:http/http.dart';

import 'resilient_http_client_stub.dart'
    if (dart.library.io) 'resilient_http_client_io.dart' as impl;

/// Installs platform HTTP overrides resilient to mobile DNS and IPv6 issues.
void installResilientHttpOverrides() => impl.installResilientHttpOverrides();

/// Creates an HTTP client resilient to mobile DNS and IPv6 issues.
Client? createResilientHttpClient() => impl.createResilientHttpClient();
