// RFC 3492, кодируем каждую метку домена отдельно
const int _base = 36;
const int _tMin = 1;
const int _tMax = 26;
const int _skew = 38;
const int _damp = 700;
const int _initialBias = 72;
const int _initialN = 128;

bool _isAscii(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) >= 0x80) return false;
  }
  return true;
}

int _adaptBias(int delta, int numPoints, bool firstTime) {
  var d = firstTime ? delta ~/ _damp : delta >> 1;
  d += d ~/ numPoints;
  var k = 0;
  while (d > ((_base - _tMin) * _tMax) ~/ 2) {
    d ~/= _base - _tMin;
    k += _base;
  }
  return k + (((_base - _tMin + 1) * d) ~/ (d + _skew));
}

int _encodeDigit(int d) => d + 22 + 75 * (d < 26 ? 1 : 0);

String _encodePunycodeLabel(String label) {
  final codePoints = label.runes.toList(growable: false);
  final out = StringBuffer();

  var basicCount = 0;
  for (final cp in codePoints) {
    if (cp < 0x80) {
      out.writeCharCode(cp);
      basicCount++;
    }
  }

  var handled = basicCount;
  if (basicCount > 0) {
    out.writeCharCode(0x2D); // '-'
  }

  var n = _initialN;
  var delta = 0;
  var bias = _initialBias;

  while (handled < codePoints.length) {
    var m = 0x10FFFF + 1;
    for (final cp in codePoints) {
      if (cp >= n && cp < m) m = cp;
    }

    delta += (m - n) * (handled + 1);
    n = m;

    for (final cp in codePoints) {
      if (cp < n) {
        delta++;
      } else if (cp == n) {
        var q = delta;
        for (var k = _base; ; k += _base) {
          final t = k <= bias
              ? _tMin
              : (k >= bias + _tMax ? _tMax : k - bias);
          if (q < t) break;
          out.writeCharCode(_encodeDigit(t + ((q - t) % (_base - t))));
          q = (q - t) ~/ (_base - t);
        }
        out.writeCharCode(_encodeDigit(q));
        bias = _adaptBias(delta, handled + 1, handled == basicCount);
        delta = 0;
        handled++;
      }
    }

    delta++;
    n++;
  }

  return out.toString();
}

String encodeDomainToAscii(String domain) {
  final trimmed = domain.trim();
  if (trimmed.isEmpty) return trimmed;
  if (_isAscii(trimmed)) return trimmed.toLowerCase();

  final normalizedDots = trimmed
      .toLowerCase()
      .replaceAll('\u3002', '.')
      .replaceAll('\uFF0E', '.')
      .replaceAll('\uFF61', '.');
  final labels = normalizedDots.split('.');
  final out = <String>[];
  for (final label in labels) {
    if (label.isEmpty || _isAscii(label)) {
      out.add(label);
    } else {
      if (label.length > 126) return '';
      final ascii = 'xn--${_encodePunycodeLabel(label)}';
      if (ascii.length > 63) return '';
      out.add(ascii);
    }
  }
  return out.join('.');
}
