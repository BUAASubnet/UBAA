part of 'sim_campus_rooms.dart';

/// 只模拟已经登录杭州 SSO 的免费单人空间，订单号与北京研讨室分开。
extension HangzhouRoutes on CampusResources {
  SimHttpReply hangzhou(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    const base = '/venue-server/api';
    final data = state.forStudent(who);
    final orders = [
      for (final row in data['hangzhou'] as List? ?? [])
        Map<String, dynamic>.from(row),
    ];
    final fault = this.fault;
    final days = [for (var i = 0; i < 3; i++) school.day(i)];
    bool busy(String date) =>
        fault == SimFault.ineligible ||
        orders.any(
          (r) => r['reservationDate'] == date && r['orderStatus'] == 1,
        );
    final q = uri.queryParameters;
    final form = req.method == 'POST' ? Uri.splitQueryString(req.bodyText) : q;
    final number = form['venueTradeNo'];
    final pending = number == null
        ? null
        : state.pendingHangzhou[(who, number)];
    final order = orders
        .where((r) => r['tradeNo'] == number && r['orderStatus'] == 1)
        .singleOrNull;
    SimHttpReply ok(Object? value) =>
        SimHttpReply.json({'code': 200, 'data': value, 'message': 'OK'});
    SimHttpReply save(SimHttpReply reply) =>
        state.save(who, {'hangzhou': orders}, reply, fault);
    switch ((req.method, uri.path)) {
      case ('GET', '/venue-server/loginto') when q['id_token'] == 'jwt-fixture':
        return SimHttpReply.redirect(
          'https://hzsm.buaa.edu.cn/venue/login',
          finalUrl: req.url,
          headers: {
            'Set-Cookie': ['sso_buaa_h3i_token=hz-${who.tag}; Path=/'],
          },
        );
      case ('GET', '/venue/login'):
        return SimHttpReply.text(
          '<html>venue</html>',
          contentType: 'text/html',
        );
      case ('POST', '$base/login')
          when req.header('sso-token') == 'hz-${who.tag}':
        return ok({
          'roles': [
            {'id': 3, 'roleType': 1, 'name': '合成角色'},
          ],
          'token': {'access_token': 'access-${who.tag}'},
        });
      case ('POST', '/venue-server/roleLogin') when form['roleid'] == '3':
        return ok({
          'token': {'access_token': 'role-${who.tag}'},
        });
      case ('GET', '$base/front/website/venue_information'):
        return ok({
          'venueView': null,
          'siteList': [
            {
              'siteId': 323,
              'siteName': '合成楼',
              'venueName': '合成讨论室',
              'campusName': '杭州校区',
            },
          ],
        });
      case ('GET', '$base/reservation/day/info')
          when q['venueSiteId'] == '323' && days.contains(q['searchDate']):
        final day = q['searchDate']!;
        return ok({
          'advanceReservationDays': 3,
          'reservationTotalNum': 1,
          'isTakeUp': 0,
          'isFee': 0,
          'reservationDateList': days,
          'spaceTimeInfo': [
            {
              'id': 331101,
              'beginTime': '09:00',
              'endTime': '10:00',
              'limitRoles': null,
            },
          ],
          'reservationDateSpaceInfo': {
            day: [
              {
                'id': 70,
                'venueSiteId': 323,
                'spaceName': '合成讨论室',
                'venueSpaceGroupId': null,
                '331101': {
                  'adminTake': false,
                  'adminRemark': '',
                  'tradeNo': null,
                  'orderId': null,
                  'reservationStatus': busy(day) ? 2 : 1,
                  'orderFee': null,
                  'startDate': '$day 09:00',
                  'endDate': '$day 10:00',
                  'useNum': 0,
                  'waitNum': 0,
                  'alreadyNum': busy(day) ? 1 : 0,
                  'takeUp': false,
                  'takeUpExplain': null,
                  'spaceName': '合成讨论室',
                },
              },
            ],
          },
          'weekDisplay': false,
          'token': 'day-${who.tag}',
          'orderParamView': {},
          'siteParam': {},
          'notReserveType': 0,
        });
      case ('GET', '$base/captcha/get'):
        return ok({
          'repCode': '0000',
          'repData': {
            'secretKey': 'abcdefghijklmnop',
            'token': 'hz-${who.tag}',
            'originalImageBase64': _block(310, 155, 120, 45),
            'jigsawImageBase64': _block(12, 12, 0, 0),
            'result': false,
          },
          'success': true,
        });
      case ('POST', '$base/captcha/check')
          when form['token'] == 'hz-${who.tag}':
        return ok({
          'repCode': '0000',
          'repData': {'result': true},
          'success': true,
        });
      case ('POST', '$base/reservation/order/submit')
          when form['orderPrice'] == '0' &&
              form['venueSiteId'] == '323' &&
              form['captchaToken'] == 'hz-${who.tag}':
        final slot = (jsonDecode(
          form['reservationOrderJson'] ?? '[]',
        ) as List).singleOrNull;
        final date = form['reservationDate'];
        if (slot?['spaceId'] != '70' ||
            slot?['timeId'] != '331101' ||
            date == null ||
            !days.contains(date)) {
          return SimHttpReply.unsupported(req);
        }
        if (busy(date) || fault == SimFault.business) {
          return SimHttpReply.json({
            'code': 400,
            'data': null,
            'message': '订单已失效',
          });
        }
        final id = (data['hangzhouSequence'] as int? ?? 71423 + who.index) + 2;
        final row = {
          'id': id,
          'tradeNo': 'D$id',
          'reservationStartDate': '$date 09:00:00',
          'reservationEndDate': '$date 10:00:00',
        };
        // 只有零元确认完成，预约才生效。未确认的订单不写入有效预约列表。
        state.pendingHangzhou[(who, 'D$id')] = {
          ...row,
          'reservationDate': date,
          'venueSiteId': 323,
          'orderStatus': 1,
        };
        return state.save(
          who,
          {'hangzhouSequence': id},
          ok(row),
          SimFault.none,
        );
      case ('GET', '$base/venue/finances/order/detail') when pending != null:
        return ok({
          'payFee': 0.0,
          'payStatus': 1,
          'orderStatus': 1,
          'orderId': pending['id'],
        });
      case ('POST', '$base/venue/finances/order/pay')
          when pending != null && number != null && form['isApp'] == '0':
        if (busy(pending['reservationDate'])) {
          return SimHttpReply.unsupported(req);
        }
        state.pendingHangzhou.remove((who, number));
        orders.insert(0, pending);
        return save(ok({'payFee': 0.0}));
      case ('GET', '$base/orders/mine'):
        final page = int.parse(q['page']!), size = int.parse(q['size']!);
        return ok({
          'content': orders.skip(page * size).take(size).toList(),
          'totalElements': orders.length,
          'totalPages': (orders.length / size).ceil(),
          'size': size,
          'number': page,
        });
      case ('GET', '$base/orders/cancel_tip'):
        return ok({'tip': '合成取消提醒'});
      case ('POST', '$base/venue/finances/order/cancel')
          when order != null && form['handleReason']?.isNotEmpty == true:
        order['orderStatus'] = 2;
        return save(
          SimHttpReply.json({'code': 200, 'data': null, 'message': 'success'}),
        );
    }
    return SimHttpReply.unsupported(req);
  }
}
