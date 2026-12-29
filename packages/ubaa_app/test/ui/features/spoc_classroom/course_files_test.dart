import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

const _file = SpocCourseFile(
  id: 'file',
  name: '讲义.pdf',
  isFolder: false,
  downloadAllowed: true,
  batchDownloadAllowed: true,
);
const _folder = SpocCourseFile(
  id: 'folder',
  name: '习题',
  isFolder: true,
  downloadAllowed: true,
  batchDownloadAllowed: true,
);
const _restricted = SpocCourseFile(
  id: 'restricted',
  name: '受限.pdf',
  isFolder: false,
  downloadAllowed: false,
  batchDownloadAllowed: false,
);
const _single = SpocCourseFile(
  id: 'single',
  name: '单项.pdf',
  isFolder: false,
  downloadAllowed: true,
  batchDownloadAllowed: false,
);
const _receipt = SpocDownloadReceipt(fileName: '课程文件.zip', byteLen: 64);

class _Transfer implements BhpanTransferTask {
  bool cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  Future<BhpanTransferProgress> progress() async => const BhpanTransferProgress(
    phase: BhpanTransferPhase.downloading,
    bytes: 16,
    total: 64,
  );
  @override
  void dispose() {}
}

class _Files implements SpocFilesService {
  final folders = <String?>[];

  @override
  Future<ReadResult<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) async {
    folders.add(folderId);
    return ReadResult(
      resolvedRoute: ConnectionMode.direct,
      data: const [_file],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _mount(
  WidgetTester tester,
  SpocCourseZipDownload download, {
  _Files? service,
  SpocCourseFileDownload? single,
  List<SpocCourseFile> items = const [_file, _folder, _restricted, _single],
  String course = 'first',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CourseFilesView(
          key: ValueKey(course),
          embedded: true,
          courseId: course,
          initialItems: items,
          access: SpocFilesAccess(
            service: service,
            downloadCourseFile: single,
            downloadCourseZip: download,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('多选仅提交可选项的原始列表顺序，单点照常下载或进入目录', (tester) async {
    final service = _Files();
    final singles = <String>[];
    final batches = <List<String>>[];
    await _mount(
      tester,
      (items, current, onTransfer) async {
        batches.add([for (final item in items) item.id]);
        return _receipt;
      },
      service: service,
      single: (item, current) async {
        singles.add(item.id);
        return null;
      },
    );
    expect(find.text('老师限制了下载'), findsOneWidget);
    expect(find.text('不支持批量下载'), findsOneWidget);
    await _tap(tester, '单项.pdf');
    await _tap(tester, '讲义.pdf');
    expect(singles, ['single', 'file']);
    await _tap(tester, '多选');
    await _tap(tester, '全选');
    expect(find.text('已选 2 项'), findsOneWidget);
    await _tap(tester, '取消全选');
    expect(find.text('已选 0 项'), findsOneWidget);
    await _tap(tester, '下载 ZIP');
    expect(batches, isEmpty);
    await tester.tap(find.byTooltip('取消选择'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('习题'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);
    await _tap(tester, '受限.pdf');
    await _tap(tester, '单项.pdf');
    await _tap(tester, '讲义.pdf');
    expect(find.text('已选 2 项'), findsOneWidget);
    await _tap(tester, '下载 ZIP');
    expect(batches.single, ['file', 'folder']);
    expect(singles, ['single', 'file']);
    expect(service.folders, isEmpty);
    expect(find.byType(Checkbox), findsNothing);
    await _tap(tester, '习题');
    expect(service.folders, ['folder']);
    await _tap(tester, '多选');
    await _tap(tester, '全部文件');
    expect(service.folders, ['folder', null]);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('没有可选项时不显示批量入口', (tester) async {
    for (final items in const <List<SpocCourseFile>>[
      [],
      [_restricted, _single],
    ]) {
      await _mount(
        tester,
        (_, _, _) async => fail('不能打包'),
        items: items,
        course: 'course-${items.length}',
      );
      expect(find.text('多选'), findsNothing);
      if (items.isEmpty) expect(find.text('这里还没有文件'), findsOneWidget);
    }
  });

  for (final leave in [false, true]) {
    testWidgets('显示整包字节进度，${leave ? '切班' : '取消'}后拒绝迟到的交付', (tester) async {
      final task = _Transfer();
      final complete = Completer<void>();
      late bool Function() valid;
      await _mount(tester, (items, current, onTransfer) async {
        valid = current;
        onTransfer(task);
        await complete.future;
        onTransfer(null);
        return _receipt;
      });
      await _tap(tester, '多选');
      await _tap(tester, '全选');
      await tester.tap(find.text('下载 ZIP'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump();
      expect(find.textContaining('25%'), findsOneWidget);
      expect(find.text('下载 ZIP'), findsNothing);
      expect(valid(), isTrue);
      if (leave) {
        await _mount(tester, (_, _, _) async => null, course: 'second');
      } else {
        await tester.tap(find.byTooltip('取消任务'));
      }
      expect(task.cancelled, isTrue);
      expect(valid(), isFalse);
      complete.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('已保存'), findsNothing);
      expect(find.text('课件压缩包未能保存'), findsNothing);
      expect(find.text('已选 2 项'), leave ? findsNothing : findsOneWidget);
    });
  }

  testWidgets('整包失败展示本次选择，保留勾选供调整后重试', (tester) async {
    final attempts = <List<String>>[];
    await _mount(tester, (items, current, onTransfer) async {
      attempts.add([for (final item in items) item.id]);
      if (attempts.length == 1) {
        throw const UiError(
          code: UbaaErrorCode.businessRejected,
          title: '预检失败',
          message: '打包请求被拒绝',
        );
      }
      return _receipt;
    });
    await _tap(tester, '多选');
    await _tap(tester, '全选');
    await _tap(tester, '下载 ZIP');
    expect(find.text('课件压缩包未能保存'), findsOneWidget);
    expect(find.text('打包请求被拒绝'), findsOneWidget);
    expect(find.text('讲义.pdf'), findsNWidgets(2));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, '习题');
    await _tap(tester, '下载 ZIP');
    expect(attempts, [
      ['file', 'folder'],
      ['file'],
    ]);
    expect(find.text('多选'), findsOneWidget);
  });

  testWidgets('批量下载失败携带 issueId 时弹窗展示错误详情入口', (tester) async {
    await _mount(tester, (items, current, onTransfer) async {
      throw const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '批量下载失败',
        message: '打包服务暂时不可用',
        issueId: 'spoc-zip-001',
      );
    });
    await _tap(tester, '多选');
    await _tap(tester, '全选');
    await _tap(tester, '下载 ZIP');
    expect(find.text('课件压缩包未能保存'), findsOneWidget);
    expect(find.text('打包服务暂时不可用'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
    await _tap(tester, '错误详情');
    await _tap(tester, '官网正常？查看技术信息与反馈');
    expect(find.textContaining('spoc-zip-001'), findsOneWidget);
  });

  testWidgets('整包下载转入交付复制期间展示正在完成，不回退到准备中', (tester) async {
    final task = _Transfer();
    final deliver = Completer<void>();
    await _mount(tester, (items, current, onTransfer) async {
      onTransfer(task);
      await Future<void>.delayed(const Duration(milliseconds: 170));
      onTransfer(null);
      await deliver.future;
      return _receipt;
    });
    await _tap(tester, '多选');
    await _tap(tester, '全选');
    await tester.tap(find.text('下载 ZIP'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pump();
    expect(find.text('正在完成'), findsOneWidget);
    expect(find.text('准备中'), findsNothing);
    final cancelButton = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.close),
    );
    expect(cancelButton.onPressed, isNull);
    deliver.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('已保存'), findsOneWidget);
  });
}
