import 'dart:convert' show base64Decode;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/detail_cards.dart';
import 'package:ubaa_app/src/ui/features/bykc/supplement.dart'
    show bykcSuggestedImageFileName, isBykcRoutedImageUrl;

// 1x1 有效透明 PNG，用于确定性组件测试。
final _pngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

BykcCourseFullDetail _detailWithHtml({String? plain, String? html}) =>
    BykcCourseFullDetail(
      course: const BykcCourseCatalogItem(
        course: BykcCourse(
          id: 10498,
          courseName: '测试博雅课',
          status: BykcCourseStatus.available,
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
      descriptionPlainText: plain,
      descriptionHtml: html,
      audienceColleges: const <String>[],
      audienceTerms: const <String>[],
      audienceGroups: const <String>[],
    );

void main() {
  test('站内图片地址识别与下载文件名推断正确处理站内与外链路径', () {
    expect(
      isBykcRoutedImageUrl(
        'https://bykc.buaa.edu.cn/sscv/viewImage?file=/fileupload/img/20261124/demo.png',
      ),
      isTrue,
    );
    expect(isBykcRoutedImageUrl('https://img.xiumi.us/a/b.jpg'), isFalse);

    expect(
      bykcSuggestedImageFileName(
        courseId: 10498,
        src:
            'https://bykc.buaa.edu.cn/sscv/viewImage?file=/fileupload/img/20261125/1795577370136020981.jpg',
        contentType: 'image/jpeg',
      ),
      '1795577370136020981.jpg',
    );
    expect(
      bykcSuggestedImageFileName(
        courseId: 10498,
        src: 'https://img.xiumi.us/xmi/ua/5RXUm/i/poster.png',
      ),
      'poster.png',
    );
  });

  testWidgets('博雅详情页通过路由加载站内相对路径图片，并支持点击预览和保存', (tester) async {
    final loadedUrls = <String>[];
    final saved = <(Uint8List, String)>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BykcCourseDetailContent(
              detail: _detailWithHtml(
                plain: '请同学们扫码入群',
                html:
                    '<p>请同学们扫码入群</p><p><img src="/sscv/viewImage?file=/fileupload/img/20261125/qr.png" alt="课程二维码" width="200" height="200"></p>',
              ),
              writesEnabled: false,
              onLoadImage: (src) async {
                loadedUrls.add(src);
                return BykcCourseImage(
                  bytes: _pngBytes,
                  contentType: 'image/png',
                );
              },
              onSaveImage: (bytes, name) async {
                saved.add((bytes, name));
                return true;
              },
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(loadedUrls, [
      'https://bykc.buaa.edu.cn/sscv/viewImage?file=/fileupload/img/20261125/qr.png',
    ]);
    expect(find.text('课程简介'), findsOneWidget);
    expect(find.textContaining('请同学们扫码入群', findRichText: true), findsOneWidget);
    final prompt = find.text('点击图片查看大图或保存');
    expect(prompt, findsOneWidget);

    await tester.ensureVisible(prompt);
    await tester.tap(prompt);
    await tester.pumpAndSettle();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bykc-preview-save')));
    await tester.pumpAndSettle();

    expect(saved, hasLength(1));
    expect(saved.single.$1, _pngBytes);
    expect(saved.single.$2, 'qr.png');
    expect(find.text('图片已保存'), findsOneWidget);
  });

  testWidgets('纯图简介无纯文本时仍显示课程简介分区且加载失败可重试', (tester) async {
    var attempts = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BykcCourseDetailContent(
              detail: _detailWithHtml(
                html:
                    '<p><img src="/sscv/viewImage?file=/fileupload/img/20261125/only.png"></p>',
              ),
              writesEnabled: false,
              onLoadImage: (_) async {
                attempts++;
                if (attempts == 1) throw StateError('network');
                return BykcCourseImage(
                  bytes: _pngBytes,
                  contentType: 'image/png',
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('课程简介'), findsOneWidget);
    expect(find.text('图片加载失败'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byType(Image), findsOneWidget);
  });
}
