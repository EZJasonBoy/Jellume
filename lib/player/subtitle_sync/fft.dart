part of 'engine.dart';

// Real-valued circular cross-correlation. The caller pads the reference
// by the entire lag range so no wrapped sample contributes to a valid lag.
// Pack the two speech tracks into one complex transform.
void _correlate(Float64List x, Float64List y) {
  _fft(x, y, false);
  final n = x.length;
  for (var k = 0; k <= n ~/ 2; k++) {
    final j = (n - k) % n;
    // X[k]=(Z[k]+conj(Z[-k]))/2, Y[k]=(Z[k]-conj(Z[-k]))/2i.
    final a = (x[k] + x[j]) * .5;
    final b = (y[k] - y[j]) * .5;
    final c = (y[k] + y[j]) * .5;
    final d = (x[j] - x[k]) * .5;
    x[k] = x[j] = (a * c + b * d) / n;
    y[k] = (a * d - b * c) / n;
    y[j] = -y[k];
  }
  _fft(x, y, true);
}

void _fft(Float64List x, Float64List y, bool inverse) {
  final n = x.length;
  for (int i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    while ((j & bit) != 0) {
      j ^= bit;
      bit >>= 1;
    }
    j |= bit;
    if (i < j) {
      final a = x[i], b = y[i];
      x[i] = x[j];
      y[i] = y[j];
      x[j] = a;
      y[j] = b;
    }
  }
  for (var half = 1; half < n; half *= 2) {
    final angle = (inverse ? pi : -pi) / half;
    final re = cos(angle), im = sin(angle);
    var wr = 1.0, wi = 0.0;
    for (var k = 0; k < half; k++) {
      for (var i = k; i < n; i += half * 2) {
        final j = i + half;
        final a = wr * x[j] - wi * y[j], b = wr * y[j] + wi * x[j];
        x[j] = x[i] - a;
        y[j] = y[i] - b;
        x[i] += a;
        y[i] += b;
      }
      final next = wr * re - wi * im;
      wi = wr * im + wi * re;
      wr = next;
    }
  }
}
