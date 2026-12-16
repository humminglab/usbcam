import 'package:flutter_ffi_uvc/flutter_ffi_uvc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usbcam/modes.dart';

UvcCameraMode m(String f, int w, int h, [int fps = 30]) =>
    UvcCameraMode(frameFormat: f == 'MJPEG' ? 7 : 3, formatName: f, width: w, height: h, fps: fps);

void main() {
  final endoscope = [
    m('YUYV', 1280, 960, 5),
    m('MJPEG', 1280, 960),
    m('YUYV', 640, 480),
    m('MJPEG', 640, 480, 15),
    m('MJPEG', 640, 480),
    m('MJPEG', 320, 240),
  ];

  test('defaults to 640x480 MJPEG at the highest fps', () {
    expect(pickDefaultMode(endoscope, null)!.label, 'MJPEG 640x480 @ 30fps');
  });

  test('saved choice wins when still reported, ignored otherwise', () {
    expect(pickDefaultMode(endoscope, 'MJPEG 1280x960 @ 30fps')!.label, 'MJPEG 1280x960 @ 30fps');
    expect(pickDefaultMode(endoscope, 'MJPEG 9999x1 @ 30fps')!.label, 'MJPEG 640x480 @ 30fps');
  });

  test('no 640x480 MJPEG -> smallest', () {
    expect(pickDefaultMode([m('YUYV', 800, 600), m('YUYV', 640, 480)], null)!.label, 'YUYV 640x480 @ 30fps');
    expect(pickDefaultMode([], null), isNull);
  });

  test('next lower mode prefers MJPEG and stops at the bottom', () {
    expect(nextLowerMode(endoscope, endoscope[1])!.label, 'MJPEG 640x480 @ 30fps');
    expect(nextLowerMode(endoscope, endoscope[5]), isNull);
  });
}
