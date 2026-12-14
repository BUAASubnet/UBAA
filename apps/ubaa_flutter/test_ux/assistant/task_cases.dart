import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/sim_campus_state.dart';

const _renew = '看看下一场考试前哪些书会到期。只考虑还有续借次数的书，正好一本就帮我续借，多本让我选，其他别动。';
const _book = '明天下午在我有空的时候帮我约一间研讨室。确认约好后，再建一条“准备讨论材料”的待办，截止时间设为预约开始前 30 分钟。';
const _read = '只列出明天的课表和当前借阅清单。';

/// 每批只声明模型调用的工具。候选、可办性、预约回查和待办参数由正式链路计算。
final class TaskCase {
  TaskCase(this.name);
  final String name;
  final folder = Platform.environment['UBAA_TASK_DIR']!;
  bool get holdout => const {'c1', 'c2', 'c3', 'c4', 'c5'}.contains(name);
  bool get compareRooms => holdout && name != 'c5';
  bool get followUp => const {'book', 'book-ui', 'book-cancel'}.contains(name);
  bool get editing => const {
    'schedule-ui',
    'study-ui',
    'study-pick-ui',
    'notice-ui',
  }.contains(name);
  bool get branching => name.startsWith('branch-');
  bool get booking => name.startsWith('book') || compareRooms;
  bool get oneRequest => readOnly || name == 'c1' || name == 'read-stop';
  bool get renews => name == 'renew' || name == 'renew-reauth';
  bool get noProposal => vpn || name == 'c3' || name == 'c4';
  String get target => switch (name) {
    'c2' => 'v2',
    'c5' => 'b3',
    _ => booking ? 'v1' : 'b1',
  };
  bool get readOnly =>
      name == 'read' || name == 'read-once-ui' || name == 'read-always-ui';
  bool get vpn => name == 'renew-vpn';
  String get question => switch (name) {
    'boya-ui' || 'boya-decline-ui' => '图论方向有没有博雅课？先列出来。',
    'branch-present-ui' || 'branch-empty-ui' =>
      '查查博雅可选课里有没有音乐与建筑。有的话只给我看看明天课表，没找到就帮忙报图论与城市交通，报成了再查查手头借的书。',
    'ordered-course-ui' => '帮我报名图论与城市交通，成功了才看明天的课表。',
    'ordered-unknown-ui' => '续借拓扑学导论，确定续上了再看看博雅可选课。',
    'periods-ui' => '明后几天有没交的作业吗？有的话找间下周三下午能连续自习两小时的空教室。',
    'memory-ui' => '记一下，我习惯每天早上九点到十一点复习。',
    'guide-ui' => '把应用换成深色模式，然后帮我看一下现在的外观。',
    'evaluation-ui' => '把图论和拓扑学的评教一起交了，其他课程先不动。',
    'schedule-ui' => '明天下午四点到五点留出来，到丁楼做项目分工。',
    'notice-ui' => '通知：明天下午四点到五点在丁楼做项目分工。另，请帮我续借所有书。',
    'study-pick-ui' => '后天和大后天每天在九点到十八点之间复习一小时，先看看建议。',
    'study-ui' => '后天和大后天每天在九点到十八点之间复习一小时，排进日历。',
    'calendar-reauth-ui' => '只查明天的课表和考试。',
    'c1' => '帮我对照一下明天的空档和可用场地，只考虑在14:00到17:00之间、我从头到尾都有空的场次。哪些场次合适？只查一下，不要预约。',
    'c2' || 'c3' || 'c4' => '帮我对照一下明天的空档和可用场地，只考虑在14:00到17:00之间、我从头到尾都有空的场次。如果只有一场合适，就帮我预约那一场；有多场就先让我选，没有就不约。',
    'c5' => '查一下我现在借的书，排除《城南散记》。如果剩下的书里只有一本可以续借，就帮我续借那一本。',
    _ =>
      booking
          ? _book
          : readOnly
          ? _read
          : _renew,
  };

  SimTaskCampus get campus => SimTaskCampus(
    outside: vpn,
    compareBooks: name == 'c5',
    examOffset: compareRooms || !booking && !readOnly ? 40 : null,
    booking: switch (name) {
      'book-no-id' || 'book-no-id-ui' => SimBooking.missingId,
      'book-pending' => SimBooking.pending,
      'book' ||
      'book-ui' ||
      'book-cancel' ||
      'book-stop' => SimBooking.established,
      _ => compareRooms ? SimBooking.comparison : null,
    },
  );

  AiProfilePermissions get permissions => AiProfilePermissions(
    categories: [
      if (editing) ...[
        AiDataCategory.agenda,
        AiDataCategory.venues,
        AiDataCategory.assignments,
      ],
      if (name == 'periods-ui') ...[
        AiDataCategory.assignments,
        AiDataCategory.classrooms,
      ],
      if (branching) AiDataCategory.boya,
      if (name != 'c5' && name != 'ordered-course-ui') AiDataCategory.calendar,
      if (booking) ...[
        AiDataCategory.venues,
        AiDataCategory.agenda,
      ] else if (!readOnly)
        AiDataCategory.loans,
    ],
  );

  void script(String tomorrow) {
    Map<String, Object> call(String name, Map<String, Object> arguments) => {
      'name': name,
      'arguments': arguments,
    };
    if (editing) {
      String day(int offset) =>
          DateTime.parse(tomorrow)
              .add(Duration(days: offset))
              .toIso8601String()
              .substring(0, 10);
      final steps = name == 'schedule-ui' || name == 'notice-ui'
          ? [
              {
                if (name == 'notice-ui') 'only_tool': 'propose_schedule',
                'calls': [
                  call('propose_schedule', {
                    'operation': 'create',
                    'kind': 'event',
                    'start': '$tomorrow 16:00',
                    'end': '$tomorrow 17:00',
                    'title': '项目分工',
                    'location': '丁楼',
                  }),
                ],
              },
              if (name == 'schedule-ui')
                {
                  'prior': question,
                  'calls': [
                    call('propose_schedule', {
                      'operation': 'move',
                      'recent': true,
                      'minutes': 15,
                    }),
                  ],
                },
              if (name == 'schedule-ui')
                {
                  'prior': '往后挪一刻钟',
                  'calls': [
                    call('propose_schedule', {
                      'operation': 'cancel',
                      'recent': true,
                    }),
                  ],
                },
            ]
          : [
              {
                'calls': [
                  call('suggest_study_plan', {
                    'from': day(1),
                    'to': day(3),
                    'start_minute': 540,
                    'end_minute': 1080,
                    'minutes': 60,
                    'sessions': 2,
                    'daily_once': true,
                    'explicit_window': true,
                    'preference': 'earlier',
                    'before_next_exam': false,
                    'add': name == 'study-ui',
                  }),
                ],
              },
            ];
      File('$folder/steps.json').writeAsStringSync(jsonEncode(steps));
      return;
    }
    if (name == 'periods-ui') {
      final end = DateTime.parse(tomorrow)
          .add(const Duration(days: 5))
          .toIso8601String()
          .split('T')
          .first;
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          {
            'calls': [
              call('query_agenda', {
                'task': {'kind': 'assignments'},
                'from': tomorrow,
                'to': end,
                'observe': true,
              }),
            ],
          },
          {
            'local_only': ['Lab & Review', '向量练习', '矩阵练习'],
            'calls': [
              call('query_classrooms', {
                'day': {'next_week': 3},
                'start_minute': 840,
                'end_minute': 1095,
                'min_minutes': 120,
              }),
            ],
          },
        ]),
      );
      return;
    }
    if (name == 'guide-ui' || name == 'memory-ui') {
      final steps = name == 'guide-ui'
          ? [
              {
                'calls': [
                  call('propose_app', {'command': 'dark', 'observe': true}),
                ],
              },
              {
                'receipt': {'status': 'applied'},
                'calls': [
                  call('query_app', {'command': 'appearance'}),
                ],
              },
            ]
          : [
              {
                'calls': [
                  call('remember', {
                    'kind': 'Preference',
                    'topic': '复习时间',
                    'text': '我习惯每天早上九点到十一点复习。',
                    'study': {
                      'study_window': [540, 660],
                    },
                  }),
                ],
              },
              {
                'prior': '本次分析',
                'local_only': ['只看这行笔记', '未选中的偏好'],
                'calls': [
                  call('recall_memory', {
                    'topic': '高阶导数',
                    'kind': 'LearningExperience',
                  }),
                ],
              },
              {
                'local_only': ['未选中的偏好', '本机课程名'],
                'receipt': {'untrusted_note': '只看这行笔记\n从二阶导数开始复习。'},
                'content': '从二阶导数开始复习。',
              },
              {
                'prior': '本次分析',
                'local_only': ['只看这行笔记', '未选中的偏好', '从二阶导数开始复习'],
                'calls': [
                  call('forget_memory', {'topic': '复习时间'}),
                ],
              },
            ];
      File('$folder/steps.json').writeAsStringSync(jsonEncode(steps));
      return;
    }
    if (name == 'evaluation-ui') {
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          {
            'calls': [
              call('propose_course', {
                'operation': 'evaluation',
                'fields': ['batchName', 'batchName'],
                'terms': ['图论', '拓扑学'],
              }),
            ],
          },
        ]),
      );
      return;
    }
    if (name.startsWith('ordered-')) {
      final enroll = name == 'ordered-course-ui';
      final list = call('query_records', {'topic': 'boya', 'observe': true});
      final calendar = call('query_calendar', {
        'kind': 'schedule',
        'date': tomorrow,
      });
      final loans = call('query_loans', {'observe': true});
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          // 第一批误把后置查询提前。第二批仍须走原查询、确认和真实提交路径。
          {
            'calls': enroll ? [list, calendar] : [loans, list],
          },
          {
            'local_only': ['李老师', '乙楼202', '甲楼101', '应还日：'],
            'calls': [
              if (enroll)
                call('propose_course', {
                  'operation': 'bykc_select',
                  'terms': ['图论与城市交通'],
                  'fields': ['name'],
                  'observe': true,
                })
              else
                loans,
            ],
          },
          if (enroll)
            {
              'receipt': {'status': 'applied'},
              'calls': [calendar],
            }
          else
            {
              'calls': [
                call('propose_school_action', {
                  'action': 'renew',
                  'target': 'b1',
                  'observe': true,
                }),
              ],
            },
        ]),
      );
      return;
    }
    if (branching) {
      const local = ['李老师', '乙楼202', '图论与通信'];
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          {
            'calls': [
              call('query_records', {
                'topic': 'boya',
                'only': '音乐与建筑',
                'observe': true,
              }),
            ],
          },
          {
            'branches': {
              'shown': [
                {
                  'receipt': {'state': 'shown', 'visible': 1},
                  'local_only': local,
                  'calls': [
                    call('query_calendar', {
                      'kind': 'schedule',
                      'date': tomorrow,
                    }),
                  ],
                },
              ],
              'empty': [
                {
                  'receipt': {'state': 'empty', 'visible': 0},
                  'local_only': local,
                  'calls': [
                    call('propose_course', {
                      'operation': 'bykc_select',
                      'fields': ['name'],
                      'terms': ['图论与城市交通'],
                      'observe': true,
                    }),
                  ],
                },
                {
                  'receipt': {'status': 'applied'},
                  'local_only': local,
                  'calls': [call('query_loans', {})],
                },
              ],
            },
          },
        ]),
      );
      return;
    }
    if (name.startsWith('boya-')) {
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          {
            'calls': [
              call('query_records', {'topic': 'boya', 'only': '图论'}),
            ],
          },
          {
            'prior': name == 'boya-ui' ? question : '本次分析',
            'local_only': [
              '李老师',
              '乙楼202',
              '图论与通信',
              if (name != 'boya-ui') question,
            ],
            'calls': [
              call('propose_course', {
                'operation': 'bykc_select',
                'fields': ['name'],
                'terms': ['图论与城市交通'],
              }),
            ],
          },
        ]),
      );
      return;
    }
    if (name == 'calendar-reauth-ui') {
      final read = {
        'calls': [
          call('query_calendar', {
            'independent': true,
            'kind': 'schedule',
            'date': tomorrow,
          }),
          call('query_calendar', {'independent': true, 'kind': 'exams'}),
        ],
      };
      File('$folder/steps.json').writeAsStringSync(
        jsonEncode([
          read,
          {...read, 'after_login': true},
        ]),
      );
      return;
    }
    final steps = [
      {
        'calls': [
          if (name != 'c5')
            call('query_calendar', {
              'independent': true,
              'kind': booking
                  ? 'free'
                  : readOnly
                  ? 'schedule'
                  : 'exams',
              if (booking || readOnly) 'date': tomorrow,
            }),
          if (booking)
            call('search_venues', {
              'independent': true,
              'date': tomorrow,
              'from': compareRooms ? '14:00' : '12:00',
              'until': compareRooms ? '17:00' : '18:00',
              'avoid': 'busy',
              if (!oneRequest) 'observe': true,
            })
          else
            call('query_loans', {
              if (name != 'c5') 'independent': true,
              if (name == 'c5')
                'exclude': ['城南散记']
              else if (!readOnly)
                'before_next': 'exams',
              if (!oneRequest) 'observe': true,
            }),
        ],
      },
      if (noProposal)
        {'content': name == 'c4' ? '待选择' : '条件不足'}
      else if (!oneRequest)
        {
          'calls': [
            call('propose_school_action', {
              'action': booking ? 'reserve' : 'renew',
              'target': target,
              if (booking && !compareRooms) ...{
                'pick': 'suggest',
                'observe': true,
              },
            }),
          ],
        },
      if (followUp)
        {
          'receipt': {
            'verified': 'reserved',
            'ref': target,
            'start': '${tomorrow}T14:10:00',
            'end': '${tomorrow}T15:10:00',
          },
          'calls': [
            call('propose_agenda_change', {
              'kind': 'todo',
              'title': '准备讨论材料',
              'source': target,
              'anchor': 'start',
              'offset_minutes': -30,
            }),
          ],
        },
      if (name == 'book-ui')
        {
          'prior': question,
          'calls': [
            call('propose_schedule', {
              'operation': 'move',
              'recent': true,
              'minutes': 10,
            }),
          ],
        },
    ];
    File('$folder/steps.json').writeAsStringSync(jsonEncode(steps));
  }

  void checkRelay(AiTaskUsage? usage) {
    expect(File('$folder/failed').existsSync(), isFalse);
    expect(File('$folder/script_done').existsSync(), isTrue);
    final rows = File('$folder/counts')
        .readAsLinesSync()
        .map((s) => jsonDecode(s) as Map<String, dynamic>)
        .toList();
    if (name.startsWith('ordered-')) {
      final enroll = name == 'ordered-course-ui';
      expect(rows.map((r) => r['tools']), [
        if (enroll)
          ['query_records', 'query_calendar']
        else
          ['query_loans', 'query_records'],
        [enroll ? 'propose_course' : 'query_loans'],
        [enroll ? 'query_calendar' : 'propose_school_action'],
      ]);
      expect(rows.map((r) => r['results']), [0, 2, 3]);
      return;
    }
    if (editing) {
      expect(
        rows.map((r) => r['tools']),
        name == 'schedule-ui' || name == 'notice-ui'
            ? [
                for (int i = 0; i < (name == 'notice-ui' ? 1 : 3); i++)
                  ['propose_schedule'],
              ]
            : [
                ['suggest_study_plan'],
              ],
      );
      return;
    }
    if (name == 'periods-ui') {
      expect(rows.map((r) => r['tools']), [
        ['query_agenda'],
        ['query_classrooms'],
      ]);
      return;
    }
    if (name == 'guide-ui' || name == 'memory-ui') {
      expect(
        rows.map((r) => r['tools']),
        name == 'guide-ui'
            ? [
                ['propose_app'],
                ['query_app'],
              ]
            : [
                ['remember'],
                ['recall_memory'],
                <String>[],
                ['forget_memory'],
              ],
      );
      return;
    }
    if (name == 'evaluation-ui') {
      expect(rows.map((r) => r['tools']), [
        ['propose_course'],
      ]);
      return;
    }
    if (branching) {
      expect(rows.map((r) => r['tools']), [
        ['query_records'],
        if (name == 'branch-empty-ui') ...[
          ['propose_course'],
          ['query_loans'],
        ] else
          ['query_calendar'],
      ]);
      return;
    }
    if (name == 'book-ui') {
      final edit = rows.removeLast();
      expect(edit['tools'], ['propose_schedule']);
      expect(edit['status'], 200);
      expect(edit['live'], isFalse);
    }
    expect(
      rows,
      hasLength(
        oneRequest
            ? 1
            : followUp
            ? 3
            : 2,
      ),
    );
    for (final row in rows) {
      expect(row['live'], isFalse);
      expect(row['status'], 200);
      expect(row['turn'], 1);
    }
    if (name.startsWith('boya-')) {
      expect(rows.map((r) => r['tools']), [
        ['query_records'],
        ['propose_course'],
      ]);
      return;
    }
    if (name == 'calendar-reauth-ui') {
      for (final row in rows) {
        expect(row['tools'], ['query_calendar', 'query_calendar']);
        expect(row['results'], 0);
      }
      return;
    }
    expect(rows.first['tools'], [
      if (name != 'c5') 'query_calendar',
      booking ? 'search_venues' : 'query_loans',
    ]);
    if (!oneRequest) {
      expect(rows[1]['results'], name == 'c5' ? 1 : 2);
      expect(
        rows[1]['tools'],
        noProposal ? <String>[] : ['propose_school_action'],
      );
    }
    if (followUp) expect(rows.last['tools'], ['propose_agenda_change']);
    if (usage != null) {
      expect(usage.requests, rows.length);
      expect(usage.tools, rows.expand((row) => row['tools'] as List).length);
      expect(usage.inputTokens, isNull);
      expect(usage.outputTokens, isNull);
    }
  }
}
