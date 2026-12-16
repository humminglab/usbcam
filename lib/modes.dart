import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';

int _area(UvcCameraMode m) => m.width * m.height;
bool _mjpeg(UvcCameraMode m) => m.formatName == 'MJPEG';

/// Smallest first; MJPEG before other formats at the same size; higher fps first.
List<UvcCameraMode> sortModes(List<UvcCameraMode> modes) => [...modes]
  ..sort((a, b) {
    final byArea = _area(a).compareTo(_area(b));
    if (byArea != 0) return byArea;
    if (_mjpeg(a) != _mjpeg(b)) return _mjpeg(a) ? -1 : 1;
    return b.fps.compareTo(a.fps);
  });

/// Saved choice if the camera still reports it, else 640x480 MJPEG, else the smallest mode.
UvcCameraMode? pickDefaultMode(List<UvcCameraMode> modes, String? savedLabel) {
  final sorted = sortModes(modes);
  if (sorted.isEmpty) return null;
  for (final m in sorted) {
    if (m.label == savedLabel) return m;
  }
  for (final m in sorted) {
    if (_mjpeg(m) && m.width == 640 && m.height == 480) return m;
  }
  return sorted.first;
}

/// The largest mode strictly smaller than [current] (MJPEG preferred), or null.
UvcCameraMode? nextLowerMode(List<UvcCameraMode> modes, UvcCameraMode current) {
  final smaller = sortModes(modes).where((m) => _area(m) < _area(current));
  if (smaller.isEmpty) return null;
  final topArea = _area(smaller.last);
  final top = smaller.where((m) => _area(m) == topArea);
  return top.firstWhere(_mjpeg, orElse: () => top.first);
}
