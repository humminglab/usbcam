import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'modes.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(
    MaterialApp(
      title: 'USB 카메라',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      home: const CameraPage(),
    ),
  );
}

const _native = MethodChannel('usbcam');
const _prefMode = 'mode';

enum Phase { connecting, noCamera, permissionDenied, modeFailed, error, previewing }

class CameraPage extends StatefulWidget {
  const CameraPage({super.key});
  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> {
  final _cam = uvcCamera;
  final _zoom = TransformationController();
  StreamSubscription<UvcDeviceEvent>? _events;
  int? _textureId;
  Phase _phase = Phase.connecting;
  String _error = '';
  List<UvcCameraMode> _modes = const [];
  UvcCameraMode? _mode;
  bool _controls = true;
  bool _busy = false;
  bool _again = false;
  Offset _doubleTapAt = Offset.zero;

  @override
  void initState() {
    super.initState();
    _events = _cam.deviceEvents.listen(_onDeviceEvent);
    _connect();
  }

  @override
  void dispose() {
    _events?.cancel();
    _zoom.dispose();
    super.dispose();
  }

  void _onDeviceEvent(UvcDeviceEvent e) {
    if (e.type == UvcDeviceEventType.attached) {
      if (_phase != Phase.previewing) _connect();
    } else if (_cam.openedDeviceId == null || e.device.deviceId == _cam.openedDeviceId) {
      // The plugin closes the device itself right after this handler.
      _native.invokeMethod('keepScreenOn', false);
      setState(() => _phase = Phase.noCamera);
    }
  }

  void _set(Phase phase, [String error = '']) {
    if (phase != Phase.previewing) _native.invokeMethod('keepScreenOn', false);
    if (!mounted) return;
    setState(() {
      _phase = phase;
      _error = error;
    });
  }

  /// Permission -> find camera -> open -> start the saved/default mode.
  Future<void> _connect() async {
    if (_busy) {
      _again = true; // an attach event arrived mid-connect; run once more after
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _connectOnce();
      } while (_again && _phase != Phase.previewing);
    } finally {
      _busy = false;
    }
  }

  Future<void> _connectOnce() async {
    _set(Phase.connecting);
    try {
      // Android 10+ refuses USB permission for video devices without CAMERA.
      if (!await _cam.ensureCameraPermission()) return _set(Phase.permissionDenied);
      final devices = await _cam.listUsbDevices();
      if (devices.isEmpty) {
        // Android sees USB devices, but none has a video-class (0x0E) interface: not a UVC camera.
        final others = await _native.invokeListMethod<String>('usbDevices') ?? const [];
        return _set(Phase.noCamera, others.join('\n'));
      }
      _textureId ??= await _cam.createPreviewTexture();
      await _cam.openUsbDevice(devices.first.deviceId);
      _modes = _cam.supportedModes();
      final saved = (await SharedPreferences.getInstance()).getString(_prefMode);
      final mode = pickDefaultMode(_modes, saved);
      if (mode == null) return _set(Phase.error, '카메라가 지원하는 해상도 정보를 받지 못했습니다.');
      await _start(mode);
    } on PlatformException catch (e) {
      if (e.code == 'permission_denied') return _set(Phase.permissionDenied);
      _set(Phase.error, e.message ?? e.code);
    } on UvcException catch (e) {
      _set(e.code == UvcErrorCode.noDevice ? Phase.noCamera : Phase.error, e.message);
    }
  }

  Future<void> _start(UvcCameraMode mode) async {
    setState(() {
      _phase = Phase.connecting;
      _mode = mode;
    });
    if (_cam.isPreviewing) await _cam.stopPreview();
    final r = await _cam.startPreview(mode);
    if (!r.success) {
      if (r.errorCode == UvcErrorCode.noDevice) return _set(Phase.noCamera);
      return _set(Phase.modeFailed, r.lastError ?? '');
    }
    await _cam.attachPreviewTexture(_textureId!, width: mode.width, height: mode.height);
    (await SharedPreferences.getInstance()).setString(_prefMode, mode.label);
    _native.invokeMethod('keepScreenOn', true);
    _set(Phase.previewing);
  }

  void _transform(UvcPreviewTransform t) {
    _cam.setPreviewTransform(t);
    _zoom.value = Matrix4.identity(); // the frame's shape changed; start from fit
    setState(() {});
  }

  void _toggleZoom() {
    if (_zoom.value.getMaxScaleOnAxis() > 1.01) {
      _zoom.value = Matrix4.identity();
    } else {
      const s = 2.5;
      final p = _doubleTapAt; // keep the tapped point under the finger
      _zoom.value = Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(-p.dx * (s - 1), -p.dy * (s - 1), 0);
    }
  }

  Future<void> _snapshot() async {
    final pic = _cam.takePicture(quality: 95); // full frame, rotated/mirrored like the preview
    final messenger = ScaffoldMessenger.of(context);
    if (pic == null) {
      messenger.showSnackBar(const SnackBar(content: Text('사진을 찍지 못했습니다. 다시 시도하세요.')));
      return;
    }
    String two(int v) => v.toString().padLeft(2, '0');
    final t = DateTime.now();
    final name =
        'usbcam_${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}.jpg';
    try {
      await _native.invokeMethod('saveJpeg', {'bytes': pic.jpegBytes, 'name': name});
      messenger.showSnackBar(
        SnackBar(content: Text('사진을 저장했습니다 (사진/UsbCam/$name)'), duration: const Duration(seconds: 2)),
      );
    } on PlatformException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('사진 저장 실패: ${e.message}')));
    }
  }

  Future<void> _pickMode() async {
    final picked = await showModalBottomSheet<UvcCameraMode>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(
            title: Text('해상도 / 형식', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          for (final m in sortModes(_modes))
            ListTile(
              title: Text('${m.width} × ${m.height}  ${m.formatName}'),
              subtitle: Text('${m.fps} fps'),
              trailing: m == _mode ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, m),
            ),
        ],
      ),
    );
    if (picked != null) await _start(picked);
  }

  @override
  Widget build(BuildContext context) {
    final t = _cam.previewTransform;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_phase == Phase.previewing && _textureId != null && _mode != null)
            GestureDetector(
              onTap: () => setState(() => _controls = !_controls),
              onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
              onDoubleTap: _toggleZoom,
              child: InteractiveViewer(
                transformationController: _zoom,
                maxScale: 8,
                child: SizedBox.expand(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: () {
                        final (w, h) = t.applyToSize(_mode!.width, _mode!.height);
                        return w / h;
                      }(),
                      child: Texture(textureId: _textureId!),
                    ),
                  ),
                ),
              ),
            )
          else
            Center(child: _message()),
          if (_controls && _phase == Phase.previewing) ...[
            Positioned(
              top: 16,
              left: 16,
              child: SafeArea(
                child: FilledButton.tonalIcon(
                  onPressed: _pickMode,
                  icon: const Icon(Icons.aspect_ratio),
                  label: Text('${_mode!.width}×${_mode!.height} ${_mode!.formatName}'),
                ),
              ),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: SafeArea(
                child: ValueListenableBuilder(
                  valueListenable: _zoom,
                  builder: (_, m, _) {
                    final s = m.getMaxScaleOnAxis();
                    return s > 1.01
                        ? FilledButton.tonalIcon(
                            onPressed: () => _zoom.value = Matrix4.identity(),
                            icon: const Icon(Icons.zoom_out_map),
                            label: Text('${s.toStringAsFixed(1)}× → 1×'),
                          )
                        : const SizedBox.shrink();
                  },
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: SafeArea(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _roundButton(
                      Icons.rotate_right,
                      '회전 ${t.rotation}°',
                      () => _transform(t.copyWith(rotation: (t.rotation + 90) % 360)),
                    ),
                    const SizedBox(width: 32),
                    FloatingActionButton.large(
                      onPressed: _snapshot,
                      tooltip: '사진 찍기',
                      child: const Icon(Icons.camera_alt),
                    ),
                    const SizedBox(width: 32),
                    _roundButton(
                      Icons.flip,
                      t.flipHorizontal ? '좌우반전 켬' : '좌우반전',
                      () => _transform(t.copyWith(flipHorizontal: !t.flipHorizontal)),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _roundButton(IconData icon, String label, VoidCallback onPressed) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton.filledTonal(iconSize: 32, onPressed: onPressed, icon: Icon(icon), tooltip: label),
      const SizedBox(height: 4),
      Text(label, style: const TextStyle(shadows: [Shadow(blurRadius: 4)])),
    ],
  );

  Widget _message() {
    final lower = _mode == null ? null : nextLowerMode(_modes, _mode!);
    final (IconData icon, String text, List<Widget> actions) = switch (_phase) {
      Phase.connecting => (Icons.usb, '카메라 연결 중…', <Widget>[const CircularProgressIndicator()]),
      Phase.noCamera => (
        Icons.usb_off,
        _error.isEmpty
            ? 'USB 카메라가 연결되어 있지 않습니다.\n카메라를 꽂으면 자동으로 시작합니다.'
            : 'UVC 카메라를 찾지 못했습니다.\n연결된 USB 장치가 표준 UVC(USB 비디오 클래스) 카메라가 아니어서 이 앱으로 열 수 없습니다.\n\n$_error',
        [OutlinedButton(onPressed: _connect, child: const Text('다시 찾기'))],
      ),
      Phase.permissionDenied => (
        Icons.no_photography,
        '카메라 사용 권한이 거부되었습니다.\n다시 요청하거나, 설정 > 애플리케이션 > USB 카메라 > 권한에서 카메라를 허용하세요.',
        [FilledButton(onPressed: _connect, child: const Text('권한 다시 요청'))],
      ),
      Phase.modeFailed => (
        Icons.broken_image,
        '${_mode!.width}×${_mode!.height} ${_mode!.formatName} 해상도로 카메라를 열지 못했습니다.'
            '${lower == null ? '' : '\n더 낮은 해상도로 시도해 보세요.'}',
        [
          if (lower != null)
            FilledButton(
              onPressed: () => _start(lower),
              child: Text('${lower.width}×${lower.height} ${lower.formatName}로 시도'),
            ),
          OutlinedButton(onPressed: _pickMode, child: const Text('해상도 선택')),
        ],
      ),
      Phase.error => (
        Icons.error_outline,
        '카메라를 열지 못했습니다.\n$_error',
        [FilledButton(onPressed: _connect, child: const Text('다시 시도'))],
      ),
      Phase.previewing => (Icons.videocam, '', <Widget>[]),
    };
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: Colors.white70),
          const SizedBox(height: 16),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18)),
          const SizedBox(height: 24),
          Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: actions),
        ],
      ),
    );
  }
}
