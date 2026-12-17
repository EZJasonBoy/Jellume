import 'dart:io';

Future<void> serveStaticFixture(HttpRequest request, Uri fixture) async {
  if (request.uri.queryParameters['Static'] != 'true') {
    request.response.statusCode = HttpStatus.badRequest;
    return;
  }
  await proxyFixture(request, fixture);
}

Future<void> proxyFixture(HttpRequest request, Uri fixture) async {
  final client = HttpClient();
  try {
    final upstream = await client.openUrl(request.method, fixture);
    final range = request.headers.value('range');
    if (range != null) upstream.headers.set('range', range);
    final response = await upstream.close();
    request.response.statusCode = response.statusCode;
    for (final name in [
      'content-type',
      'content-range',
      'content-length',
      'accept-ranges',
    ]) {
      final value = response.headers.value(name);
      if (value != null) request.response.headers.set(name, value);
    }
    await request.response.addStream(response);
  } finally {
    client.close();
  }
}
