import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiBusiness, BridgeRecordTopic;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../store/resource_keys.dart';
import '../business/targets.dart' show businessLabel;
import 'intent.dart';
import 'reader.dart';

/// 只读清单。业务标识仅用于沿现行课程或目录下钻，不读取媒体、文件正文、下载地址或分享凭据。
extension RecordCatalog on RecordRead {
  Future<void> learning() async {
    final list = await core(CoreSlotId.spocCourses, store.spocCourses);
    if (list == null) return;
    final target = selection.target;
    final hits = list
        .where(
          (c) => target != null
              ? c.courseId == target.parent
              : businessLabel([
                  c.name,
                  c.teacher,
                ]).toLowerCase().contains(selection.filter.toLowerCase()),
        )
        .toList();
    if (hits.isEmpty) return;
    if (hits.length != 1) {
      for (final c in hits) {
        if (c.courseId.isNotEmpty) {
          selection.links[rows.length] = RecordScope(
            kind,
            target: (parent: c.courseId, id: '', title: c.name),
            day: selection.day,
            period: selection.period,
            extra: selection.extra,
          );
        }
        add(c.name, c.teacher ?? '未标明教师');
      }
      note = '请补充要查看的课程或教师。';
      choose = true;
      return;
    }
    final course = hits.single;
    if (course.courseId.isEmpty ||
        target != null && target.id.isEmpty && target.title != course.name) {
      unavailable('没有可核实的课程入口。');
      return;
    }
    await check();
    range = course.name;
    if (kind == BridgeRecordTopic.courseFiles) {
      final service = client.spocFiles;
      if (service == null) {
        unavailable('课程资料暂不可用。');
        return;
      }
      await _files(course, service);
    } else {
      final service = client.classroom;
      if (service == null) {
        unavailable('课堂目录暂不可用。');
        return;
      }
      final catalog = (await service.catalog(course.courseId)).data;
      range = businessLabel([course.name, catalog.termName]);
      String wall(int seconds) => homeCampusTime(
        DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
      ).toString().split('.').first;
      for (final s in catalog.sessions) {
        final status = switch (s.status) {
          ClassroomStatus.live => '直播中',
          ClassroomStatus.replay => '可回放',
          ClassroomStatus.noReplay => '无回放',
          ClassroomStatus.upcoming => '未开始',
          ClassroomStatus.tencentMeeting => '腾讯会议',
          ClassroomStatus.other => '状态未知',
        };
        final start = wall(s.startSecs);
        final week = s.week == null ? null : '第${s.week}周';
        if (!_nested(businessLabel([s.title, week, s.lecturer, status])) ||
            !selection.when(start: start, end: wall(s.endSecs))) {
          continue;
        }
        if (s.status == ClassroomStatus.replay)
          file(
            (parent: course.courseId, id: s.subId, title: s.title),
            [BridgeAiBusiness.classroomPptExport],
          );
        add(
          s.title,
          businessLabel([week, start, status, s.lecturer]),
          location: s.room,
        );
      }
    }
    coverage.add('课程系统在线读取');
  }

  bool _nested(String value) =>
      value.toLowerCase().contains(selection.extra.toLowerCase());

  Future<void> _files(SpocCourse course, SpocFilesService service) async {
    final target = selection.target;
    final folder = target != null && target.id.isNotEmpty ? target.id : null;
    final files = (await service.courseFiles(
      course.courseId,
      folderId: folder,
    )).data;
    range += ' · ${folder == null ? "课程根目录" : target!.title}';
    for (final f in files) {
      if (!_nested(f.name)) continue;
      if (f.isFolder && f.id.isNotEmpty) {
        selection.links[rows.length] = RecordScope(
          kind,
          target: (parent: course.courseId, id: f.id, title: f.name),
        );
      }
      if (!f.isFolder &&
          f.downloadAllowed &&
          (folder == null || selection.nestedFiles))
        file(
          (parent: course.courseId, id: f.id, title: f.name),
          [BridgeAiBusiness.courseDownload],
        );
      add(
        f.name,
        businessLabel([
          if (f.isFolder) '文件夹' else if (f.downloadAllowed) '可下载' else '未开放下载',
          f.sizeText,
          f.uploadedAtText,
        ]),
      );
    }
  }

  Future<void> exerciseProgress() async {
    final data = await core(CoreSlotId.ygdk, store.ygdk);
    final summary = data?.overview;
    if (summary is! YgdkOverview) {
      unavailable('未取得打卡统计。');
      return;
    }
    range = summary.termName ?? summary.classifyName;
    for (final (name, done, goal) in [
      ('本学期', summary.termCount, summary.termTarget),
      ('本月', summary.monthCount, summary.monthTarget),
      ('本周', summary.weekCount, summary.weekTarget),
      ('今天', summary.dayCount, null),
    ]) {
      if (done != null) add(name, goal == null ? '$done 次' : '$done / $goal 次');
    }
  }

  Future<void> tasks() async {
    final evaluation = kind == BridgeRecordTopic.evaluation;
    final data = evaluation
        ? await core(CoreSlotId.evaluation, store.evaluation)
        : await core(CoreSlotId.signinToday, store.signinToday);
    if (data == null) return;
    if (data.overview case EvaluationProgressOverview p) {
      range =
          '已评 ${p.evaluatedCourses} / ${p.totalCourses} · 待评 ${p.pendingCourses}';
    }
    for (final row in data.details) {
      final p = row.presentation;
      if (evaluation && p is EvaluationCoursePresentation) {
        final state = p.isEvaluated ? '已评教' : '待评教';
        if (matches([row.title, row.subtitle, state])) {
          final submit = row.action<EvaluationSubmitAction>();
          if (!p.isEvaluated && submit != null && submit.hasCanonicalTarget) {
            action(BridgeAiBusiness.evaluation, (
              submit.target!.selectionKey,
              data.resolvedRoute,
            ));
          }
          add(row.title, businessLabel([row.subtitle, state]));
        }
      } else if (!evaluation && p is SigninPresentation) {
        final state = switch (signinPhase(
          p,
          homeCampusTime(store.currentTimestamp()),
        )) {
          SigninPhase.completed || SigninPhase.completedOpen => '已签到',
          SigninPhase.upcoming => '未开始',
          SigninPhase.open => '签到时段内',
          SigninPhase.ended => '已结束',
          SigninPhase.unknown => '状态待核实',
        };
        if (matches([row.title, state])) {
          if (p.courseId.isNotEmpty &&
              signinPhase(p, homeCampusTime(store.currentTimestamp())) ==
                  SigninPhase.open)
            action(BridgeAiBusiness.scanSignin, (
              p.courseId,
              p.actionTarget,
              data.resolvedRoute,
            ));
          add(
            row.title,
            businessLabel([p.classBeginTime, p.classEndTime, state]),
          );
        }
      }
    }
  }

  Future<void> drive() async {
    final service = client.bhpan;
    if (service == null) {
      unavailable('云盘暂不可用。');
      return;
    }
    if (kind == BridgeRecordTopic.driveShares) return _shares(service);
    final trash = kind == BridgeRecordTopic.driveTrash;
    final roots = kind == BridgeRecordTopic.driveRoots;
    final target = selection.target;
    final view = trash
        ? BhpanReadView.recycle
        : roots
        ? BhpanReadView.roots
        : BhpanReadView.personalRoot;
    var data = await service.read(
      target == null
          ? BhpanRead(view)
          : BhpanRead(BhpanReadView.directory, target: target.id),
    );
    range =
        target?.title ??
        (trash
            ? '回收站'
            : roots
            ? '文档库'
            : '个人根目录');
    var parent = target?.id ?? '';
    if (target == null && view == BhpanReadView.personalRoot) {
      final root = data.items.singleOrNull;
      if (root == null ||
          !root.isFolder ||
          root.scope != BhpanScope.personal ||
          root.handle.isEmpty) {
        unavailable('无法核实个人云盘根目录。');
        return;
      }
      parent = root.handle;
      data = await _directory(service, data, parent);
    }
    if (!trash && !roots && selection.extra.isNotEmpty) {
      final folder = data.items
          .where(
            (f) =>
                f.scope == BhpanScope.personal &&
                f.isFolder &&
                f.name == selection.filter,
          )
          .singleOrNull;
      if (folder == null ||
          folder.handle.isEmpty ||
          data.range == BhpanListRange.firstHundred &&
              data.items.length >= 100) {
        choose = true;
        note = '请指定个人根目录中唯一的文件夹名称。';
        return;
      }
      data = await _directory(service, data, folder.handle);
      range = folder.name;
      parent = folder.handle;
    }
    _driveRows(data, parent, trash, roots);
  }

  Future<BhpanPage> _directory(
    BhpanService service,
    BhpanPage source,
    String handle,
  ) async {
    await check();
    final next = await service.read(
      BhpanRead(BhpanReadView.directory, target: handle),
    );
    if (next.route != source.route) throw RecordRevoked();
    return next;
  }

  void _driveRows(BhpanPage data, String parent, bool trash, bool roots) {
    observe(data.fetchedAt, const Duration(minutes: 4));
    if (data.range == BhpanListRange.firstHundred && data.items.length >= 100) {
      partial = true;
      coverage.add('仅前 100 项');
    }
    for (final file in data.items) {
      if (file.scope != (trash ? BhpanScope.recycle : BhpanScope.personal)) {
        continue;
      }
      if (!trash && !roots && selection.extra.isNotEmpty
          ? !_nested(file.name)
          : !matches([file.name])) {
        continue;
      }
      if (!trash && file.isFolder && file.handle.isNotEmpty) {
        selection.links[rows.length] = RecordScope(
          kind,
          target: (parent: '', id: file.handle, title: file.name),
        );
      }
      this.file(
        (parent: parent, id: file.handle, title: file.name),
        trash
            ? [
                BridgeAiBusiness.bhpanRestore,
                BridgeAiBusiness.bhpanDeleteForever,
              ]
            : [
                BridgeAiBusiness.bhpanDownload,
                BridgeAiBusiness.bhpanPreview,
                BridgeAiBusiness.bhpanRename,
                BridgeAiBusiness.bhpanCopy,
                BridgeAiBusiness.bhpanMove,
                BridgeAiBusiness.bhpanRecycle,
                BridgeAiBusiness.bhpanCreateShare,
              ],
      );
      add(
        file.name,
        businessLabel([
          file.isFolder ? '文件夹' : '文件',
          if (file.bytes != null) '${file.bytes} 字节',
          file.modifiedAt?.toLocal(),
        ]),
      );
    }
  }

  Future<void> _shares(BhpanService service) async {
    for (final share in await service.shares()) {
      if (matches([share.title])) {
        file(
          (parent: '', id: share.handle, title: share.title),
          [
            BridgeAiBusiness.bhpanUpdateShare,
            BridgeAiBusiness.bhpanCancelShare,
            BridgeAiBusiness.bhpanCopyLink,
          ],
        );
        add(
          share.title,
          share.expiresAt == bhpanNeverExpires
              ? '长期有效'
              : '到期 ${share.expiresAt}',
        );
      }
    }
  }

  Future<void> printing() async {
    final service = client.cloudPrint;
    if (service == null) {
      unavailable('云打印暂不可用。');
      return;
    }
    if (!service.isCurrent) throw RecordRevoked();
    if (kind == BridgeRecordTopic.printStations) {
      for (final s in await service.stations()) {
        if (matches([
          s.name,
          s.group,
          s.state,
          ...s.papers,
          ...s.capabilities,
        ])) {
          add(
            s.name,
            businessLabel([s.state, ...s.papers, ...s.capabilities]),
            location: s.group,
          );
        }
      }
    } else if (kind == BridgeRecordTopic.printDocuments ||
        kind == BridgeRecordTopic.printScans) {
      for (final d in await service.documents(
        scans: kind == BridgeRecordTopic.printScans,
      )) {
        if (matches([d.name, d.date])) {
          if (!d.expired)
            file(
              (parent: '', id: d.id, title: d.name),
              kind == BridgeRecordTopic.printScans
                  ? [
                      BridgeAiBusiness.scanSave,
                      BridgeAiBusiness.scanPreview,
                      BridgeAiBusiness.scanDelete,
                    ]
                  : [
                      BridgeAiBusiness.printPreview,
                      BridgeAiBusiness.printDelete,
                    ],
            );
          add(
            d.name,
            businessLabel([
              d.date,
              d.time,
              if (d.pages != null) '${d.pages} 页',
              if (d.expired) '已过期',
            ]),
          );
        }
      }
    } else {
      final mode = kind == BridgeRecordTopic.printHistory
          ? PrintRecordKind.print
          : kind == BridgeRecordTopic.copyHistory
          ? PrintRecordKind.copy
          : PrintRecordKind.scan;
      final now = homeCampusTime(store.currentTimestamp());
      final end = selection.day == null
          ? DateTime(now.year, now.month, now.day)
          : homeParseDate(selection.day!)!;
      final start = selection.day == null
          ? DateTime(now.year, now.month, now.day - 29)
          : end;
      final result = await service.records(start, end, mode, selection.page);
      range =
          '${homeDateKey(start)} – ${homeDateKey(end)} · 第 ${selection.page} 页';
      partial = selection.page > 1 || result.totalPages > 1;
      for (final r in result.items) {
        add(
          '${r.date} ${r.time}',
          businessLabel([
            '${r.pages} 页',
            r.paper,
            '校园卡 ${(r.cardCents / 100).toStringAsFixed(2)} 元',
          ]),
        );
      }
    }
    if (!service.isCurrent) throw RecordRevoked();
    coverage.add('云打印在线读取');
  }
}
