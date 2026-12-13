import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

const healthCallback = 'http://10.212.28.38/index.php?module=user&title=logout';

extension AccountsRoutes on CampusResources {
  SimHttpReply? profile(
    SimRecordedRequest req,
    Uri uri,
    SimStudent who,
    CampusFixtures school,
  ) {
    final q = uri.queryParameters;
    switch ((uri.host, req.method, uri.path)) {
      case ('zfw.buaa.edu.cn', 'GET', '/home'):
        return SimHttpReply.text(
          readFixtureText('readonly/campus/network.html'),
          contentType: 'text/html; charset=utf-8',
        );
      case ('it.buaa.edu.cn', 'GET', '/personal/frontend/data/items')
          when q['type'] == 'personal_data':
        return SimHttpReply.text(readFixtureText('readonly/campus/items.json'));
      case ('it.buaa.edu.cn', 'GET', '/buaa/frontend/card/balance'):
        return SimHttpReply.json({
          'e': 0,
          'd': {'value': who.index == 0 ? '67.25' : '38.00', 'unit': '元'},
        });
      case ('it.buaa.edu.cn', 'GET', '/personal/frontend/data/detail'):
        final metric = switch (q['id']) {
          'fixture-mail-id' => (3 + who.index, ''),
          'fixture-book-id' => (1, ''),
          'fixture-net-id' => (25 + who.index, '元'),
          'fixture-cloud-id' => (80 - who.index, 'G'),
          _ => null,
        };
        if (metric == null) return SimHttpReply.unsupported(req);
        return SimHttpReply.json({
          'e': 0,
          'd': {
            'data': {'value': metric.$1, 'unit': metric.$2},
          },
        });
      case ('icw.buaa.edu.cn', 'GET', '/checkbuaa.aspx')
          when q['ticket'] == 'ST-${who.tag}':
        return SimHttpReply.redirect('/Newindex.aspx', finalUrl: req.url);
      case ('icw.buaa.edu.cn', 'GET', '/Newindex.aspx'):
        return SimHttpReply.text('', contentType: 'text/html');
      case ('icw.buaa.edu.cn', 'GET', '/jump.aspx') when q['sysid'] == 'wscx':
        return SimHttpReply.redirect(
          'https://chaxun.icw.buaa.edu.cn/gxzhcxzhb/login?Userid=${who.id}&Cypt=fixture&Stamp=1',
          finalUrl: req.url,
        );
      case ('chaxun.icw.buaa.edu.cn', 'POST', '/api-zhcx/login'):
        if (Uri.splitQueryString(req.bodyText)['username'] != who.id) {
          return SimHttpReply.unsupported(req);
        }
        return SimHttpReply.json({
          'code': 200,
          'data': {'token': 'sim-finance-${who.tag}'},
        });
      case ('chaxun.icw.buaa.edu.cn', 'POST', '/api-zhcx/getStudentSRCX'):
        final query = jsonDecode(req.bodyText);
        if (query['userId'] != who.id || query['currentPage'] != 1) {
          return SimHttpReply.unsupported(req);
        }
        return SimHttpReply.json({
          'code': 200,
          'data': {
            'mx': [
              {
                'lsh': 'sim-${who.index}',
                'je': who.index == 0 ? 123.45 : 99,
                'lrrq': school.day(-2),
                'ffxmmc': '合成学习补贴',
                'bmmc': '示例学院',
                'xmmc': '${school.title}助教',
              },
            ],
            'total': 1,
          },
        });
      default:
        return null;
    }
  }

  // 体测是独立站点。仿真票据仅在本机识别虚拟学生，不依赖跨域 Cookie。
  SimHttpReply health(SimRecordedRequest req, Uri uri) {
    if (fault == SimFault.expired) {
      return const SimHttpReply(status: 401);
    }
    final q = uri.queryParameters;
    if (uri.path == '/index.php' &&
        q['module'] == 'user' &&
        q['title'] == 'logout') {
      final who = SimStudent.values
          .where((s) => q['ticket'] == 'ST-${s.tag}')
          .singleOrNull;
      if (who == null) return SimHttpReply.unsupported(req);
      return SimHttpReply.redirect(
        '/main.php',
        finalUrl: req.url,
        headers: {
          'Set-Cookie': ['sim-health=${who.tag}; Path=/; HttpOnly'],
        },
      );
    }
    if (uri.path != '/main.php' ||
        q['module'] != 'stu' ||
        q['title'] != 'stu_ht_score') {
      return SimHttpReply.unsupported(req);
    }
    final who = SimStudent.values
        .where((s) => req.cookieHeader.contains('sim-health=${s.tag}'))
        .singleOrNull;
    if (who == null) {
      return SimHttpReply.redirect(
        'https://sso.buaa.edu.cn/login?service=${Uri.encodeQueryComponent(healthCallback)}',
        finalUrl: req.url,
      );
    }
    final current = campusNow().year;
    String key(int y) => '$y-${y + 1}_1';
    final years = [current, current - 1];
    final year = years
        .where((y) => key(y) == (q['year'] ?? key(current)))
        .singleOrNull;
    if (year == null) return SimHttpReply.unsupported(req);
    final links = years
        .map(
          (y) =>
              '<li class="white${y == year ? ' menu4l_active' : ''}"><a href="?module=stu&amp;title=stu_ht_score&amp;year=${key(y)}">$y年</a></li>',
        )
        .join();
    return SimHttpReply.text('''$links
<table class="table_bg">
<tr><td>测试年度</td><td>$year</td><td>最后更新</td><td></td><td>成绩</td><td>82</td><td>等级</td><td>良好</td></tr>
<tr><td>年级</td><td>大二</td><td>班级</td><td>合成班</td><td>身高</td><td>1.65米</td><td>体重</td><td>56.5千克</td></tr></table>
<table class="table_bg">
<tr><td>项目</td><td>成绩</td><td>得分</td><td>等级</td><td>项目</td><td>成绩</td><td>得分</td><td>等级</td></tr>
<tr><td>身体机能(肺活量)</td><td>${3900 - 100 * who.index - 50 * (current - year)}毫升</td><td>84</td><td>良好</td><td>50米跑</td><td>7.4秒</td><td>80</td><td>良好</td></tr>
</table>''', contentType: 'text/html; charset=utf-8');
  }
}

extension IhomeRoutes on CampusResources {
  SimHttpReply ihome(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    final q = uri.queryParameters;
    if (req.method == 'GET' &&
        uri.path == '/api/authLogin' &&
        q['ticket'] == 'ST-${who.tag}') {
      return SimHttpReply.redirect(
        'https://i.buaa.edu.cn/web/#/login?type=0&token=ihome-${who.tag}',
        finalUrl: req.url,
      );
    }
    if (req.header('authorization') != 'Bearer ihome-${who.tag}') {
      return const SimHttpReply(status: 401);
    }
    final data = state.forStudent(who);
    SimHttpReply ok(Object value) =>
        SimHttpReply.json({'code': 20000, 'success': true, 'data': value});
    final notice = {
      'id': 1,
      'title': '开放时间调整',
      'content': '图书馆明天延长开放一小时。',
      'date': school.day(0),
    };
    final appeal = {
      'id': 42,
      'content': '建议在图书馆增加自习座位。',
      'is_user': 0,
      'is_follow': data['is_follow'] ?? 0,
      'is_praise': data['is_praise'] ?? 0,
      'sqlb': {'type_name': '诉求'},
      'created_at': school.day(-1),
    };
    switch ((req.method, uri.path)) {
      case ('GET', '/api/general_set_more'):
        return ok([
          {'key': 'fabulous', 'value': '1'},
          {'key': 'fabulous_show', 'value': '支持'},
        ]);
      case ('GET', '/api/mobile/types') when q['type_mark'] == 'SQLB':
        return ok({
          'SQLB': [
            {'id': 1, 'type_name': '诉求'},
          ],
        });
      case ('GET', '/api/notice') when !q.containsKey('id'):
        return ok([notice]);
      case ('GET', '/api/notice') when q['id'] == '1':
        return ok(notice);
      case ('GET', '/api/appeal/42'):
        return ok(appeal);
      case ('GET', '/api/appeal'):
      case ('GET', '/api/appeal/my_follow'):
      case ('GET', '/api/appeal/my_appreal'):
      case ('GET', '/api/appraise/my_appraise'):
        final page = int.tryParse(q['page'] ?? '');
        if (page == null || page < 1) return SimHttpReply.unsupported(req);
        final visible =
            uri.path == '/api/appeal' &&
                (appeal['content'] as String).contains(q['keyword'] ?? '') &&
                (q['sqlb_id'] ?? '1') == '1' ||
            uri.path.endsWith('/my_follow') && appeal['is_follow'] == 1;
        return ok({
          'current_page': page,
          'last_page': 1,
          'total': visible ? 1 : 0,
          'data': [if (visible && page == 1) appeal],
        });
      case ('POST', '/api/appeal_follow/42') when req.bodyText == '{}':
      case ('POST', '/api/appeal/appeal_praise/42') when req.bodyBytes.isEmpty:
        final flag = uri.path.contains('appeal_follow')
            ? 'is_follow'
            : 'is_praise';
        if (fault == SimFault.business || fault == SimFault.ineligible) {
          return const SimHttpReply(status: 403);
        }
        appeal[flag] = appeal[flag] == 1 ? 0 : 1;
        return state.save(who, {flag: appeal[flag]}, ok(appeal), fault);
    }
    return SimHttpReply.unsupported(req);
  }
}
