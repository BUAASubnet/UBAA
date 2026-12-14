part of 'sim_campus_routes.dart';

extension DynamicSchoolRoutes on SimCampusRoutes {
  SimHttpReply dynamicReply(SimRecordedRequest req, CampusState state) {
    final uri = Uri.parse(req.unwrappedUrl ?? req.url);
    if (uri.scheme == 'http' &&
        uri.host == 'hzsso.buaa.edu.cn' &&
        uri.port == 80 &&
        uri.path == '/enduser/sp/sso/idaasplugin_jwt38' &&
        req.method == 'GET' &&
        uri.queryParameters['enterpriseId'] == 'idaas') {
      return SimHttpReply.redirect(
        'https://hzsm.buaa.edu.cn/venue-server/loginto?id_token=jwt-fixture',
        finalUrl: req.url,
      );
    }
    if (uri.scheme == 'http' &&
        uri.host == '10.212.28.38' &&
        uri.port == 80 &&
        req.method == 'GET') {
      return _server.health(req, uri);
    }
    if (uri.host == 'iclass.buaa.edu.cn' &&
        req.method == 'GET' &&
        uri.path == '/app/common/get_timestamp.action' &&
        ((uri.scheme == 'http' && uri.port == 8081) ||
            (uri.scheme == 'https' && uri.port == 8347))) {
      return SimHttpReply.json({
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
    }
    final classroom =
        uri.host == 'iclass.buaa.edu.cn' && {8346, 8347}.contains(uri.port);
    if (uri.scheme != 'https' ||
        (!classroom && uri.port != 443) ||
        uri.userInfo.isNotEmpty) {
      return SimHttpReply.unsupported(req);
    }
    final host = uri.host;
    // 校外网关只给出路由偏好。模拟原站返回已有校园网提示，交由 Core 决定能否换路。
    if (state.schools[SimStudent.first]?.task?.outside == true &&
        req.route == 'direct' &&
        (host == 'byxt.buaa.edu.cn' &&
                uri.path.endsWith('/schoolCalendars.do') ||
            host == 'space.lib.buaa.edu.cn')) {
      return SimHttpReply.text(
        '<html><body><h1>请在校园网环境下访问</h1></body></html>',
        contentType: 'text/html',
      );
    }
    final path = uri.path;
    if (req.method == 'POST') {
      if (host == 'hzsm.buaa.edu.cn' &&
          path == '/venue-server/api/venue/finances/order/pay') {
        state.confirmations++;
      }
      if (host == 'cgyy.buaa.edu.cn' &&
          path == '/venue-zhjs-server/api/reservation/order/submit') {
        state.reservations++;
      }
      if (host == 'spoc.buaa.edu.cn' && path == '/spocnewht/kczy/submitKcz2') {
        state.submissions++;
      }
    }
    final vpn = host == 'd.buaa.edu.cn';
    final cookies = req.cookieHeader.split(';').map((c) => c.trim()).toSet();
    final who = SimStudent.values
        .where(
          (s) =>
              (host == 'bhpan.buaa.edu.cn' &&
                  req.header('authorization') == 'Bearer pan-${s.tag}') ||
              (host == 'spoc.buaa.edu.cn' &&
                  req.header('token') == 'Inco-synthetic-${s.tag}') ||
              cookies.contains('CASTGC=${s.tag}') ||
              cookies.contains('wengine_vpn_ticketwebvpn_buaa_edu_cn=${s.tag}'),
        )
        .singleOrNull;
    if (host == 'sso.buaa.edu.cn' && req.route == 'direct') {
      final task = state.schools[SimStudent.first]?.task;
      if (task != null && task.needsLogin) {
        final challenge = _challenge(req, uri, task);
        if (challenge != null) return challenge;
      }
    }
    if (host == 'sso.buaa.edu.cn' || vpn) return _auth(req, uri, who);
    if (_server.fault == SimFault.expired) {
      return const SimHttpReply(status: 401);
    }
    // 课堂使用 Core 的独立会话。仅供应合成公共课，学生业务仍需各自登录。
    if (host.endsWith('.msa.buaa.edu.cn')) return _server.classroom(req, uri);
    if (host == 'print.lib.buaa.edu.cn') {
      return _server.printer(req, uri, state, cookies);
    }
    if (host == 'dynamic.synthetic.invalid') {
      return _server.cloudObject(req, uri, state);
    }
    if (who == null) return const SimHttpReply(status: 401);
    if (host == 'bhpan.buaa.edu.cn') return _server.cloud(req, uri, state, who);
    final school = state.schoolFor(who, readFixtureText);
    if (host == 'i.buaa.edu.cn') {
      return _server.ihome(req, uri, state, who, school);
    }
    if (host == 'hzsm.buaa.edu.cn') {
      return _server.hangzhou(req, uri, state, who, school);
    }

    if (classroom) return _server.lesson(req, uri, who, school);
    if (host == 'spoc.buaa.edu.cn' && path.startsWith('/pjxt/')) {
      return _server.evaluation(req, uri, state, who, school);
    }
    if (host == 'booking.lib.buaa.edu.cn') {
      return _server.librarySeat(req, uri, state, who, school);
    }
    if (host == 'ygdk.buaa.edu.cn') return _server.sport(req, uri, state, who);
    if (host == 'app.buaa.edu.cn' &&
        req.method == 'GET' &&
        path == '/uc/api/oauth/index' &&
        uri.queryParameters['redirect'] == 'https://ygdk.buaa.edu.cn/#/home') {
      return SimHttpReply.text(
        '',
        finalUrl: 'https://ygdk.buaa.edu.cn/#/home?code=${who.tag}',
      );
    }
    final services = _server.profile(req, uri, who, school);
    if (services != null) return services;
    if (host == 'it.buaa.edu.cn' &&
        path == '/personal/frontend/data/info' &&
        req.method == 'GET') {
      final body = jsonDecode(readFixtureText('readonly/campus/profile.json'));
      body['d']['info'].addAll({'xgh': who.username, 'name': who.name});
      return SimHttpReply.json(body);
    }
    if (host == 'uc.buaa.edu.cn' && req.method == 'GET') {
      if (path == '/api/uc/userinfo') {
        final body = jsonDecode(readFixtureText('auth/userinfo-success.json'));
        body['data'].addAll({
          'username': who.username,
          'schoolid': who.id,
          'name': who.name,
          'idCardNumber': 'TEST-ID-${who.index + 1}',
        });
        return SimHttpReply.json(body);
      }
      if (path == '/landing' || path == '/api/login' || path == '/') {
        return _handleUc(req, uri);
      }
    }
    if (host == 'spoc.buaa.edu.cn') {
      final files = _server.spocFiles(req, uri, state, who, school);
      if (files != null) return files;
    }
    if (host == 'bykc.buaa.edu.cn') {
      return _server.boya(req, uri, state, who, school);
    }
    if (host == 'space.lib.buaa.edu.cn') {
      return _server.loans(req, uri, state, who, school);
    }
    if (host == 'cgyy.buaa.edu.cn') {
      return _server.rooms(req, uri, state, who, school);
    }
    if (req.kind == 'write' || req.kind == 'upload') {
      return SimHttpReply.unsupported(req);
    }
    return _academic(req, uri, school, who) ?? SimHttpReply.unsupported(req);
  }

  SimHttpReply _auth(SimRecordedRequest req, Uri uri, SimStudent? who) {
    final vpn = req.route == 'webvpn';
    if (uri.path == '/logout') return _handleSso(req, uri);
    if (uri.path == '/login' && req.method == 'POST') {
      final form = Uri.splitQueryString(req.bodyText);
      final student = SimStudent.values
          .where(
            (s) => form['username'] == s.username || form['username'] == s.id,
          )
          .singleOrNull;
      if (student == null || form['password'] != 'fixture-password') {
        return const SimHttpReply(status: 401);
      }
      // 同一域的合成登录标识由真实 CookieJar 随请求携带，不使用全局「最近登录账号」。
      final cookie = vpn ? 'wengine_vpn_ticketwebvpn_buaa_edu_cn' : 'CASTGC';
      return SimHttpReply.redirect(
        'https://uc.buaa.edu.cn/landing',
        finalUrl: req.url,
        headers: {
          'Set-Cookie': [
            '$cookie=${student.tag}; Domain=buaa.edu.cn; Path=/; Secure; HttpOnly',
          ],
        },
      );
    }
    if (req.method != 'GET') return SimHttpReply.unsupported(req);
    if (vpn && who != null) {
      final gateway = _gateway(req, uri, who);
      if (gateway != null) return gateway;
    }
    if (uri.path == '/login') {
      if (who == null || _server.fault == SimFault.expired) {
        return SimHttpReply.text(
          SimCampusRoutes._loginHtml,
          contentType: 'text/html; charset=utf-8',
        );
      }
      final target = uri.queryParameters['service'];
      if (target == null) {
        return SimHttpReply.text(
          SimCampusRoutes._loginHtml,
          contentType: 'text/html; charset=utf-8',
        );
      }
      final parsed = Uri.tryParse(target);
      const callbacks = {
        ('byxt.buaa.edu.cn', '/jwapp/sys/homeapp/index.do'),
        ('booking.lib.buaa.edu.cn', '/v4/login/cas'),
        ('app.buaa.edu.cn', '/a_buaa/api/cas/index'),
        ('judge.buaa.edu.cn', '/'),
        ('yjapi.msa.buaa.edu.cn', '/casapi/index.php'),
        ('print.lib.buaa.edu.cn', printService),
        ('bhpan.buaa.edu.cn', '/oauth2/signin'),
      };
      if (target != healthCallback &&
          target != 'http://i.buaa.edu.cn/api/authLogin' &&
          target != 'http://icw.buaa.edu.cn/checkbuaa.aspx' &&
          (parsed == null ||
              parsed.scheme != 'https' ||
              parsed.port != 443 ||
              parsed.userInfo.isNotEmpty ||
              !callbacks.contains((parsed.host, parsed.path)))) {
        return SimHttpReply.unsupported(req);
      }
      return SimHttpReply.redirect(
        '$target${target.contains('?') ? '&' : '?'}ticket=ST-${who.tag}',
        finalUrl: req.url,
      );
    }
    if (uri.path == '/serviceValidate' &&
        who != null &&
        uri.queryParameters['ticket'] == 'ST-${who.tag}') {
      return SimHttpReply.json({
        'user': who.username,
        'attributes': {
          'employeeNumber': [who.id],
          'name': [who.name],
        },
      });
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply? _academic(
    SimRecordedRequest req,
    Uri uri,
    CampusFixtures school,
    SimStudent who,
  ) {
    final path = uri.path;
    const home = '/jwapp/sys/homeapp/api/home';
    switch (uri.host) {
      case 'byxt.buaa.edu.cn':
        if (school.task?.needsLogin == true)
          return const SimHttpReply(status: 401);
        if (req.method == 'GET' && path == '/jwapp/sys/homeapp/index.do') {
          return _handleByxt(req, uri);
        }
        if (req.method == 'GET' && path == '$home/currentUser.do') {
          return SimHttpReply.json({
            'code': '0',
            'datas': {'userId': who.id},
          });
        }
        if (req.method == 'GET' && path == '$home/student/schoolCalendars.do') {
          return _handleByxt(req, uri);
        }
        if (req.method == 'GET' && path == '$home/teachingSchedule/detail.do') {
          school.seen.add('今日课程');
          final body = jsonDecode(
            readFixtureText('readonly/schedule-today.json'),
          );
          body['datas'] = school.todayClasses(
            body['datas'][0] as Map<String, dynamic>,
          );
          return SimHttpReply.json(body);
        }
        if ((req.method == 'POST' &&
                path == '$home/student/getMyScheduleDetail.do') ||
            (req.method == 'GET' &&
                {
                  '$home/getTermWeeks.do',
                  '$home/student/exams.do',
                }.contains(path))) {
          return school.reply(req);
        }
      case 'app.buaa.edu.cn':
        if (path == '/buaascore/wap/default/index') {
          if (req.method == 'GET') return _handleAppBuaa(req, uri);
          if (req.method == 'POST') {
            final grades = jsonDecode(readFixtureText('readonly/grades.json'));
            grades['d']['fixture'].addAll({
              'kcmc': school.title,
              'kccj': 95 - who.index * 6,
            });
            if (school.compareGrades) {
              grades['d']['fixture2'] = {
                ...grades['d']['fixture'],
                'kcmc': '离散结构',
                'kch': 'FIX-4',
                'xf': '3.0',
                'kccj': 72,
              };
              grades['d']['fixture3'] = {
                ...grades['d']['fixture'],
                'kcmc': '图论',
                'kch': 'FIX-2',
                'xf': '2.5',
                'kccj': 88,
              };
            }
            return SimHttpReply.json(grades);
          }
        }
        if (path == '/buaafreeclass/wap/default/search1' &&
            req.method == 'GET') {
          return school.reply(req);
        }
        if (path == '/a_buaa/api/cas/index' && req.method == 'GET') {
          return _handleAppBuaa(req, uri);
        }
      case 'judge.buaa.edu.cn':
        if (req.method == 'GET' &&
            {'/', '/courselist.jsp', '/assignment/index.jsp'}.contains(path)) {
          return school.reply(req) ?? _handleJudge(req, uri);
        }
      case 'spoc.buaa.edu.cn':
        if (req.method == 'GET' &&
                {
                  '/spocnewht/cas',
                  '/spocnewht/jxkj/queryKclb',
                }.contains(path) ||
            req.method == 'POST' &&
                {
                  '/spocnewht/sys/casLogin',
                  '/spocnewht/inco/ht/queryOne',
                  '/spocnewht/inco/ht/queryListByPage',
                }.contains(path)) {
          return school.reply(req);
        }
        if (req.method == 'GET') return _server.materials(uri, school);
    }
    return null;
  }
}
