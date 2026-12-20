// Only staged into the disposable Android QA package and imported by tests.
import 'dart:io';

class StandTrust extends HttpOverrides {
  StandTrust(this.pem, this.endpoint);
  final String pem;
  final Uri endpoint;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((uri) =>
            uri.host == endpoint.host && uri.port == endpoint.port
            ? 'DIRECT'
            : HttpClient.findProxyFromEnvironment(uri))
        ..badCertificateCallback = (cert, host, port) =>
            host == endpoint.host &&
            port == endpoint.port &&
            cert.pem.trim() == pem.trim();
}
