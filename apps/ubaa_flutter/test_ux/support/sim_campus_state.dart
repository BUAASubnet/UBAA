import 'dart:convert';
import 'dart:io';

import 'sim_campus_http.dart';

part 'sim_campus_data.dart';
part 'sim_campus_tasks.dart';

enum SimFault { none, offline, timeout, expired, ineligible, business, unknown }

DateTime campusNow() => DateTime.now().toUtc().add(const Duration(hours: 8));
String campusDay(DateTime date) => date.toIso8601String().substring(0, 10);

enum SimStudent {
  first('fixture-user', 'TEST-0001', '林同学'),
  second('fixture-peer', 'TEST-0002', '周同学');

  const SimStudent(this.username, this.id, this.name);
  final String username, id, name;
  String get tag => 'sim-${index + 1}';
}

/// 业务路由只读取夹具和故障模式，不接触回环服务器或测试控制接口。
abstract interface class CampusResources {
  String readFixtureText(String name);
  SimFault get fault;
}

typedef _Transfer = ({
  SimStudent owner,
  Map<String, dynamic> entry,
  String method,
});

/// 只持久化学生各自的合成业务结果，不保留请求、票据、凭据或客户端数据库。
class CampusState {
  CampusState(Directory directory, bool clear)
    : file = File('${directory.path}/school.json') {
    directory.createSync(recursive: true);
    if (clear) reset();
    if (file.existsSync()) {
      data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    }
  }
  final File file;
  // 只累计已知写入次数，不保存请求路径、参数或原始返回。
  int reservations = 0, submissions = 0, confirmations = 0;

  int boyaSignAttempts = 0;
  int enrollAttempts = 0, renewAttempts = 0, loanAttempts = 0;

  // 在断网、延迟和业务校验前计数，失败的请求也属于一次尝试。
  void observe(SimRecordedRequest req) {
    final uri = Uri.parse(req.unwrappedUrl ?? req.url);
    schools[SimStudent.first]?.task?.observe(req, uri);
    if (uri.host == 'bykc.buaa.edu.cn' && req.method == 'POST') {
      if (uri.path == '/sscv/choseCourse') enrollAttempts++;
      if (uri.path == '/sscv/signCourseByUser') boyaSignAttempts++;
    }
    if (uri.host != 'space.lib.buaa.edu.cn') return;
    const base = '/meta-local/opac/users';
    if (req.method == 'POST' && uri.path == '$base/batch_renew') {
      renewAttempts++;
    }
    if (req.method == 'GET' && uri.path == '$base/loans') loanAttempts++;
  }

  final pendingHangzhou = <(SimStudent, String), Map<String, dynamic>>{};
  final pendingCloud = <String, _Transfer>{};
  final uploads = <(SimStudent, String), Map<int, List<int>>>{};
  Directory get blobs => Directory('${file.parent.path}/school-blobs');
  File blob(SimStudent who, String id) => File('${blobs.path}/${who.tag}-$id');
  final schools = <SimStudent, CampusFixtures>{};
  CampusFixtures schoolFor(SimStudent who, String Function(String) read) {
    final current = schools[who];
    if (current != null && current.day(0) == campusDay(campusNow())) {
      return current;
    }
    return schools[who] = CampusFixtures(read, peer: who == SimStudent.second);
  }

  Map<String, dynamic> data = {};
  Map<String, dynamic> forStudent(SimStudent who) =>
      data.putIfAbsent(who.id, () => <String, dynamic>{})
          as Map<String, dynamic>;
  void reset() {
    data.clear();
    loanAttempts = 0;
    enrollAttempts = 0;
    boyaSignAttempts = 0;
    renewAttempts = 0;
    confirmations = 0;
    reservations = 0;
    submissions = 0;
    schools.clear();
    uploads.clear();
    pendingCloud.clear();
    pendingHangzhou.clear();
    if (blobs.existsSync()) blobs.deleteSync(recursive: true);
    if (file.existsSync()) file.deleteSync();
  }

  SimHttpReply save(
    SimStudent who,
    Map<String, dynamic> changes,
    SimHttpReply receipt,
    SimFault fault,
  ) {
    final next = {
      ...data,
      who.id: {...forStudent(who), ...changes},
    };
    final temp = File('${file.path}.tmp');
    temp.writeAsStringSync(jsonEncode(next), flush: true);
    temp.renameSync(file.path);
    data = next;
    // 已写入但未收到可判定的回执；不能标注为送达前的连接失败。
    return fault == SimFault.unknown
        ? const SimHttpReply(status: 200)
        : receipt;
  }
}
