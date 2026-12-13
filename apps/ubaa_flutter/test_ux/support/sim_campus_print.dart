import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

const printService = '/authcenter/doAuth/0123456789abcdef0123456789abcdef';

extension PrintRoutes on CampusResources {
  // 打印站使用独立会话；只有统一认证重定向可以给本次打印会话绑定学生。
  SimHttpReply printer(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    Set<String> cookies,
  ) {
    const origin = 'https://print.lib.buaa.edu.cn';
    const page = '$origin/client/new/cprintPc/cprint.html';
    final q = uri.queryParameters;
    final student = SimStudent.values
        .where((s) => cookies.contains('OSESSIONID=print-${s.tag}'))
        .singleOrNull;
    if (student != null) {
      return _print(
        req,
        uri,
        state,
        student,
        state.schoolFor(student, readFixtureText),
      );
    }
    switch ((req.method, uri.path)) {
      case ('GET', '/client/new/cprintPc/cprint.html'):
        return SimHttpReply.text('', contentType: 'text/html');
      case ('POST', '/api/client/Auth/Check'):
        return SimHttpReply.json({'code': 4});
      case ('GET', '/api/client/Auth/SSoPage') when q['backurl'] == page:
        final next = Uri.https(
          'print.lib.buaa.edu.cn',
          '/authcenter/toLoginPage',
          {
            'redirectUrl': '$origin/api/client/Auth/SSOLogin',
            'targetPageUrl': base64Encode(
              utf8.encode('$page?sessionId=synthetic'),
            ),
          },
        );
        return SimHttpReply.json({'code': 0, 'result': next.toString()});
      case ('GET', '/authcenter/toLoginPage'):
        return SimHttpReply.redirect(
          Uri.https('sso.buaa.edu.cn', '/login', {
            'service': '$origin$printService',
          }).toString(),
          finalUrl: req.url,
        );
      case ('GET', printService):
        final who = SimStudent.values
            .where((s) => q['ticket'] == 'ST-${s.tag}')
            .singleOrNull;
        if (who == null) return SimHttpReply.unsupported(req);
        return SimHttpReply.redirect(
          '$origin/api/client/Auth/SSOLogin?fixture=1',
          finalUrl: req.url,
          headers: {
            'Set-Cookie': ['SESSIONID=print-${who.tag}; Path=/; Secure'],
          },
        );
      case ('GET', '/api/client/Auth/SSOLogin'):
        final who = SimStudent.values
            .where((s) => cookies.contains('SESSIONID=print-${s.tag}'))
            .singleOrNull;
        if (who == null) return SimHttpReply.unsupported(req);
        return SimHttpReply.redirect(
          '/api/client/Auth/UniEntry?SessionId=${who.tag}&Func=fixture-function',
          finalUrl: req.url,
        );
      case ('GET', '/api/client/Auth/UniEntry'):
        final who = SimStudent.values
            .where(
              (s) =>
                  cookies.contains('SESSIONID=print-${s.tag}') &&
                  q['SessionId'] == s.tag,
            )
            .singleOrNull;
        if (who == null) return SimHttpReply.unsupported(req);
        return SimHttpReply.redirect(
          page,
          finalUrl: req.url,
          headers: {
            'Set-Cookie': ['OSESSIONID=print-${who.tag}; Path=/; Secure'],
          },
        );
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply _print(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    const base = '/api/client';
    final jobs = [
      for (final r in state.forStudent(who)['printJobs'] as List? ?? [])
        Map<String, dynamic>.from(r),
    ];
    final fault = this.fault;
    SimHttpReply result(Object value) =>
        SimHttpReply.json({'code': 0, 'result': value});
    switch ((req.method, uri.path)) {
      case ('GET', '/client/new/cprintPc/cprint.html'):
        return SimHttpReply.text('', contentType: 'text/html');
      case ('POST', '$base/Auth/Check'):
        return result({'szLogonName': who.id});
      case ('GET', '$base/Scan/Get'):
        return result([
          if (state.forStudent(who)['removedScan'] != true)
            {
              'dwJobId': 15,
              'szDisplayName': '图论提纲.pdf',
              'dwFileSize': _scan.length,
              'dwSubmitDate': school.day(-1).replaceAll('-', ''),
              'dwSubmitTime': '123456',
              'dwStatus': 0,
            },
        ]);
      case ('GET', '$base/Scan/Download')
          when uri.queryParameters['dwJobId'] == '15' &&
              state.forStudent(who)['removedScan'] != true:
        return SimHttpReply.download('图论提纲.pdf', _scan);
      case ('POST', '$base/Scan/Del')
          when jsonDecode(req.bodyText)['dwJobId'] == '15' &&
              state.forStudent(who)['removedScan'] != true:
        return state.save(
          who,
          {'removedScan': true},
          SimHttpReply.json({'code': 0}),
          fault,
        );
      case ('GET', '$base/PrintJob/Get'):
        return result(jobs);
      case ('GET', '$base/Station/GetSrvList'):
        return result([
          {'dwSN': 1, 'szName': '合成图书馆'},
        ]);
      case ('GET', '$base/Station/GetList'):
        return result([
          {
            'dwDevSN': 1001,
            'szName': '一层打印点',
            'dwStatus': 1,
            'dwProperty': 7,
            'dwTrayPaper1': 9,
          },
        ]);
      case ('POST', '$base/CloudPrint/Upload'):
        final body = req.bodyText;
        final name = RegExp(r'name="szPath"; filename="([^"\r\n]+)"')
            .firstMatch(body)?[1];
        final copies = RegExp(r'name="dwCopies"\r\n\r\n(\d+)')
            .firstMatch(body)?[1];
        if (name == null || copies == null) {
          return SimHttpReply.unsupported(req);
        }
        SimHttpReply queue(int code) => SimHttpReply.redirect(
          '/client/new/cprintPc/printDoc.html?code=$code',
          finalUrl: req.url,
        );
        if (fault == SimFault.business || fault == SimFault.ineligible) {
          return queue(4);
        }
        final time = campusNow()
            .toIso8601String()
            .substring(11, 19)
            .replaceAll(':', '');
        jobs.add({
          'dwJobId': DateTime.now().millisecondsSinceEpoch,
          'szJobName': name,
          'dwCopies': int.parse(copies),
          'dwCreateDate': school.day(0).replaceAll('-', ''),
          'dwCreateTime': time,
          'szPaperDetail': jsonEncode([
            {'dwBWPages': 1, 'dwColorPages': 0},
          ]),
        });
        return state.save(who, {'printJobs': jobs}, queue(0), fault);
      case ('POST', '$base/PrintJob/Del'):
        final form = jsonDecode(req.bodyText);
        final id = form['dwJobId'];
        if (id != form['dwOldJobId'] ||
            !jobs.any((r) => '${r['dwJobId']}' == id)) {
          return SimHttpReply.unsupported(req);
        }
        jobs.removeWhere((r) => '${r['dwJobId']}' == id);
        return state.save(
          who,
          {'printJobs': jobs},
          SimHttpReply.json({'code': 0}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }
}

/// 用矢量线段绘制三角形及其度数，不使用任何用户文档或扫描件。
final _scan = _diagramPdf();
List<int> _diagramPdf() {
  const content =
      '2 w 70 160 m 230 160 l 150 270 l h S BT /F1 14 Tf 70 105 Td (2 + 2 + 2 = 2 x 3) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${content.length} >>\nstream\n${content}endstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.writeln('${index + 1} 0 obj\n$object\nendobj');
  }
  final start = pdf.length;
  pdf.writeln('xref\n0 6\n0000000000 65535 f ');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.writeln('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$start\n%%EOF');
  return ascii.encode(pdf.toString());
}
