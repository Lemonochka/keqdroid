import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/http_probe_response_reader.dart';

void main() {
  late DateTime deadline;

  setUp(() => deadline = DateTime.now().add(const Duration(seconds: 5)));

  HttpProbeResponseReader reader(Iterable<List<int>> chunks) {
    final result = HttpProbeResponseReader(Stream.fromIterable(chunks));
    addTearDown(result.cancel);
    return result;
  }

  test('preserves the next response after a fixed-length body', () async {
    final input = reader([
      ascii.encode('HTTP/1.1 200 OK\r\nContent-Length: 16384\r\n\r'),
      [10, ...Uint8List(8192)],
      [...Uint8List(8192), ...ascii.encode('HTTP/1.1 204 No Content\r\n\r\n')],
    ]);

    expect(await input.readResponse(deadline), (status: 200, closing: false));
    expect(await input.readResponse(deadline), (status: 204, closing: false));
  });

  test('preserves the next response after chunks and trailers', () async {
    final input = reader([
      ascii.encode('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n'),
      ascii.encode('4;x=1\r'),
      ascii.encode('\nbo'),
      ascii.encode('dy\r\n0\r\nX-Trailer: value\r\n\r'),
      ascii.encode('\nHTTP/1.1 204 No Content\r\n\r\n'),
    ]);

    expect(await input.readResponse(deadline), (status: 200, closing: false));
    expect(await input.readResponse(deadline), (status: 204, closing: false));
  });

  test('drains a body delimited by connection close', () async {
    final input = reader([
      ascii.encode('HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n'),
      Uint8List(8192),
      Uint8List(8192),
    ]);

    expect(await input.readResponse(deadline), (status: 200, closing: true));
  });

  test('rejects an oversized response header', () async {
    final input = reader([
      ascii.encode('HTTP/1.1 204 No Content\r\nX-Large: '),
      List.filled(64 * 1024, 65),
      ascii.encode('\r\n\r\n'),
    ]);

    await expectLater(input.readResponse(deadline), throwsFormatException);
  });

  test('rejects an oversized chunk size line', () async {
    final input = reader([
      ascii.encode('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0;'),
      List.filled(8 * 1024, 65),
      ascii.encode('\r\n\r\n'),
    ]);

    await expectLater(input.readResponse(deadline), throwsFormatException);
  });
}
