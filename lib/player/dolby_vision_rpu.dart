import 'dart:ffi';
import 'dart:typed_data';

// One synchronous call per RPU. Dart owns both buffers and pins them for the
// duration of the leaf call. Native code only sees the HEVC UNSPEC62 NAL.
@Native<Size Function(Pointer<Uint8>, Size, Pointer<Uint8>)>(
  symbol: 'jellume_dovi_profile81',
  isLeaf: true,
)
external int _convert(Pointer<Uint8> input, int length, Pointer<Uint8> output);

/// Convert a Profile 7 RPU with libdovi. The relay keeps original MKV offsets,
/// so the result must fit in the space occupied by this NAL.
Uint8List profile81Rpu(Uint8List nal) {
  if (nal.length < 25 || nal.length > 8192) throw const FormatException();
  final output = Uint8List(nal.length);
  final int size;
  try {
    size = _convert(nal.address, nal.length, output.address);
  } on ArgumentError {
    // A missing native asset must not terminate playback or trigger transcoding.
    throw const FormatException();
  }
  if (size <= 0 || size > output.length) throw const FormatException();
  return Uint8List.sublistView(output, 0, size);
}
