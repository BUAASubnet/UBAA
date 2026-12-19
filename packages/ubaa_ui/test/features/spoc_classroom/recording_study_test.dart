import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';
import 'fixture.dart';

// 单页上游下载替身；Vision 的像素识别另用原生合成图验证。
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==',
);

class _Slides extends Fake implements ClassroomSlideExportSession {
  _Slides(this.slides, {this.qr = false});
  final List<ClassroomSlide> slides;
  final bool qr;
  final done = Completer<void>();
  bool disposed = false;
  @override
  List<ClassroomSlideExportItem> get items => [
    for (final (i, s) in slides.indexed)
      ClassroomSlideExportItem(
        index: i,
        offsetMs: s.offsetMs,
        imageUrl: s.imageUrl,
        thumbUrl: s.thumbUrl,
        isAvailable: true,
        width: 1,
        height: 1,
        byteLen: _png.length,
        isIclassSignin: qr,
        hasOtherQr: false,
        isDarkBlank: false,
        duplicateOfNext: false,
      ),
  ];
  @override
  Future<Uint8List> readPreviewBytes(int index) async => _png;
  @override
  Future<void> dispose() async {
    disposed = true;
    done.complete();
  }
}

class _Study implements RecordingStudyService {
  final calls = <RecordingStudyRequest>[];
  final images = <Uint8List>[];
  @override
  Stream<String> recognizeSlide(
    Uint8List png, {
    required AiModelProfile expectedProfile,
  }) async* {
    expect(expectedProfile.id, 'fixture');
    images.add(png);
    yield '图上专有的光栅常数';
  }

  final changes = StreamController<void>.broadcast();
  @override
  Stream<void> get recordingInvalidated => changes.stream;
  @override
  Future<List<AiModelProfile>> profiles() async => const [
    AiModelProfile(
      consentConfirmed: true,
      id: 'fixture',
      name: '合成模型',
      baseUrl: 'https://demo.example.org',
      model: 'test',
    ),
  ];
  @override
  Stream<RecordingStudyReply> askRecording(
    RecordingStudyRequest request, {
    required AiModelProfile expectedProfile,
  }) async* {
    expect(expectedProfile.id, 'fixture');
    calls.add(request);
    if (request.slide case final slide?) {
      yield RecordingStudyReply(
        answer: '图片内容 [1]',
        citations: [
          (
            number: 1,
            source: 'PPT 识别 · 第 ${slide.page} 页',
            beginMs: slide.beginMs,
            excerpt: slide.text,
            answer: null,
          ),
        ],
      );
      return;
    }
    yield RecordingStudyReply(
      answer: request.task == RecordingStudyTask.question ? '答案 [1]' : null,
      citations: request.task == RecordingStudyTask.question
          ? const [
              (
                number: 1,
                source: '逐字稿',
                beginMs: 3000,
                excerpt: '点击时间点可以跳到相应片段。',
                answer: null,
              ),
              (
                number: 2,
                source: '课堂摘要',
                beginMs: null,
                excerpt: '本节展示课堂回放。',
                answer: null,
              ),
            ]
          : const [],
    );
  }
}

void main() {
  late ClassroomFixture fixture;
  late _Study study;
  late MemoryVideoPlaybackCapability playback;
  final sessions = <_Slides>[];
  Future<void> open(
    WidgetTester tester,
    ClassroomStatus status, {
    ValueNotifier<RecordingStudyService?>? binding,
    bool remote = false,
    bool qr = false,
  }) async {
    sessions.clear();
    fixture = await ClassroomFixture.load();
    if (remote) {
      fixture.overrideSlides = const ClassroomSlides(
        slides: [
          ClassroomSlide(
            offsetMs: 0,
            imageUrl: 'https://example.invalid/a.png',
            thumbUrl: 'https://example.invalid/a-thumb.png',
          ),
          ClassroomSlide(
            offsetMs: 3000,
            imageUrl: 'https://example.invalid/b.png',
            thumbUrl: 'https://example.invalid/b-thumb.png',
          ),
        ],
      );
    }
    study = _Study();
    addTearDown(study.changes.close);
    playback = MemoryVideoPlaybackCapability();
    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: playback,
          study: binding == null ? study : null,
          studyBinding: binding,
          localOcr: remote
              ? null
              : (bytes) async {
                  expect(bytes, _png);
                  return '光栅常数是相邻狭缝间距';
                },
          exportSlides: (slides, {onProgress}) async {
            final session = _Slides(slides, qr: qr);
            sessions.add(session);
            return session;
          },
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(status),
      ),
    );
  }

  testWidgets('直播不提供回放问答', (tester) async {
    await open(tester, ClassroomStatus.live);
    expect(find.byTooltip('课堂问答'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });
  testWidgets('明确接收方后才发送本节资料，引用定位到真实起点，摘要无播放按钮', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('课堂问答'));
    expect(find.textContaining('demo.example.org'), findsOneWidget);
    expect(find.textContaining('最多 3 条'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '如何点击时间点？');
    expect(study.calls, isEmpty);
    await tapAndSettle(tester, find.text('同意并发送'));
    final request = study.calls.single;
    expect(request.courseId, fixture.data.courseId);
    expect(request.subId, fixture.period(ClassroomStatus.replay).subId);
    expect(request.resourceGuid, 'fixtureTeacher');
    expect(request.transcript!.segments.last.beginMs, 3000);
    expect(request.summary!.chapters, isNotEmpty);
    expect(find.text('答案 [1]', findRichText: true), findsOneWidget);
    expect(find.textContaining('无时间标记'), findsOneWidget);
    final stamp = find.textContaining('回放 00:03');
    await tester.ensureVisible(stamp);
    await tapAndSettle(tester, stamp);
    expect(
      playback.lastPlayback!.state.value.position,
      const Duration(seconds: 3),
    );
    expect(find.text('课堂问答'), findsWidgets);
    expect(find.byTooltip('复制回答'), findsOneWidget);
    final input = find.byType(TextField).last;
    await tester.enterText(input, '那里还提到了什么？');
    expect(find.byTooltip('复制回答'), findsOneWidget);
    await tester.ensureVisible(find.text('同意并发送'));
    await tapAndSettle(tester, find.text('同意并发送'));
    expect(study.calls.last.history, [('如何点击时间点？', '答案 [1]')]);
    expect(find.byTooltip('复制回答'), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 4));
  });
  testWidgets('薄弱点需要自述，复习无证据不猜测，账号失效关闭问答', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('课堂问答'));
    await tapAndSettle(tester, find.text('薄弱点'));
    await tapAndSettle(tester, find.text('同意并发送'));
    expect(study.calls, isEmpty);
    expect(find.textContaining('请描述'), findsOneWidget);
    await tapAndSettle(tester, find.text('重点复习'));
    await tapAndSettle(tester, find.text('同意并发送'));
    expect(study.calls.single.task, RecordingStudyTask.review);
    expect(find.textContaining('没有找到可引用'), findsOneWidget);
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('同意并发送'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('课堂在播时启停助手，保留播放器、本机学习页及本机 OCR，问答入口随开关恢复', (tester) async {
    final binding = ValueNotifier<RecordingStudyService?>(null);
    addTearDown(binding.dispose);
    await open(tester, ClassroomStatus.replay, binding: binding);
    final player = playback.lastPlayback;
    expect(find.byTooltip('课堂问答'), findsNothing);
    binding.value = study;
    await tester.pumpAndSettle();
    expect(find.byTooltip('课堂问答'), findsOneWidget);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    await tapAndSettle(tester, find.widgetWithText(ChoiceChip, 'PPT'));
    await tapAndSettle(tester, find.text('本机识别全部'));
    binding.value = null;
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('问这一页'), findsNothing);
    expect(find.text('本机识别全部'), findsOneWidget);
    expect(find.textContaining('光栅常数是相邻狭缝间距'), findsOneWidget);
    expect(playback.lastPlayback, same(player));
    binding.value = study;
    await tester.pumpAndSettle();
    expect(find.text('问这一页'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    binding.value = null;
    await tester.pumpAndSettle();
    expect(find.byTooltip('课堂问答'), findsNothing);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    expect(find.textContaining('光栅常数是相邻狭缝间距'), findsOneWidget);
    expect(study.calls, isEmpty);
    expect(study.images, isEmpty);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('图上独有文字可自动命中 PPT 页码，按页提问后能点引用定位', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    await tapAndSettle(tester, find.widgetWithText(ChoiceChip, 'PPT'));
    await tester.enterText(find.byType(TextField).last, '光栅常数');
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 页 · 00:03'), findsNothing);
    await tapAndSettle(tester, find.text('本机识别全部'));
    expect(find.textContaining('第 1 页 · 00:03'), findsOneWidget);
    expect(find.textContaining('光栅常数是相邻狭缝间距'), findsOneWidget);
    expect(sessions.single.disposed, isTrue);
    expect(study.images, isEmpty);
    expect(study.calls, isEmpty);
    await tapAndSettle(tester, find.text('问这一页'));
    expect(find.textContaining('demo.example.org'), findsOneWidget);
    expect(find.textContaining('识别文字'), findsWidgets);
    await tester.enterText(find.byType(TextField).last, '光栅常数是什么？');
    await tapAndSettle(tester, find.text('同意并发送'));
    final request = study.calls.single;
    expect(request.slide!.page, 1);
    expect(request.slide!.text, '光栅常数是相邻狭缝间距');
    expect(request.transcript!.segments.single.beginMs, 3000);
    expect(request.summary!.summary, isNull);
    expect(request.summary!.chapters, isEmpty);
    final citation = find.textContaining('[1] PPT 识别');
    await tester.ensureVisible(citation);
    final teacher = playback.lastPlayback;
    await tapAndSettle(tester, citation);
    expect(playback.lastPlayback, isNot(same(teacher)));
    expect(
      playback.lastPlayback!.state.value.position,
      const Duration(seconds: 3),
    );
    expect(find.byTooltip('复制回答'), findsOneWidget);
    await tapAndSettle(tester, find.byType(CloseButton).last);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    expect(find.textContaining('光栅常数是相邻狭缝间距'), findsOneWidget);
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('本机学习'), findsOneWidget);
    expect(find.textContaining('光栅常数是相邻狭缝间距'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('回答正文中的引用编号可以直接点击定位', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('课堂问答'));
    await tester.enterText(find.byType(TextField).last, '如何点击时间点？');
    await tapAndSettle(tester, find.text('同意并发送'));
    final answer = find.text('答案 [1]', findRichText: true);
    await tester.ensureVisible(answer);
    final paragraph = tester.renderObject<RenderParagraph>(answer);
    final box = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 3, extentOffset: 6),
        )
        .single;
    await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
    await tester.pumpAndSettle();
    expect(
      playback.lastPlayback!.state.value.position,
      const Duration(seconds: 3),
    );
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('没有本机识别时只预览选中页，拒绝不外发，确认仅发一次且不启动对话', (tester) async {
    await open(tester, ClassroomStatus.replay, remote: true);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    await tapAndSettle(tester, find.widgetWithText(ChoiceChip, 'PPT'));
    expect(study.images, isEmpty);
    expect(sessions, isEmpty);
    for (final send in [false, true]) {
      final action = find.text('预览并授权此页').last;
      await tester.ensureVisible(action);
      // 编解码由引擎异步完成，等原图会话实际释放后再断言预览。
      await tester.runAsync(() async {
        await tester.tap(action);
        await Future<void>.value();
        await sessions.last.done.future.timeout(const Duration(seconds: 10));
      });
      await tester.pumpAndSettle();
      expect(sessions.last.slides.single.offsetMs, 3000);
      expect(sessions.last.disposed, isTrue);
      expect(find.textContaining('demo.example.org'), findsOneWidget);
      expect(study.images, isEmpty);
      await tapAndSettle(tester, find.text(send ? '同意发送这一页' : '不发送'));
      expect(study.images, hasLength(send ? 1 : 0));
    }
    expect(study.calls, isEmpty);
    expect(find.textContaining('图上专有的光栅常数'), findsOneWidget);
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('本机学习'), findsOneWidget);
    expect(find.textContaining('图上专有的光栅常数'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });
  testWidgets('签到二维码不对外提供预览或识别', (tester) async {
    await open(tester, ClassroomStatus.replay, remote: true, qr: true);
    await tapAndSettle(tester, find.byTooltip('本机学习'));
    await tapAndSettle(tester, find.widgetWithText(ChoiceChip, 'PPT'));
    await tapAndSettle(tester, find.text('预览并授权此页').first);
    expect(find.textContaining('跳过二维码 1 页'), findsOneWidget);
    expect(find.text('同意发送这一页'), findsNothing);
    expect(study.images, isEmpty);
    expect(sessions.single.disposed, isTrue);
    await tester.pump(const Duration(seconds: 4));
  });
}
