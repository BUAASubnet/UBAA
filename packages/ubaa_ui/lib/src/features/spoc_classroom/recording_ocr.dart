part of 'recording_learning.dart';

typedef _SlidePreview = ({int page, Uint8List png, AiModelProfile profile});

// 仅预览和发送重新编码的像素，剥离原图元数据。始终使用同一份 PNG。
Future<Uint8List> _previewPng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: 1920,
    allowUpscaling: false,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes > 12 * 1024 * 1024) {
        throw const AiException('无法生成可用的页面预览。');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

mixin _SlideRecognition on State<RecordingLearningPage> {
  String? _ocrStatus;
  bool _busy = false;
  bool _invalid = false;
  _SlidePreview? _preview;
  StreamIterator<String>? _vision;
  int _visionRevision = 0;
  void _refresh();

  void _cancelVision() {
    _visionRevision++;
    _preview = null;
    unawaited(_vision?.cancel());
    _vision = null;
    if (!_local) {
      _busy = false;
      _ocrStatus = null;
    }
  }

  List<ClassroomSlide> get _slides =>
      widget.slides.state.value.data?.slides ?? const [];
  bool get _local => widget.access.localOcr != null;
  bool get _active =>
      mounted && !_invalid && ModalRoute.of(context)?.isActive == true;

  Widget _recognitionControls() {
    final ready = widget.access.exportSlides != null && _slides.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '已识别 ${widget.recognized.length}/${_slides.length} 页。识别文字可能有误，仅保留到退出当前回放。未识别的页面按同期讲解和章节查找。',
        ),
        if (!ready)
          const Text('暂无可供识别的幻灯片原图。')
        else if (_local)
          TextButton.icon(
            onPressed: _busy ? null : () => _readImages(),
            icon: const Icon(Icons.document_scanner_outlined),
            label: const Text('本机识别全部'),
          )
        else if (widget.service == null)
          const Text('本机不支持文字识别，当前没有可用的模型服务。')
        else if (_slides.length < 2)
          const Text('本机不支持文字识别。本节只有一页，不能向模型发送完整课件。')
        else
          const Text('本机不支持文字识别。可逐页预览并授权支持图像输入的模型识别。不会自动发图。'),
        if (_busy) const LinearProgressIndicator(),
        if (_ocrStatus case final status?) Text(status),
      ],
    );
  }

  Widget _recognizeAction(int page) {
    if (widget.access.exportSlides == null ||
        (!_local && (widget.service == null || _slides.length < 2))) {
      return const SizedBox.shrink();
    }
    return TextButton(
      onPressed: _busy ? null : () => _readImages(page: page),
      child: Text(_local ? '本机识别此页' : '预览并授权此页'),
    );
  }

  List<int> _pagesToRead(int? page) {
    if (page != null) return [page];
    return [
      for (var i = 1; i <= _slides.length; i++)
        if (!widget.recognized.containsKey(i)) i,
    ];
  }

  Future<void> _preparePreview(
    int page,
    Uint8List bytes,
    AiModelProfile profile,
    int revision,
  ) async {
    final png = await _previewPng(bytes);
    if (!_active || revision != _visionRevision) return;
    setState(() => _preview = (page: page, png: png, profile: profile));
  }

  Future<void> _readImages({int? page}) async {
    final prepare = widget.access.exportSlides;
    final localOcr = widget.access.localOcr;
    final revision = _visionRevision;
    bool active() =>
        _active && (localOcr != null || revision == _visionRevision);
    if (_busy || prepare == null || !active()) return;
    if (localOcr == null &&
        (page == null || _slides.length < 2 || widget.service == null)) {
      return;
    }
    final pages = _pagesToRead(page);
    if (pages.isEmpty) {
      setState(() => _ocrStatus = '所有页已识别。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _ocrStatus = '正在读取幻灯片原图…';
    });
    var failed = 0, empty = 0, skipped = 0, completed = 0;
    try {
      final profile = localOcr == null
          ? (await widget.service!.profiles()).firstOrNull
          : null;
      if (!active()) return;
      if (localOcr == null && profile == null) {
        throw const AiException('请先添加支持图像输入的模型服务。');
      }
      // 分批使用现有原图下载与二维码分析，退出后不再发起下一批。
      for (var start = 0; start < pages.length && active(); start += 8) {
        final batch = pages.skip(start).take(8).toList();
        final session = await prepare([for (final n in batch) _slides[n - 1]]);
        try {
          for (final (i, n) in batch.indexed) {
            if (!active()) return;
            final item = session.items[i];
            if (item.isIclassSignin || item.hasOtherQr) {
              skipped++;
              continue;
            }
            if (!item.isAvailable) {
              failed++;
              continue;
            }
            try {
              final bytes = await session.readPreviewBytes(i);
              if (!active()) return;
              if (bytes == null) {
                failed++;
                continue;
              }
              if (localOcr == null) {
                await _preparePreview(n, bytes, profile!, revision);
                return;
              }
              final text = await localOcr(bytes);
              if (!active()) return;
              if (text.trim().isEmpty) {
                empty++;
              } else {
                _rememberPage(n, text, local: true);
                completed++;
              }
            } on Object {
              failed++;
            }
          }
        } finally {
          await session.dispose();
        }
        if (active()) {
          _ocrStatus =
              '已处理 ${completed + empty + failed + skipped}/${pages.length} 页';
          _refresh();
        }
      }
      if (active()) {
        _ocrStatus =
            '本次识别 $completed 页，未发现文字 $empty 页，跳过二维码 $skipped 页，失败 $failed 页。${failed > 0 ? '可重新识别失败页。' : ''}';
      }
    } on Object catch (error) {
      if (active()) {
        _ocrStatus = error is AiException
            ? error.message
            : '幻灯片读取失败，已识别的页面仍可检索。';
      }
    } finally {
      if (active()) setState(() => _busy = false);
    }
  }

  void _rememberPage(int page, String text, {required bool local}) {
    widget.recognized[page] = (
      page: page,
      beginMs: _slides[page - 1].offsetMs,
      text: text.trim(),
      local: local,
    );
  }

  Widget _confirmImage(_SlidePreview preview) {
    final profile = preview.profile;
    void reject() => setState(() {
      _preview = null;
      _ocrStatus = '未发送图片。';
    });
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) reject();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('仅识别第 ${preview.page} 页'),
          leading: BackButton(onPressed: reject),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                '接收方：${profile.name} · ${profile.model}\n${profile.baseUrl}',
              ),
              const Text(
                '只发送下方单页图片与文字识别要求，不附带课件链接、账号、对话或记忆。图片上的全部可见内容都会发送。请核对原图，含个人信息、账号、凭据或链接时不要发送。',
              ),
              const SizedBox(height: 12),
              InteractiveViewer(
                child: Image.memory(preview.png, fit: BoxFit.contain),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : () => _sendPage(preview),
                child: const Text('同意发送这一页'),
              ),
              TextButton(onPressed: reject, child: const Text('不发送')),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _sendPage(_SlidePreview preview) async {
    final service = widget.service;
    if (!_active || _busy || _preview != preview || service == null) return;
    setState(() {
      _preview = null;
      _busy = true;
      _ocrStatus = '正在识别第 ${preview.page} 页…';
    });
    final iterator = StreamIterator(
      service.recognizeSlide(preview.png, expectedProfile: preview.profile),
    );
    _vision = iterator;
    try {
      final available = await iterator.moveNext();
      if (!_active || !identical(_vision, iterator)) return;
      if (!available) throw const AiException('未取得识别结果，请检查模型是否支持图像输入。');
      final text = iterator.current.trim();
      if (text.isNotEmpty) _rememberPage(preview.page, text, local: false);
      _ocrStatus = text.isEmpty ? '模型未识别出文字。' : '第 ${preview.page} 页已识别。';
      _refresh();
    } on Object catch (error) {
      if (_active && identical(_vision, iterator)) {
        _ocrStatus = error is AiException
            ? error.message
            : '未能识别本页，请检查网络和模型的图像输入能力。';
      }
    } finally {
      await iterator.cancel();
      if (identical(_vision, iterator)) {
        _vision = null;
        if (_active) setState(() => _busy = false);
      }
    }
  }
}
