import 'dart:async';
import 'dart:io';

// тело каждого ответа дочитываем до конца, иначе следующий GET прочитает хвост предыдущего
class HttpProbeResponseReader {
  HttpProbeResponseReader(Stream<List<int>> socket) {
    _sub = socket.listen(
      (data) {
        _buffer.addAll(data);
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      onError: (Object e) {
        _error = e;
        _wake();
      },
      cancelOnError: false,
    );
  }

  static const _maxHeaderBytes = 64 * 1024;
  static const _maxChunkLineBytes = 8 * 1024;

  late final StreamSubscription<List<int>> _sub;
  final List<int> _buffer = [];
  bool _done = false;
  Object? _error;
  Completer<void>? _waiter;

  void _wake() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _more(DateTime deadline) {
    if (_error != null) throw _error!;
    if (_done) throw const SocketException('connection closed by peer');
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) throw TimeoutException('read');
    return (_waiter ??= Completer<void>()).future.timeout(left);
  }

  // после CONNECT по сокету пойдёт TLS, лишний байт читать нельзя
  Future<({int status, bool closing})> readResponse(
    DateTime deadline, {
    bool headOnly = false,
  }) async {
    final head = await _readDelimited(deadline, header: true);

    final lines = head.split('\r\n');
    final status = _parseStatus(lines.isEmpty ? '' : lines.first);
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final i = line.indexOf(':');
      if (i > 0) {
        headers[line.substring(0, i).trim().toLowerCase()] = line
            .substring(i + 1)
            .trim();
      }
    }
    final closing = (headers['connection'] ?? '').toLowerCase().contains(
      'close',
    );

    if (status >= 100 && status < 200) {
      return readResponse(deadline, headOnly: headOnly);
    }
    if (headOnly || status == 204 || status == 304) {
      return (status: status, closing: closing);
    }

    final chunked = (headers['transfer-encoding'] ?? '').toLowerCase().contains(
      'chunked',
    );
    if (chunked) {
      await _drainChunked(deadline);
    } else {
      final length = int.tryParse(headers['content-length'] ?? '');
      if (length != null) {
        await _drainExactly(length, deadline);
      } else if (closing) {
        while (!_done) {
          _buffer.clear();
          await _more(deadline);
        }
        _buffer.clear();
        if (_error case final error?) throw error;
      }
    }
    return (status: status, closing: closing);
  }

  Future<void> _drainExactly(int count, DateTime deadline) async {
    if (count < 0) throw const FormatException('Negative HTTP body length');
    var remaining = count;
    while (_buffer.length < remaining) {
      remaining -= _buffer.length;
      _buffer.clear();
      await _more(deadline);
    }
    _buffer.removeRange(0, remaining);
  }

  Future<void> _drainChunked(DateTime deadline) async {
    while (true) {
      final sizeLine = await _readDelimited(deadline);
      final size = int.tryParse(sizeLine.split(';').first.trim(), radix: 16);
      if (size == null || size < 0) {
        throw const FormatException('Invalid HTTP chunk size');
      }
      if (size == 0) {
        while ((await _readDelimited(deadline)).isNotEmpty) {}
        return;
      }
      await _drainExactly(size, deadline);
      await _drainExactly(2, deadline);
    }
  }

  Future<String> _readDelimited(
    DateTime deadline, {
    bool header = false,
  }) async {
    final delimiterLength = header ? 4 : 2;
    final limit = header ? _maxHeaderBytes : _maxChunkLineBytes;
    var start = 0;
    while (true) {
      final last = _buffer.length - delimiterLength;
      for (var i = start; i <= last && i <= limit; i++) {
        if (_buffer[i] != 13 || _buffer[i + 1] != 10) continue;
        if (header && (_buffer[i + 2] != 13 || _buffer[i + 3] != 10)) {
          continue;
        }
        final value = String.fromCharCodes(_buffer.getRange(0, i));
        _buffer.removeRange(0, i + delimiterLength);
        return value;
      }
      if (last >= limit) {
        throw const FormatException('HTTP response metadata too large');
      }
      start = last < 0 ? 0 : last + 1;
      await _more(deadline);
    }
  }

  static int _parseStatus(String line) {
    final parts = line.split(' ');
    if (parts.length < 2) return 0;
    return int.tryParse(parts[1]) ?? 0;
  }

  Future<void> cancel() async {
    try {
      await _sub.cancel();
    } catch (_) {}
  }
}
