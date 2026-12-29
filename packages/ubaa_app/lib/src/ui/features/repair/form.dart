part of 'view.dart';

enum RepairCreateOutcome { created, needsRefresh }

class RepairCreatePage extends StatefulWidget {
  const RepairCreatePage({
    required this.access,
    required this.kind,
    this.generation,
    super.key,
  });

  final RepairAccess access;
  final RepairKind kind;
  final ValueListenable<int>? generation;

  @override
  State<RepairCreatePage> createState() => _RepairCreatePageState();
}

class _RepairCreatePageState extends State<RepairCreatePage> {
  static const _maxPhotos = 9;
  static const _maxPhotoBytes = 10 * 1024 * 1024;
  static const _maxTotalBytes = 24 * 1024 * 1024;
  static const _previewSize = 240;

  final _room = TextEditingController();
  final _phone = TextEditingController();
  final _appointmentTime = TextEditingController();
  final _content = TextEditingController();
  final _photos = <({PhotoAttachmentInput input, Uint8List preview})>[];
  List<RepairOption>? _campuses;
  List<RepairOption>? _communities;
  List<RepairOption>? _buildings;
  List<RepairOption>? _requestTypes;
  List<RepairChoice>? _choices;
  String? _campusId;
  String? _communityId;
  String? _buildingId;
  String? _requestType;
  String? _optionValue;
  String? _appointmentDate;
  DateTime? _appointmentMinDate;
  DateTime? _appointmentMaxDate;
  ConnectionMode? _route;
  UiError? _initError;
  UiError? _directoryError;
  UiError? _error;
  bool _loadingInit = true;
  bool _directoryLoading = false;
  bool _picking = false;
  bool _submitting = false;
  bool _unknown = false;
  int _revision = 0;
  int _directoryRevision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadInit());
  }

  @override
  void dispose() {
    _revision++;
    _directoryRevision++;
    _evictPhotos();
    for (final controller in [_room, _phone, _appointmentTime, _content]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _evictPhoto(Uint8List bytes) {
    unawaited(
      ResizeImage(
        MemoryImage(bytes),
        width: _previewSize,
        height: _previewSize,
      ).evict(cache: PaintingBinding.instance.imageCache),
    );
  }

  void _evictPhotos() {
    for (final photo in _photos) {
      _evictPhoto(photo.preview);
    }
  }

  void _clearError(String _) {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _loadInit() async {
    final revision = ++_revision;
    setState(() {
      _loadingInit = true;
      _initError = null;
    });
    try {
      final service = widget.access.service;
      if (widget.kind == RepairKind.repair) {
        final (campuses, form) = await (
          service.campuses(),
          service.appointmentForm(),
        ).wait;
        if (!mounted || revision != _revision) return;
        setState(() {
          _campuses = campuses.data;
          _appointmentMinDate = DateTime.parse(form.data.minDate);
          _appointmentMaxDate = DateTime.parse(form.data.maxDate);
          _route = form.resolvedRoute ?? campuses.resolvedRoute;
          _loadingInit = false;
        });
      } else {
        final (campuses, form) = await (
          service.campuses(),
          service.requestForm(),
        ).wait;
        if (!mounted || revision != _revision) return;
        setState(() {
          _campuses = campuses.data;
          _requestTypes = form.data.requestTypes;
          _choices = form.data.choices;
          _route = form.resolvedRoute ?? campuses.resolvedRoute;
          _loadingInit = false;
        });
      }
    } on ParallelWaitError<dynamic, dynamic> catch (error) {
      if (!mounted || revision != _revision) return;
      final errors = error.errors;
      final underlying = errors is (AsyncError?, AsyncError?)
          ? errors.$1?.error ?? errors.$2?.error ?? error
          : error;
      setState(() {
        _loadingInit = false;
        _initError = _repairError(underlying, '表单读取失败，请重试');
      });
    } on Object catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loadingInit = false;
        _initError = _repairError(error, '表单读取失败，请重试');
      });
    }
  }

  Future<void> _loadCommunities(String campusId) async {
    final revision = ++_directoryRevision;
    setState(() {
      _communityId = null;
      _buildingId = null;
      _communities = null;
      _buildings = null;
      _directoryLoading = true;
      _directoryError = null;
      _error = null;
    });
    try {
      final result = await widget.access.service.communities(campusId);
      if (!mounted || revision != _directoryRevision) return;
      setState(() {
        _communities = result.data;
        _route = result.resolvedRoute ?? _route;
        _directoryLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || revision != _directoryRevision) return;
      setState(() {
        _directoryLoading = false;
        _directoryError = _repairError(error, '社区列表读取失败，请重试');
      });
    }
  }

  Future<void> _loadBuildings(String campusId, String communityId) async {
    final revision = ++_directoryRevision;
    setState(() {
      _buildingId = null;
      _buildings = null;
      _directoryLoading = true;
      _directoryError = null;
      _error = null;
    });
    try {
      final result = await widget.access.service.buildings(
        campusId,
        communityId,
      );
      if (!mounted || revision != _directoryRevision) return;
      setState(() {
        _buildings = result.data;
        _route = result.resolvedRoute ?? _route;
        _directoryLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || revision != _directoryRevision) return;
      setState(() {
        _directoryLoading = false;
        _directoryError = _repairError(error, '建筑列表读取失败，请重试');
      });
    }
  }

  void _retryDirectory() {
    final campusId = _campusId;
    if (campusId == null) return;
    final communityId = _communityId;
    if (communityId != null && _buildings == null) {
      unawaited(_loadBuildings(campusId, communityId));
    } else {
      unawaited(_loadCommunities(campusId));
    }
  }

  Future<void> _pickAppointmentDate() async {
    final minDate = _appointmentMinDate!;
    final maxDate = _appointmentMaxDate!;
    final saved = _appointmentDate == null
        ? null
        : DateTime.tryParse(_appointmentDate!);
    var initial = saved == null ? minDate : _day(saved);
    if (initial.isBefore(minDate)) initial = minDate;
    if (initial.isAfter(maxDate)) initial = maxDate;
    FocusManager.instance.primaryFocus?.unfocus();
    final generation = widget.generation?.value;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: minDate,
      lastDate: maxDate,
      helpText: '选择预约日期',
      confirmText: '确定',
      cancelText: '取消',
      builder: (_, child) => UiScopeBoundary.wrap(widget.generation, child!),
    );
    if (!mounted || generation != widget.generation?.value || picked == null) {
      return;
    }
    setState(() {
      _appointmentDate = uiFormatIsoDate(picked);
      _error = null;
    });
  }

  void _clearAppointment() {
    setState(() {
      _appointmentDate = null;
      _appointmentTime.clear();
      _error = null;
    });
  }

  static DateTime? _parseTime(String value) {
    if (!RegExp(r'^\d{2}:\d{2}$').hasMatch(value)) return null;
    final hour = int.parse(value.substring(0, 2));
    final minute = int.parse(value.substring(3));
    if (hour > 23 || minute > 59) return null;
    return DateTime(2000, 1, 1, hour, minute);
  }

  static DateTime? _parseDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return null;
    final date = DateTime.tryParse(value);
    return date == null || uiFormatIsoDate(date) != value ? null : date;
  }

  bool _validPickedPhoto(PhotoAttachmentInput photo) {
    if (photo.fileName != photo.fileName.trim() ||
        photo.fileName.isEmpty ||
        photo.fileName == '.' ||
        photo.fileName == '..') {
      return false;
    }
    final bytes = photo.bytes;
    if (bytes.isEmpty || bytes.length > _maxPhotoBytes) return false;
    final mime = photo.mimeType.trim().toLowerCase();
    final name = photo.fileName.toLowerCase();
    final isJpeg =
        mime == 'image/jpeg' &&
        (name.endsWith('.jpg') || name.endsWith('.jpeg'));
    final isPng = mime == 'image/png' && name.endsWith('.png');
    return isJpeg || isPng;
  }

  Future<void> _pickPhoto() async {
    final picker = widget.access.pickPhoto;
    if (picker == null || _picking || _submitting || _unknown) return;
    if (_photos.length >= _maxPhotos) {
      setState(
        () => _error = UiError(
          code: UbaaErrorCode.invalidInput,
          title: '照片数量超限',
          message: '照片最多上传 9 张',
        ),
      );
      return;
    }
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final picked = await picker();
      if (!mounted || picked == null) return;
      if (!_validPickedPhoto(picked)) {
        setState(
          () => _error = UiError(
            code: UbaaErrorCode.invalidInput,
            title: '照片格式不支持',
            message: '仅支持 JPEG 或 PNG，单张不超过 10 MiB',
          ),
        );
        return;
      }
      final preview = Uint8List.fromList(picked.bytes);
      final total =
          _photos.fold<int>(0, (sum, photo) => sum + photo.preview.length) +
          preview.length;
      if (total > _maxTotalBytes) {
        setState(
          () => _error = UiError(
            code: UbaaErrorCode.invalidInput,
            title: '照片过大',
            message: '照片总计不能超过 24 MiB',
          ),
        );
        return;
      }
      setState(() => _photos.add((input: picked, preview: preview)));
    } on FormatException catch (error) {
      if (mounted) {
        final message = error.message.trim();
        setState(
          () => _error = UiError(
            code: UbaaErrorCode.invalidInput,
            title: '照片格式不支持',
            message: message.isEmpty ? '照片格式不受支持或超过限制，请重新选择' : message,
          ),
        );
      }
    } on Object {
      if (mounted) {
        setState(
          () => _error = UiError(
            code: UbaaErrorCode.permissionDenied,
            title: '无法读取照片',
            message: '请检查相册权限后重试',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _removePhoto(int index) {
    if (_submitting || _unknown || index < 0 || index >= _photos.length) return;
    final photo = _photos[index];
    setState(() => _photos.removeAt(index));
    _evictPhoto(photo.preview);
  }

  String? _validationError() {
    if (_campusId == null) return '请选择校区';
    if (_communityId == null) return '请选择社区';
    if (_buildingId == null) return '请选择建筑';
    if (_room.text.trim().isEmpty) return '请填写房间号或门牌号';
    if (_phone.text.trim().isEmpty) return '请填写联系电话';
    if (_content.text.trim().isEmpty) return '请填写内容';
    if (widget.kind == RepairKind.repair) {
      final dateText = _appointmentDate;
      final timeText = _appointmentTime.text.trim();
      if (dateText != null || timeText.isNotEmpty) {
        final minDate = _appointmentMinDate;
        final maxDate = _appointmentMaxDate;
        if (minDate == null || maxDate == null) return '预约日期范围尚未读取';
        if (dateText == null || timeText.isEmpty) {
          return '请同时选择预约日期和时间，或清除预约';
        }
        final date = _parseDate(dateText);
        final today = _day(uiCampusNow());
        if (date == null || date.isBefore(minDate) || date.isAfter(maxDate)) {
          return '预约日期不在学校当前允许范围内';
        }
        final time = _parseTime(timeText);
        if (time == null) {
          return '预约时间需为 24 小时制 HH:mm';
        }
        if (_day(date) == today) {
          final current = uiCampusNow();
          if (time.hour < current.hour ||
              (time.hour == current.hour && time.minute < current.minute)) {
            return '今天的预约时间不能早于当前时间';
          }
        }
      }
    } else {
      final types = _requestTypes ?? const <RepairOption>[];
      if (_requestType == null ||
          !types.any((type) => type.id == _requestType)) {
        return '请选择诉求类型';
      }
      final choices = _choices ?? const <RepairChoice>[];
      if (choices.isEmpty) return '类别选项尚未读取，请稍后重试';
      if (_optionValue == null) return '请选择类别';
      if (_optionValue != null && int.tryParse(_optionValue!) == null) {
        return '类别选项无效，请刷新后重选';
      }
    }
    return null;
  }

  RepairCreateInput _buildInput() => RepairCreateInput(
    kind: widget.kind,
    campusId: _campusId!,
    communityId: _communityId!,
    buildingId: _buildingId!,
    room: _room.text.trim(),
    requestType: widget.kind == RepairKind.request ? _requestType : null,
    optionValue: widget.kind == RepairKind.request
        ? int.tryParse(_optionValue ?? '')
        : null,
    appointmentDate: widget.kind == RepairKind.repair ? _appointmentDate : null,
    appointmentTime: widget.kind == RepairKind.repair
        ? (_appointmentTime.text.trim().isEmpty
              ? null
              : _appointmentTime.text.trim())
        : null,
    phone: _phone.text.trim(),
    unit: null,
    content: _content.text.trim(),
    photos: [
      for (final photo in _photos)
        RepairPhotoUpload(
          bytes: photo.preview,
          fileName: photo.input.fileName,
          mimeType: photo.input.mimeType,
        ),
    ],
  );

  Future<void> _submit() async {
    if (_submitting || _unknown || _picking || _directoryLoading) return;
    final error = _validationError();
    if (error != null) {
      setState(
        () => _error = UiError(
          code: UbaaErrorCode.invalidInput,
          title: '请检查表单',
          message: error,
        ),
      );
      return;
    }
    final route = _route;
    if (route == null) {
      setState(
        () => _error = UiError(
          code: UbaaErrorCode.networkError,
          title: '尚未完成读取',
          message: '请重试读取表单后再提交',
        ),
      );
      return;
    }
    final isRepair = widget.kind == RepairKind.repair;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: isRepair ? '提交报修' : '提交咨询诉求',
      message: '确认向学校提交${isRepair ? '报修申请' : '咨询或诉求'}？提交结果未核对前请勿重复操作。',
      action: '提交',
      dismiss: '取消',
      generation: widget.generation,
    );
    if (!confirmed || !mounted || _submitting || _unknown) return;
    final input = _buildInput();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final runWrite = widget.access.runWrite;
      if (runWrite != null) {
        await runWrite(() => widget.access.service.create(input, route));
      } else {
        await widget.access.service.create(input, route);
      }
      if (!mounted) return;
      setState(() => _submitting = false);
      Navigator.pop(context, RepairCreateOutcome.created);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = _repairError(error, '提交失败，请稍后重试');
      final unknown = _repairUnknown(error, issue);
      setState(() {
        _submitting = false;
        _error = issue;
        if (unknown) _unknown = true;
      });
    }
  }

  void _close() {
    if (_submitting) return;
    Navigator.pop(context, _unknown ? RepairCreateOutcome.needsRefresh : null);
  }

  Widget _optionField({
    required String label,
    required String? value,
    required List<RepairOption> items,
    required ValueChanged<String>? onChanged,
    String? emptyText,
  }) {
    String name(RepairOption item) =>
        item.name.trim().isEmpty ? item.id : item.name;
    final selected = items.where((item) => item.id == value).firstOrNull;
    final enabled = onChanged != null && items.isNotEmpty;
    Future<void> pick() async {
      FocusManager.instance.primaryFocus?.unfocus();
      final generation = widget.generation?.value;
      final result = await showUiSheet<String>(
        context,
        builder: (sheetContext) => UiScopeBoundary.wrap(
          widget.generation,
          UiSheetBody(
            title: label,
            children: [
              for (final item in items)
                ListTile(
                  title: Text(name(item)),
                  selected: item.id == value,
                  onTap: () => Navigator.pop(sheetContext, item.id),
                ),
            ],
          ),
        ),
      );
      if (!mounted ||
          generation != widget.generation?.value ||
          result == null ||
          result == value) {
        return;
      }
      onChanged?.call(result);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: enabled ? pick : null,
        child: InputDecorator(
          isEmpty: selected == null,
          decoration: InputDecoration(
            enabled: enabled,
            labelText: label,
            helperText: items.isEmpty ? emptyText : null,
            suffixIcon: const Icon(Icons.arrow_drop_down),
          ),
          child: Text(
            selected == null ? '' : name(selected),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isRepair = widget.kind == RepairKind.repair;
    final editable = !_submitting && !_unknown;
    final directoryEditable = editable && !_directoryLoading;
    final ready =
        !_loadingInit && _initError == null && (_campuses?.isNotEmpty ?? false);
    final campusItems = _campuses ?? const <RepairOption>[];
    final communityItems = _communities ?? const <RepairOption>[];
    final buildingItems = _buildings ?? const <RepairOption>[];
    final requestTypes = _requestTypes ?? const <RepairOption>[];
    final choices = _choices ?? const <RepairChoice>[];
    final canPickPhoto =
        editable &&
        !_picking &&
        widget.access.pickPhoto != null &&
        _photos.length < _maxPhotos;
    return PopScope(
      canPop: !_submitting && !_unknown,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _unknown) _close();
      },
      child: UiFormScaffold(
        title: isRepair ? '新建报修' : '咨询与诉求',
        onClose: _submitting ? null : _close,
        canClose: !_submitting,
        error: _unknown ? '学校可能已收到申请，请先核对记录，不要重复提交。' : _error?.message,
        secondary: _unknown
            ? null
            : TextButton(
                onPressed: _submitting ? null : _close,
                child: const Text('取消'),
              ),
        primary: _unknown
            ? FilledButton(onPressed: _close, child: const Text('返回列表核对'))
            : FilledButton(
                onPressed:
                    _submitting || _picking || _directoryLoading || !ready
                    ? null
                    : _submit,
                child: _submitting
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LoadingGlyph(),
                          SizedBox(width: 8),
                          Text('提交中…'),
                        ],
                      )
                    : const Text('提交'),
              ),
        children: [
          if (_loadingInit)
            const LoadingPlaceholder(compact: true)
          else if (_initError case final error?)
            UiInlineRetry(
              message: error.message,
              error: error,
              onRetry: _loadInit,
            )
          else ...[
            UiFormSection(
              title: '地址信息',
              description: '校区、社区与建筑来自学校当前目录',
              children: [
                _optionField(
                  label: '校区',
                  value: _campusId,
                  items: campusItems,
                  emptyText: '暂无可选校区',
                  onChanged: directoryEditable
                      ? (value) {
                          setState(() {
                            _campusId = value;
                            _error = null;
                          });
                          unawaited(_loadCommunities(value));
                        }
                      : null,
                ),
                if (_directoryLoading) const LoadingPlaceholder(compact: true),
                if (_directoryError case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: UiInlineRetry(
                      message: error.message,
                      error: error,
                      onRetry: _retryDirectory,
                    ),
                  ),
                _optionField(
                  label: '社区',
                  value: _communityId,
                  items: communityItems,
                  emptyText: _campusId == null ? null : '该校区暂无可选社区',
                  onChanged: directoryEditable && _campusId != null
                      ? (value) {
                          setState(() {
                            _communityId = value;
                            _error = null;
                          });
                          unawaited(_loadBuildings(_campusId!, value));
                        }
                      : null,
                ),
                _optionField(
                  label: '建筑',
                  value: _buildingId,
                  items: buildingItems,
                  emptyText: _communityId == null ? null : '该社区暂无可选建筑',
                  onChanged: directoryEditable && _communityId != null
                      ? (value) => setState(() {
                          _buildingId = value;
                          _error = null;
                        })
                      : null,
                ),
                TextFormField(
                  controller: _room,
                  enabled: editable,
                  onChanged: _clearError,
                  decoration: const InputDecoration(labelText: '房间号或门牌号'),
                ),
              ],
            ),
            UiFormSection(
              title: '联系方式',
              children: [
                TextFormField(
                  controller: _phone,
                  enabled: editable,
                  keyboardType: TextInputType.phone,
                  onChanged: _clearError,
                  decoration: const InputDecoration(labelText: '联系电话'),
                ),
              ],
            ),
            UiFormSection(
              title: isRepair ? '预约与报修内容' : '诉求信息',
              children: [
                if (isRepair) ...[
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap:
                              editable &&
                                  _appointmentMinDate != null &&
                                  _appointmentMaxDate != null
                              ? _pickAppointmentDate
                              : null,
                          borderRadius: BorderRadius.circular(8),
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: '预约日期（选填）',
                              suffixIcon: Icon(Icons.calendar_today_outlined),
                            ),
                            child: Text(
                              _appointmentDate ?? '不预约',
                              style: _appointmentDate == null
                                  ? TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: ValueListenableBuilder(
                          valueListenable: _appointmentTime,
                          builder: (context, time, child) => TextButton(
                            onPressed:
                                editable &&
                                    (_appointmentDate != null ||
                                        time.text.isNotEmpty)
                                ? _clearAppointment
                                : null,
                            child: child!,
                          ),
                          child: const Text('清除'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _appointmentTime,
                    enabled: editable,
                    keyboardType: TextInputType.datetime,
                    onChanged: _clearError,
                    decoration: const InputDecoration(
                      labelText: '预约时间（选填，HH:mm）',
                      hintText: '例如 09:30',
                    ),
                  ),
                ] else ...[
                  _optionField(
                    label: '诉求类型',
                    value: _requestType,
                    items: requestTypes,
                    emptyText: '当前没有可选诉求类型',
                    onChanged: editable
                        ? (value) => setState(() {
                            _requestType = value;
                            _error = null;
                          })
                        : null,
                  ),
                  _optionField(
                    label: '类别',
                    value: _optionValue,
                    items: [
                      for (final choice in choices)
                        RepairOption(id: choice.value, name: choice.label),
                    ],
                    onChanged: editable
                        ? (value) => setState(() {
                            _optionValue = value;
                            _error = null;
                          })
                        : null,
                  ),
                ],
                const SizedBox(height: 4),
                TextFormField(
                  controller: _content,
                  enabled: editable,
                  maxLines: 5,
                  onChanged: _clearError,
                  decoration: InputDecoration(
                    labelText: isRepair ? '报修内容' : '咨询或诉求内容',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
            UiFormSection(
              title: '照片',
              description: '选填，最多 9 张，单张不超过 10 MiB，总计不超过 24 MiB，支持 JPEG 或 PNG',
              children: [
                OutlinedButton.icon(
                  onPressed: canPickPhoto ? _pickPhoto : null,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(
                    _picking ? '读取照片…' : '添加照片（${_photos.length}/$_maxPhotos）',
                  ),
                ),
                if (_photos.isEmpty && widget.access.pickPhoto == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('当前设备不支持选择照片'),
                  ),
                if (_photos.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (index, photo) in _photos.indexed)
                        SizedBox(
                          width: 88,
                          height: 88,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  UbaaTheme.controlRadius,
                                ),
                                child: Image.memory(
                                  photo.preview,
                                  fit: BoxFit.cover,
                                  cacheWidth: _previewSize,
                                  cacheHeight: _previewSize,
                                  errorBuilder: (context, _, _) => ColoredBox(
                                    color: UbaaTheme.insetFill(
                                      Theme.of(context).colorScheme,
                                    ),
                                    child: const Icon(
                                      Icons.broken_image_outlined,
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 2,
                                right: 2,
                                child: IconButton(
                                  tooltip: '移除照片',
                                  constraints: const BoxConstraints.tightFor(
                                    width: kMinInteractiveDimension,
                                    height: kMinInteractiveDimension,
                                  ),
                                  style: IconButton.styleFrom(
                                    backgroundColor: Theme.of(context)
                                        .colorScheme
                                        .surface
                                        .withValues(alpha: .85),
                                  ),
                                  onPressed: editable
                                      ? () => _removePhoto(index)
                                      : null,
                                  icon: const Icon(Icons.close, size: 20),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  DateTime _day(DateTime value) => DateTime(value.year, value.month, value.day);
}
