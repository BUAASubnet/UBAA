import '../common/error_card.dart' show uiErrorDetailsAction;
import '../shared/loading.dart' show LoadingGlyph;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../shared/dialogs/confirmation.dart' show uiConfirmIrreversible;

class CacheSettings extends StatefulWidget {
  const CacheSettings({
    required this.accountId,
    required this.read,
    required this.clear,
    required this.enabled,
    this.inCard = true,
  });

  /// 设置页把多行合进同一张卡片时传 false，只给出行本身。
  final bool inCard;
  final String accountId;
  final Future<CacheUsageSummary> Function(String) read;
  final Future<CacheClearOutcome> Function(String) clear;
  final bool enabled;
  @override
  State<CacheSettings> createState() => _CacheSettingsState();
}

class _CacheSettingsState extends State<CacheSettings> {
  CacheUsageSummary? _usage;
  String? _notice;
  UiError? _issue;
  bool _busy = false, _failed = false;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void didUpdateWidget(covariant CacheSettings old) {
    super.didUpdateWidget(old);
    if (old.accountId != widget.accountId) {
      _generation++;
      _usage = null;
      _issue = null;
      _notice = null;
      _busy = false;
      unawaited(_read());
    }
  }

  Future<void> _read() async {
    final generation = ++_generation, accountId = widget.accountId;
    try {
      final value = await widget.read(accountId);
      if (!mounted || generation != _generation) return;
      setState(() {
        _usage = value.accountId == accountId ? value : null;
        _failed = value.accountId != accountId;
      });
    } on Object catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _issue = error is UiError ? error : null;
          _failed = true;
        });
      }
    }
  }

  Future<void> _clear() async {
    if (_busy || !widget.enabled) return;
    final accountId = widget.accountId, generation = _generation;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '清理本机缓存？',
      message: '将清除本机保存的课表、学校待办和查询内容，保留登录状态、账号和本机日程。查询内容之后可重新获取。',
      action: '确认清理',
      danger: true,
    );
    if (!confirmed ||
        !mounted ||
        _busy ||
        !widget.enabled ||
        accountId != widget.accountId ||
        generation != _generation)
      return;
    setState(() {
      _busy = true;
      _issue = null;
      _notice = null;
    });
    try {
      final result = await widget.clear(accountId);
      if (!mounted || generation != _generation) return;
      setState(() {
        _usage = result.usage;
        _failed = false;
        _notice = !result.cacheReady
            ? '已清除，暂时无法保存新内容，请稍后重试。'
            : result.maintenanceError == null && result.compacted
            ? '缓存已清除。'
            : '已清除，部分空间稍后释放。';
      });
    } on Object catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _issue = error is UiError ? error : null;
          _notice = '缓存未能清除，请稍后重试。';
        });
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    // 与其余设置行同一结构：图标、标题与说明，操作放在右侧。
    final row = ListTile(
      leading: const Icon(Icons.storage_outlined),
      title: const Text('本机缓存'),
      subtitle: _usage == null && !_failed && _notice == null
          ? const Align(alignment: Alignment.centerLeft, child: LoadingGlyph())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _usage != null
                      ? '已占用 ${_bytes(_usage!.databaseBytes)}'
                      : (_failed ? '暂时无法读取占用空间' : '暂无占用统计'),
                ),
                if (_notice != null) Text(_notice!),
                if (uiErrorDetailsAction(context, _issue) case final details?)
                  TextButton(onPressed: details, child: const Text('错误详情')),
              ],
            ),
      trailing: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
        onPressed: _busy || !widget.enabled ? null : _clear,
        icon: const Icon(Icons.cleaning_services_outlined, size: 18),
        label: Text(_busy ? '正在清理…' : '清理缓存'),
      ),
    );
    return widget.inCard ? Card(child: row) : row;
  }
}
