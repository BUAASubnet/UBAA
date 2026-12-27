import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeClient;
import 'package:ubaa_app/platform.dart';

PlatformQrScanner createFlutterQrScanner(
  GlobalKey<NavigatorState> navigatorKey, {
  String? operatingSystem,
}) => switch (operatingSystem ?? Platform.operatingSystem) {
  'android' || 'ios' => _CameraQrScanner(
    navigatorKey,
    GalleryQrScanner(decode: _decodeQrImage),
  ),
  'macos' ||
  'windows' ||
  'linux' => DesktopFileQrScanner(decode: _decodeQrImage),
  _ => const UnavailableQrScanner(),
};

Future<String> _decodeQrImage(Uint8List bytes) =>
    BridgeClient.decodeQrImage(bytes: bytes);

typedef _ScanResult = ({String? value, PlatformQrScanException? failure});

final class _CameraQrScanner implements PlatformQrScanner {
  const _CameraQrScanner(this._navigatorKey, this._gallery);

  final GlobalKey<NavigatorState> _navigatorKey;
  final GalleryQrScanner _gallery;

  @override
  Future<String?> scan() async {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) {
      throw const PlatformQrScanException(PlatformQrScanFailure.unavailable);
    }
    final result = await navigator.push<_ScanResult>(
      MaterialPageRoute<_ScanResult>(
        fullscreenDialog: true,
        builder: (_) => _CameraScanPage(gallery: _gallery),
      ),
    );
    if (result?.failure case final failure?) throw failure;
    return result?.value;
  }
}

class _CameraScanPage extends StatefulWidget {
  const _CameraScanPage({required this.gallery});

  final GalleryQrScanner gallery;

  @override
  State<_CameraScanPage> createState() => _CameraScanPageState();
}

class _CameraScanPageState extends State<_CameraScanPage>
    with WidgetsBindingObserver {
  final _camera = MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _selecting = false;
  bool _closing = false;
  bool _cameraUnavailable = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_startCamera());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 初次授权时系统对话框也会触发生命周期变化。
    if (_closing || _selecting || !_camera.value.hasCameraPermission) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_startCamera());
    } else if (state == AppLifecycleState.inactive) {
      unawaited(_stopCamera());
    }
  }

  Future<void> _startCamera() async {
    if (_camera.value.isStarting) return;
    try {
      await _camera.start();
    } on Object {
      if (mounted && !_closing) setState(() => _cameraUnavailable = true);
    }
  }

  Future<void> _stopCamera() async {
    try {
      await _camera.stop();
    } on Object {
      // 系统切换页面后可能已经停止相机。
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _camera.toggleTorch();
    } on Object {
      if (mounted && !_closing) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('手电筒暂不可用')));
      }
    }
  }

  void _detected(BarcodeCapture capture) {
    if (_selecting) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.isNotEmpty) {
        _finish(value: value);
        return;
      }
    }
  }

  Future<void> _pickImage() async {
    if (_closing || _selecting) return;
    setState(() => _selecting = true);
    await _stopCamera();
    if (!mounted || _closing) return;
    try {
      _finish(value: await widget.gallery.scan());
    } on PlatformQrScanException catch (failure) {
      _finish(failure: failure);
    }
  }

  void _finish({String? value, PlatformQrScanException? failure}) {
    if (!mounted || _closing || ModalRoute.of(context)?.isCurrent != true)
      return;
    _closing = true;
    unawaited(_stopCamera());
    Navigator.of(context).pop<_ScanResult>((value: value, failure: failure));
  }

  Future<void> _disposeCamera() async {
    try {
      await _camera.dispose();
    } on Object {
      // 原生相机已退出时无需继续处理结果。
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_disposeCamera());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '关闭',
        icon: const Icon(Icons.close),
        onPressed: _finish,
      ),
      titleSpacing: 4,
      title: const Text('扫描上课二维码'),
      actions: [
        ValueListenableBuilder<MobileScannerState>(
          valueListenable: _camera,
          builder: (context, state, _) {
            final torchOn = state.torchState == TorchState.on;
            return IconButton(
              tooltip: torchOn ? '关闭手电筒' : '打开手电筒',
              icon: Icon(torchOn ? Icons.flash_on : Icons.flash_off),
              onPressed:
                  !_selecting &&
                      state.isRunning &&
                      state.torchState != TorchState.unavailable
                  ? _toggleTorch
                  : null,
            );
          },
        ),
      ],
    ),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _camera,
          onDetect: _detected,
          errorBuilder: (context, error) => _cameraMessage(
            error.errorCode == MobileScannerErrorCode.permissionDenied
                ? '相机权限未开启，可从相册选图'
                : '相机暂不可用，可从相册选图',
          ),
        ),
        if (_cameraUnavailable) _cameraMessage('相机暂不可用，可从相册选图'),
        if (_selecting) const Center(child: CircularProgressIndicator()),
        Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            minimum: const EdgeInsets.all(16),
            child: FilledButton.tonalIcon(
              onPressed: _selecting ? null : _pickImage,
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('从相册选图'),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _cameraMessage(String message) => ColoredBox(
    color: Colors.black,
    child: Center(
      child: Text(message, style: const TextStyle(color: Colors.white)),
    ),
  );
}
