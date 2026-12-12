part of 'sim_campus_server.dart';

/// 基于 `fixtures/` 脱敏夹具驱动的全校上游路由仿真。
final class SimCampusRoutes {
  SimCampusRoutes(this._server);

  final SimCampusServer _server;

  static const _loginHtml = '''
<html><body><form id="fm1" action="/login" method="post">
  <input type="hidden" name="execution" value="e1s1-sim">
  <input type="hidden" name="lt" value="lt-sim">
  <input type="text" name="username">
  <input type="password" name="password">
  <input type="submit" name="submit" value="Log in">
</form></body></html>
''';

  static const _portalReady = '{"code":"0","datas":{"userId":"TEST-0001"}}';

  SimHttpReply dispatch(SimRecordedRequest req) {
    final uri = Uri.parse(req.url);
    final host = uri.host.toLowerCase();
    if (host == 'd.buaa.edu.cn') return _handleWebVpn(req, uri);
    if (host == 'sso.buaa.edu.cn') return _handleSso(req, uri);
    if (uri.path == '/uc/api/oauth/index' &&
        uri.queryParameters.values.any(
          (value) => value.contains('ygdk.buaa.edu.cn'),
        )) {
      return SimHttpReply.text(
        '',
        finalUrl: 'https://ygdk.buaa.edu.cn/#/home?code=fixture-code',
      );
    }
    if (host == 'space.lib.buaa.edu.cn') return _handleLibrary(req, uri);
    if (host == 'ygdk.buaa.edu.cn') return _handleYgdk(req, uri);
    if (host == 'uc.buaa.edu.cn') return _handleUc(req, uri);
    if (host == 'byxt.buaa.edu.cn') return _handleByxt(req, uri);
    if (host == 'app.buaa.edu.cn') return _handleAppBuaa(req, uri);
    if (host == 'spoc.buaa.edu.cn') return _handleSpoc(req, uri);
    if (host == 'judge.buaa.edu.cn') return _handleJudge(req, uri);
    if (host == 'it.buaa.edu.cn') return _handleCampusPortal(req, uri);
    if (host == 'cgyy.buaa.edu.cn') return _handleCgyy(req, uri);
    if (host == 'iclass.buaa.edu.cn') return _handleSignin(req, uri);
    if (host == 'bhpan.buaa.edu.cn') return _handleBhpan(req, uri);
    if (host == 'qywx.buaa.edu.cn') return _handleIbuaaNative(req, uri);
    return SimHttpReply.text('{"code":0,"data":[]}', finalUrl: req.url);
  }

  String _cookieHeader(SimRecordedRequest req) {
    for (final entry in req.headers.entries) {
      if (entry.key.toLowerCase() == 'cookie') return entry.value;
    }
    return '';
  }

  bool _hasCasCookie(SimRecordedRequest req) =>
      !_server.requireValidCasCookie || _cookieHeader(req).contains('CASTGC=');

  SimHttpReply _handleWebVpn(SimRecordedRequest req, Uri uri) {
    if (uri.path.endsWith('/login')) {
      if (req.method == 'POST') {
        return SimHttpReply.redirect(
          'https://d.buaa.edu.cn/',
          finalUrl: req.url,
          headers: const <String, List<String>>{
            'Set-Cookie': <String>[
              'wengine_vpn_ticketwebvpn_buaa_edu_cn=sim-vpn; Domain=d.buaa.edu.cn; Path=/; Secure',
            ],
          },
        );
      }
      if (uri.queryParameters.containsKey('service')) {
        final service = uri.queryParameters['service']!;
        final sep = service.contains('?') ? '&' : '?';
        return SimHttpReply.redirect(
          '$service${sep}ticket=ST-sim-vpn-ticket',
          finalUrl: req.url,
        );
      }
      return SimHttpReply.text(
        _loginHtml,
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
        headers: const <String, List<String>>{
          'Set-Cookie': <String>[
            'PRELOGIN=sim; Domain=d.buaa.edu.cn; Path=/; Secure',
          ],
        },
      );
    }
    if (uri.path.endsWith('/serviceValidate')) {
      return SimHttpReply.text(
        jsonEncode(<String, Object?>{
          'user': _server.ssoUsername,
          'attributes': <String, Object?>{
            'employeeNumber': <String>[_server.ssoSchoolId],
            'name': <String>['Fixture User'],
          },
        }),
        finalUrl: req.url,
      );
    }
    if (req.unwrappedUrl case final unwrapped? when unwrapped.isNotEmpty) {
      final innerUri = Uri.tryParse(unwrapped);
      if (innerUri != null && innerUri.host.toLowerCase() != 'd.buaa.edu.cn') {
        final innerReq = SimRecordedRequest(
          route: req.route,
          kind: req.kind,
          method: req.method,
          url: unwrapped,
          headers: req.headers,
          bodyBytes: req.bodyBytes,
        );
        return dispatch(innerReq);
      }
    }
    return SimHttpReply.text('{"code":"0","datas":[]}', finalUrl: req.url);
  }

  SimHttpReply _handleSso(SimRecordedRequest req, Uri uri) {
    if (uri.path == '/logout') {
      return SimHttpReply.text('logged out', contentType: 'text/plain');
    }
    if (uri.path == '/serviceValidate') {
      return SimHttpReply.text(
        jsonEncode(<String, Object?>{
          'user': _server.ssoUsername,
          'attributes': <String, Object?>{
            'employeeNumber': <String>[_server.ssoSchoolId],
            'name': <String>['Fixture User'],
          },
        }),
      );
    }
    if (uri.path == '/login' && req.method == 'POST') {
      return SimHttpReply.redirect(
        'https://uc.buaa.edu.cn/landing',
        finalUrl: req.url,
        headers: const <String, List<String>>{
          'Set-Cookie': <String>[
            'CASTGC=sim-tgc; Domain=sso.buaa.edu.cn; Path=/; Secure',
          ],
        },
      );
    }
    if (uri.path == '/login' && uri.queryParameters.containsKey('service')) {
      final service = uri.queryParameters['service']!;
      if (_hasCasCookie(req)) {
        final sep = service.contains('?') ? '&' : '?';
        return SimHttpReply.redirect(
          '$service${sep}ticket=ST-sim-ticket',
          finalUrl: req.url,
        );
      }
    }
    return SimHttpReply.text(
      _loginHtml,
      contentType: 'text/html; charset=utf-8',
      finalUrl: req.url,
      headers: const <String, List<String>>{
        'Set-Cookie': <String>[
          'PRELOGIN=sim; Domain=sso.buaa.edu.cn; Path=/; Secure',
        ],
      },
    );
  }

  SimHttpReply _handleUc(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('/userinfo')) {
      return SimHttpReply.text(readFixtureText('auth/userinfo-success.json'));
    }
    return SimHttpReply.text('ok', contentType: 'text/html; charset=utf-8');
  }

  SimHttpReply _handleByxt(SimRecordedRequest req, Uri uri) {
    if (uri.path.endsWith('/index.do')) {
      if (uri.queryParameters.containsKey('ticket')) {
        return SimHttpReply.redirect(
          'https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp',
          finalUrl: req.url,
          headers: const <String, List<String>>{
            'Set-Cookie': <String>[
              'BYXT_SESSION=sim-byxt; Domain=byxt.buaa.edu.cn; Path=/; Secure',
            ],
          },
        );
      }
      return SimHttpReply.text(
        '<html><body>BYXT Ready</body></html>',
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
      );
    }
    if (_server.expireByxtCookieRemaining > 0 &&
        uri.path.endsWith('/currentUser.do')) {
      _server.expireByxtCookieRemaining--;
      return SimHttpReply.redirect(
        'https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp',
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/currentUser.do')) {
      return SimHttpReply.text(_portalReady, finalUrl: req.url);
    }
    if (uri.path.endsWith('/schoolCalendars.do')) {
      return SimHttpReply.text(
        readFixtureText('readonly/schedule-terms.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/getTermWeeks.do')) {
      return SimHttpReply.text(
        readFixtureText('readonly/schedule-weeks.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/getMyScheduleDetail.do')) {
      return SimHttpReply.text(
        readFixtureText('readonly/schedule-week.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/teachingSchedule/detail.do')) {
      return SimHttpReply.text(
        readFixtureText('readonly/schedule-today.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/exams.do')) {
      return SimHttpReply.text(
        jsonEncode(<String, Object?>{
          'code': '0',
          'datas': <Object?>[
            <String, Object?>{
              'courseName': _server.examCourseTitle,
              'courseNo': 'FIX-1',
              'examDate': _server.examDate,
              'examPlace': _server.examRoom,
            },
          ],
        }),
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text(_portalReady, finalUrl: req.url);
  }

  SimHttpReply _handleAppBuaa(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('/buaascore/')) {
      if (req.method == 'POST') {
        return SimHttpReply.text(
          readFixtureText('readonly/grades.json'),
          finalUrl: req.url,
        );
      }
      return SimHttpReply.text(
        readFixtureText('readonly/grades-page.html'),
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('/buaafreeclass/')) {
      return SimHttpReply.text(
        readFixtureText('readonly/classroom.json'),
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text('{"e":0,"m":"ok","d":{}}', finalUrl: req.url);
  }

  SimHttpReply _handleSpoc(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('detail')) {
      return SimHttpReply.text(
        readFixtureText('readonly/spoc-detail.json'),
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text(
      readFixtureText('readonly/spoc-page.json'),
      finalUrl: req.url,
    );
  }

  SimHttpReply _handleJudge(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('detail')) {
      return SimHttpReply.text(
        readFixtureText('readonly/judge-detail.html'),
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('assignment')) {
      return SimHttpReply.text(
        readFixtureText('readonly/judge-assignments.html'),
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text(
      readFixtureText('readonly/judge-courses.html'),
      contentType: 'text/html; charset=utf-8',
      finalUrl: req.url,
    );
  }

  SimHttpReply _handleCampusPortal(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('/info')) {
      return SimHttpReply.text(
        readFixtureText('readonly/campus/profile.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('/package')) {
      return SimHttpReply.text(
        readFixtureText('readonly/campus/network_packages.html'),
        contentType: 'text/html; charset=utf-8',
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text(
      readFixtureText('readonly/campus/network.html'),
      contentType: 'text/html; charset=utf-8',
      finalUrl: req.url,
    );
  }

  SimHttpReply _handleCgyy(SimRecordedRequest req, Uri uri) {
    if (uri.path.endsWith('/sso/manageLogin')) {
      return SimHttpReply.text(
        '已登录',
        contentType: 'text/plain',
        finalUrl: req.url,
        headers: const {
          'Set-Cookie': [
            'sso_buaa_zhjs_token=fixture; Path=/; Secure; HttpOnly',
          ],
        },
      );
    }
    if (uri.path.endsWith('/api/login')) {
      return SimHttpReply.text(
        '{"code":200,"data":{"token":{"access_token":"fixture"}}}',
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/orders/9')) {
      final fixture =
          jsonDecode(readFixtureText('readonly/cgyy-orders.json')) as Map;
      final order = (fixture['data']['content'] as List).single;
      return SimHttpReply.text(
        jsonEncode({'code': 200, 'data': order}),
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('order')) {
      return SimHttpReply.text(
        readFixtureText('readonly/cgyy-orders.json'),
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('day')) {
      return SimHttpReply.text(
        readFixtureText('readonly/cgyy-day.json'),
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text(
      readFixtureText('readonly/cgyy-sites.json'),
      finalUrl: req.url,
    );
  }

  SimHttpReply _handleLibrary(SimRecordedRequest req, Uri uri) {
    if (uri.path.endsWith('/batch_renew') && req.method == 'POST') {
      _server.libraryRenewTimes++;
      return SimHttpReply.text(
        '{"code":0,"msg":null,"data":null}',
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/loan_max_renew_times')) {
      return SimHttpReply.text(
        '{"code":0,"data":{"items":[{"barCode":"fixture-bar","maxRenewTimes":3}]}}',
        finalUrl: req.url,
      );
    }
    if (uri.path.endsWith('/loans')) {
      return SimHttpReply.text(
        jsonEncode({
          'code': 0,
          'data': {
            'currentPage': 1,
            'pageSize': 20,
            'total': 1,
            'totalPage': 1,
            'items': [
              {
                'loanId': 'fixture-loan',
                'title': '合成书目',
                'item': {'barCode': 'fixture-bar'},
                'dueDate': '2027-01-05 23:59:00',
                'renewTimes': _server.libraryRenewTimes,
                'loanStatus': 'normal',
                'loanType': 'normal',
              },
            ],
          },
        }),
        finalUrl: req.url,
        headers: const {
          'Set-Cookie': [
            'meta-opac.session=fixture; Path=/meta-local; Secure; HttpOnly',
          ],
        },
      );
    }
    return SimHttpReply.text('图书馆仿真路由未匹配', status: 404, finalUrl: req.url);
  }

  SimHttpReply _handleYgdk(SimRecordedRequest req, Uri uri) {
    final body = switch (uri.path) {
      '/api/Front/Clockin/User/campusAppLogin' =>
        '{"code":1,"result":{"uid":7,"token":"fixture-token"}}',
      '/api/Front/Clockin/Clockin/getList' =>
        '{"code":1,"result":{"total":0,"list":[]}}',
      _ => null,
    };
    return body == null
        ? SimHttpReply.text('阳光打卡仿真路由未匹配', status: 404, finalUrl: req.url)
        : SimHttpReply.text(body, finalUrl: req.url);
  }

  SimHttpReply _handleSignin(SimRecordedRequest req, Uri uri) {
    if (uri.path.contains('get_sign_secret.action')) {
      if (_server.expireIbuaaRemaining > 0) {
        _server.expireIbuaaRemaining--;
        return SimHttpReply.text(
          '{"STATUS":"0","ERRMSG":"session expired"}',
          finalUrl: req.url,
        );
      }
      return SimHttpReply.text(
        '{"STATUS":"1","result":{"secret":"sim-secret","userId":"TEST-0001"}}',
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('login.action')) {
      return SimHttpReply.text(
        '{"STATUS":"1","result":{"id":"TEST-0001","sessionId":"sim-iclass"}}',
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text('{"STATUS":"1","result":[]}', finalUrl: req.url);
  }

  SimHttpReply _handleBhpan(SimRecordedRequest req, Uri uri) {
    if (_server.expireBhpanRemaining > 0) {
      _server.expireBhpanRemaining--;
      return SimHttpReply.text(
        '{"code":401001,"message":"token expired"}',
        status: 401,
        finalUrl: req.url,
      );
    }
    if (uri.path.contains('/oauth2/login')) {
      return SimHttpReply.redirect(
        'https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbhpan.buaa.edu.cn%2Foauth2%2Fsignin',
        finalUrl: req.url,
      );
    }
    return SimHttpReply.text('{"dirs":[],"files":[]}', finalUrl: req.url);
  }

  SimHttpReply _handleIbuaaNative(SimRecordedRequest req, Uri uri) =>
      SimHttpReply.text('{"errcode":0,"errmsg":"ok"}', finalUrl: req.url);
}
