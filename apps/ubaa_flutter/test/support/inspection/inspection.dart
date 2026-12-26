part of 'backend.dart';

final class _InspectionData {
  _InspectionData(this._state, this.failingReads, this.beforeRead);
  final committedOperations = <WriteOperation>{};
  bool bykcSelected = false;
  final String _state;
  final Set<FeatureId>? failingReads;
  final Future<void> Function()? beforeRead;
  final Map<String, int> _inspectionLoads = <String, int>{};

  Future<void> _guardTypedRead(FeatureId feature, String view) async {
    final key = '${feature.name}/$view';
    final count = _inspectionLoads.update(
      key,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    if (beforeRead != null) {
      await beforeRead!();
    } else if (_state == 'loading') {
      await Future<void>.delayed(const Duration(seconds: 8));
    }
    if ((_state == 'first-error' && count == 1) ||
        (failingReads?.contains(feature) ?? (_state == 'stale' && count > 1))) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
  }

  Future<ReadResult<SpocAssignments>> readSpocAssignments() async {
    await _guardTypedRead(FeatureId.spoc, 'summary');
    if (_state == 'empty') {
      return const ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: <SpocAssignmentSummary>[],
        ),
      );
    }
    final count = _state == 'many' ? 40 : 1;
    final titleBase = _state == 'long'
        ? '第三章：算法复杂度练习——跨学科探索与实践中的长标题展示和换行检查'
        : '第三章：算法复杂度练习';
    return ReadResult<SpocAssignments>(
      resolvedRoute: ConnectionMode.direct,
      data: SpocAssignments(
        termCode: '2026-2027-1',
        assignments: [
          for (var i = 0; i < count; i++)
            SpocAssignmentSummary(
              assignmentId: i == 0 ? 'assignment-demo' : 'assignment-demo-$i',
              courseId: 'course-demo',
              courseName: '数据结构与算法（合成课程）',
              teacherName: '示例教师甲',
              title: _state == 'many' ? '$titleBase（合成条目 ${i + 1}）' : titleBase,
              startTime: '2026-09-07 08:00',
              dueTime: '2099-09-14 23:59',
              score: '100',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
        ],
      ),
    );
  }

  Future<ReadResult<SpocAssignmentDetail>> readSpocDetail(
    String assignmentId,
  ) async {
    await _guardTypedRead(FeatureId.spoc, 'spocDetail');
    return ReadResult<SpocAssignmentDetail>(
      resolvedRoute: ConnectionMode.direct,
      data: SpocAssignmentDetail(
        assignmentId: assignmentId,
        courseId: 'course-demo',
        courseName: '数据结构与算法（合成课程）',
        teacherName: '示例教师甲',
        title: _state == 'long'
            ? '第三章：算法复杂度练习——跨学科探索与实践中的长标题展示和换行检查'
            : '第三章：算法复杂度练习',
        startTime: '2026-09-07 08:00',
        dueTime: '2099-09-14 23:59',
        score: '100',
        submissionStatus: SpocSubmissionStatus.unsubmitted,
        submissionStatusText: '未提交',
        contentPlainText: '这是一份合成作业，用于核对正文与换行。',
        submitModes: const <String>[],
        allowedExtensions: const <String>[],
        isGroupAssignment: false,
      ),
    );
  }

  Future<ReadResult<List<JudgeAssignmentSummary>>> readJudgeSummaries(
    bool includeExpired,
  ) async {
    await _guardTypedRead(FeatureId.judge, 'summary');
    if (_state == 'empty') {
      return const ReadResult<List<JudgeAssignmentSummary>>(
        resolvedRoute: ConnectionMode.direct,
        data: <JudgeAssignmentSummary>[],
      );
    }
    final count = _state == 'many' ? 40 : 1;
    final titleBase = _state == 'long'
        ? '实验二：树与递归——跨学科探索与实践中的长标题展示和换行检查'
        : '实验二：树与递归';
    return ReadResult<List<JudgeAssignmentSummary>>(
      resolvedRoute: ConnectionMode.direct,
      data: [
        for (var i = 0; i < count; i++)
          JudgeAssignmentSummary(
            courseId: 'course-demo',
            courseName: '数据结构与算法（合成课程）',
            assignmentId: i == 0 ? 'assignment-demo' : 'assignment-demo-$i',
            title: _state == 'many' ? '$titleBase（合成条目 ${i + 1}）' : titleBase,
            startTime: '2026-09-07 08:00',
            dueTime: '2099-09-14 23:59',
            maxScore: '100',
            myScore: '40',
            totalProblems: 5,
            submittedCount: 2,
            submissionStatus: JudgeSubmissionStatus.partial,
            submissionStatusText: '部分提交',
          ),
      ],
    );
  }

  Future<ReadResult<JudgeAssignmentDetail>> readJudgeDetail(
    String courseId,
    String assignmentId,
  ) async {
    await _guardTypedRead(FeatureId.judge, 'judgeDetail');
    return ReadResult<JudgeAssignmentDetail>(
      resolvedRoute: ConnectionMode.direct,
      data: JudgeAssignmentDetail(
        courseId: courseId,
        courseName: '数据结构与算法（合成课程）',
        assignmentId: assignmentId,
        title: _state == 'long' ? '实验二：树与递归——跨学科探索与实践中的长标题展示和换行检查' : '实验二：树与递归',
        startTime: '2026-09-07 08:00',
        dueTime: '2099-09-14 23:59',
        maxScore: '100',
        myScore: '40',
        totalProblems: 5,
        submittedCount: 2,
        submissionStatus: JudgeSubmissionStatus.partial,
        submissionStatusText: '部分提交',
        contentPlainText: '这是一份合成作业，用于核对正文与换行。',
        problems: const <JudgeProblem>[
          JudgeProblem(
            name: '题目一：二叉树遍历',
            score: '20',
            maxScore: '20',
            status: JudgeSubmissionStatus.submitted,
            statusText: '已通过',
          ),
          JudgeProblem(
            name: '题目二：递归边界',
            score: '0',
            maxScore: '20',
            status: JudgeSubmissionStatus.unsubmitted,
            statusText: '未通过',
          ),
        ],
      ),
    );
  }

  Future<FeatureResult> read(FeatureId feature, FeatureQuery query) async {
    final key = '${feature.name}/${query.view.name}';
    final count = _inspectionLoads.update(
      key,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    if (beforeRead != null) {
      await beforeRead!();
    } else if (_state == 'loading') {
      await Future<void>.delayed(const Duration(seconds: 8));
    }
    if ((_state == 'first-error' && count == 1) ||
        (failingReads?.contains(feature) ?? (_state == 'stale' && count > 1))) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    if (_state == 'empty') {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    final details = _details(feature, query);
    // 大量模式只检验只读密度，不复制同一目标的写 action。
    final expanded = _state == 'many' && details.isNotEmpty
        ? List<FeatureDetail>.generate(40, (index) {
            final item = details[index % details.length];
            return FeatureDetail(
              title: '${item.title}（合成条目 ${index + 1}）',
              subtitle: item.subtitle,
              fields: item.fields,
              presentation: item.presentation,
              readNavigation: item.readNavigation,
            );
          })
        : details;
    final paged =
        <FeatureQueryView>{
          FeatureQueryView.libbookBookings,
          FeatureQueryView.cgyyOrders,
          FeatureQueryView.ygdkRecords,
        }.contains(query.view) ||
        (feature == FeatureId.bykc && query.view == FeatureQueryView.summary);
    if (query.size <= 0) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final page = query.page <= 0 ? 1 : query.page;
    if (page <= 0) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final visible = paged
        ? expanded.skip((page - 1) * query.size).take(query.size).toList()
        : expanded;
    final pagination = paged
        ? FeaturePagination(
            page: page,
            size: query.size,
            total: expanded.length,
            hasMore: page * query.size < expanded.length,
          )
        : null;
    if (visible.isEmpty) {
      return FeatureResult.empty(
        resolvedRoute: ConnectionMode.direct,
        pagination: pagination,
      );
    }
    return FeatureResult.success(
      summary:
          feature == FeatureId.ygdk && query.view == FeatureQueryView.summary
          ? '学期进度 8/30'
          : '${expanded.length} 项 · 合成巡检数据',
      details: visible,
      resolvedRoute: ConnectionMode.direct,
      pagination: pagination,
    );
  }

  String _day(DateTime? date) {
    if (date == null) throw const BackendException(UbaaErrorCode.invalidInput);
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  String _required(String? value) {
    if (value == null || value.trim().isEmpty) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    return value;
  }

  FeatureDetail _item(
    String title,
    Map<String, String> fields, {
    String? subtitle,
    FeaturePresentation? presentation,
    FeatureReadNavigation? readNavigation,
    List<FeatureAction> actions = const <FeatureAction>[],
  }) => FeatureDetail(
    title: _state == 'long' ? '$title——跨学科探索与实践中的长标题展示和换行检查' : title,
    subtitle: subtitle,
    fields: fields.entries
        .map((entry) => FeatureField(label: entry.key, value: entry.value))
        .toList(growable: false),
    actions: actions,
    presentation: presentation,
    readNavigation: readNavigation,
  );

  List<FeatureDetail> _details(FeatureId feature, FeatureQuery q) {
    final v = q.view;
    switch (feature) {
      case FeatureId.hangzhouCgyy:
        return [FeatureDetail(title: feature.title)];
      case FeatureId.schedule:
      case FeatureId.exam:
      case FeatureId.grades:
      case FeatureId.classroom:
        return _academicDetails(feature, q);
      case FeatureId.spoc:
      case FeatureId.judge:
        return const <FeatureDetail>[];
      case FeatureId.signin:
        final completed =
            committedOperations.contains(WriteOperation.signinPerform) ||
            committedOperations.contains(WriteOperation.signinCommitScan);
        if ((v == FeatureQueryView.signinCompleted && !completed) ||
            (v == FeatureQueryView.signinPending && completed)) {
          return [];
        }
        return [
          _item(
            '数据结构与算法 · 每日课程',
            {'课程 ID': 'signin-course', '上课状态': completed ? '已上课' : '未上课'},
            subtitle: '示例教师甲',
            actions: completed
                ? const []
                : const <FeatureAction>[
                    SigninPerformAction(
                      scheduleId: 'signin-course',
                      eligibility: ActionEligibility.allowed,
                    ),
                  ],
          ),
        ];
      case FeatureId.evaluation:
        final evaluated = committedOperations.contains(
          WriteOperation.evaluationSubmitCourses,
        );
        if (v == FeatureQueryView.evaluationPending && evaluated) return [];
        return [
          _item(
            '离散数学',
            {
              '状态': evaluated ? '已评' : '待评',
              '课程 ID': 'task-evaluation_questionnaire-evaluation_K-EVAL_teacher-evaluation',
            },
            subtitle: '示例教师乙',
            actions: evaluated
                ? const []
                : const <FeatureAction>[
                    EvaluationSubmitAction(
                      eligibility: ActionEligibility.allowed,
                      target: EvaluationSubmitTarget(
                        rwid: 'task-evaluation',
                        wjid: 'questionnaire-evaluation',
                        kcdm: 'K-EVAL',
                        bpdm: 'teacher-evaluation',
                      ),
                    ),
                  ],
          ),
        ];
      case FeatureId.bykc:
        if (v == FeatureQueryView.bykcProfile) {
          return [
            _item('博雅个人资料', {
              '用户 ID': '99',
              '姓名': '合成同学',
              '学号': '2020000099',
              '学院': '示例学院',
            }),
          ];
        }
        if (v == FeatureQueryView.bykcStatistics) {
          return [
            _item('科学素养', {'要求数量': '8', '通过数量': '5', '达标': '否'}),
            _item('文化艺术', {'要求数量': '4', '通过数量': '4', '达标': '是'}),
          ];
        }
        return [
          _item(
            '从星空到深空：航天探索讲座',
            {
              '课程 ID': '42',
              '地点': '合成报告厅',
              '状态': bykcSelected ? '已选' : '可选',
              '已选人数': '36',
              '容量': '80',
              '开始': '2026-09-12 14:00',
              '结束': '2026-09-12 16:00',
              '选课截止': '2026-09-11 18:00',
              '退选截止': '2026-09-11 12:00',
              if (v == FeatureQueryView.bykcChosenCourses) ...{
                '上课状态': '未上课',
                '可上课': '是',
                '可下课': '是',
                '位置要求': '无需位置',
              },
            },
            subtitle: '科学素养 · 示例教师丙',
            actions: <FeatureAction>[
              BykcSelectAction(
                courseId: 42,
                eligibility: bykcSelected
                    ? ActionEligibility.denied
                    : ActionEligibility.allowed,
              ),
              BykcDeselectAction(
                courseId: 42,
                eligibility: bykcSelected
                    ? ActionEligibility.allowed
                    : ActionEligibility.denied,
              ),
              const BykcSignAction(
                courseId: 42,
                kind: BykcSignKind.signIn,
                eligibility: ActionEligibility.allowed,
                requiresCoordinates: false,
              ),
              const BykcSignAction(
                courseId: 42,
                kind: BykcSignKind.signOut,
                eligibility: ActionEligibility.allowed,
                requiresCoordinates: false,
              ),
            ],
          ),
        ];
      case FeatureId.libbook:
        if (v == FeatureQueryView.summary) {
          return [
            _item('合成校区图书馆', {
              '馆 ID': 'library-1',
              '空闲座位': '126',
              '总座位': '320',
              '楼层数': '4',
            }),
          ];
        }
        if (v == FeatureQueryView.libbookAreas) {
          return [
            _item('二层安静阅览区', {
              '分区 ID': 'area-1',
              '楼层 ID': 'floor-2',
              '空闲座位': '42',
              '总座位': '80',
            }, subtitle: '合成校区图书馆'),
          ];
        }
        if (v == FeatureQueryView.libbookAreaDetail) {
          return [
            _item('二层安静阅览区', {
              '分区 ID': 'area-1',
              '可用日期': '2026-09-02、2026-09-03',
              '时段': '10:00–12:00、14:00–16:00',
            }),
          ];
        }
        if (v == FeatureQueryView.libbookBookings) {
          return [
            _item(
              '合成图书馆 · A018',
              {
                '预约 ID': 'booking-1',
                '座位': 'A018',
                '日期': '2026-09-02',
                '时段': '10:00–12:00',
                '状态码': '1',
                '状态': '有效',
                '可取消': '是',
              },
              subtitle: '二层安静阅览区',
              actions: [
                LibbookCancelAction(
                  bookingId: 'booking-1',
                  page: q.page <= 0 ? 1 : q.page,
                  limit: q.size,
                  eligibility: ActionEligibility.allowed,
                ),
              ],
            ),
          ];
        }
        final reserve = LibbookReserveAction(
          areaId: _required(q.areaId),
          seatId: 'seat-1',
          day: _day(q.date),
          segment: _required(q.segment),
          startTime: _required(q.startTime),
          endTime: _required(q.endTime),
          eligibility: ActionEligibility.allowed,
        );
        return [
          _item(
            '靠窗座位 A018',
            {
              '分区 ID': reserve.areaId,
              '座位 ID': reserve.seatId,
              '日期': reserve.day,
              '时段': reserve.segment,
              '开始时间': reserve.startTime,
              '结束时间': reserve.endTime,
              '可预约': '是',
              '状态': '空闲',
            },
            actions: [reserve],
          ),
        ];
      case FeatureId.cgyy:
        if (v == FeatureQueryView.summary) {
          return [
            _item('合成研讨楼', {
              '站点 ID': '3',
              '校区': '合成校区',
              '座位数': '24',
              '空间数': '6',
              '开放开始': '2026-09-01',
              '开放结束': '2026-12-31',
            }),
          ];
        }
        if (v == FeatureQueryView.cgyyPurposeTypes) {
          return [
            _item('小组研讨', {'用途编号': '1', '来源': '研讨室用途'}),
          ];
        }
        if (v == FeatureQueryView.cgyyLockCode) {
          return [
            _item('门锁状态', {'可用': '是'}),
          ];
        }
        if (v == FeatureQueryView.cgyyOrders ||
            v == FeatureQueryView.cgyyOrderDetail) {
          return [
            _item(
              '合成研讨楼 · 4 号研讨室',
              {
                '订单编号': '17',
                '校区': '合成校区',
                '日期': '2099-01-01',
                '开始': '2099-01-01 10:00:00',
                '结束': '2099-01-01 11:00:00',
                '用途': '小组研讨',
                '参与人数': '2',
                '订单状态': '1',
                '审核状态': '1',
              },
              actions: const <FeatureAction>[
                CgyyCancelAction(
                  orderId: 17,
                  state: CgyyOrderState.established,
                  targetOrderId: 17,
                  eligibility: ActionEligibility.allowed,
                ),
              ],
            ),
          ];
        }
        if (q.siteId == null || q.siteId! <= 0) {
          throw const BackendException(UbaaErrorCode.invalidInput);
        }
        final reservationDate = _day(q.date);
        return [
          _item(
            '4 号研讨室',
            {
              '站点 ID': '${q.siteId}',
              '日期': reservationDate,
              '空间 ID': '4',
              '空间组 ID': '9',
              '时段 ID': '5',
              '开始时间': '10:00',
              '结束时间': '11:00',
              '可预约': '是',
            },
            actions: [
              CgyyReserveAction(
                venueSiteId: q.siteId!,
                reservationDate: reservationDate,
                spaceId: 4,
                timeId: 5,
                venueSpaceGroupId: 9,
                timeOrdinal: 0,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
        ];
      case FeatureId.ygdk:
        if (v == FeatureQueryView.ygdkRecords) {
          return [
            _item('操场慢跑', {
              '记录编号': '101',
              '开始时间': '2026-09-07 17:00',
              '结束时间': '2026-09-07 17:30',
              '地点': '合成田径场',
              '公开状态': '不公开',
              '图片数量': '1',
            }, subtitle: '2026-09-07'),
          ];
        }
        return [
          _item(
            '操场慢跑',
            {'项目编号': '7', '类型': '1'},
            actions: const <FeatureAction>[
              YgdkSubmitAction(
                classifyId: 31,
                itemId: 7,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
        ];
    }
  }
}
