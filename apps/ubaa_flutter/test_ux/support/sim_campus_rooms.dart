import 'dart:convert';
import 'dart:io' show zlib;

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

part 'sim_campus_hangzhou.dart';

/// 仅在内存绘制两个几何图块，形状沿用 Core 的 reservation_support 场景。
String _block(int width, int height, int left, int top) {
  List<int> word(int value) => [
    for (final n in [24, 16, 8, 0]) (value >> n) & 255,
  ];
  List<int> chunk(String name, List<int> bytes) {
    final data = [...ascii.encode(name), ...bytes];
    var crc = 0xffffffff;
    for (final byte in data) {
      crc ^= byte;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0);
      }
    }
    return [...word(bytes.length), ...data, ...word(crc ^ 0xffffffff)];
  }

  final pixels = <int>[];
  for (var y = 0; y < height; y++) {
    pixels.add(0);
    for (var x = 0; x < width; x++) {
      final dx = x - left, dy = y - top;
      final border =
          dx >= 0 &&
          dx < 12 &&
          dy >= 0 &&
          dy < 12 &&
          (dx == 0 || dy == 0 || dx == 11 || dy == 11);
      pixels.addAll(
        border ? [0, 0, 0, 255] : [255, 255, 255, left == 0 ? 0 : 255],
      );
    }
  }
  return base64Encode([
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    ...chunk('IHDR', [...word(width), ...word(height), 8, 6, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(pixels)),
    ...chunk('IEND', []),
  ]);
}

// 只在内存生成几何图块，用于触发 SSO 的手动输入流程。
SimHttpReply simLoginImage() => SimHttpReply(
  bodyBytes: base64Decode(_block(64, 32, 30, 10)),
  headers: const {
    'Content-Type': ['image/png'],
  },
);

Map<String, dynamic> _reservation(int id, String date, String theme) => {
  'id': id,
  'tradeNo': '合成订单$id',
  'venueSiteId': 4,
  'venueName': '示例研讨室',
  'venueSpaceName': '示例房间',
  'siteName': '二层',
  'theme': theme,
  'reservationDate': date,
  'reservationStartDate': '$date 14:00:00',
  'reservationEndDate': '$date 15:35:00',
  'orderStatus': 1,
  'checkStatus': 1,
  'purposeType': 3,
};

extension ReservationsRoutes on CampusResources {
  SimHttpReply roomFixture(SimRecordedRequest req, Uri uri) {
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

  SimHttpReply rooms(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    const base = '/venue-zhjs-server';
    final fault = this.fault;
    final data = state.forStudent(who);
    final booking = school.task?.booking;
    final compare = booking == SimBooking.comparison;
    final orders = [
      for (final row
          in data['orders'] as List? ??
              [
                _reservation(
                  9 + who.index,
                  school.day(booking == null ? 1 + who.index : 3),
                  '${school.title}讨论',
                ),
              ])
        Map<String, dynamic>.from(row),
    ];
    bool busy(String date) =>
        fault == SimFault.ineligible ||
        orders.any(
          (o) => o['reservationDate'] == date && o['orderStatus'] == 1,
        );
    SimHttpReply ok(Object value) =>
        SimHttpReply.json({'code': 200, 'data': value});
    SimHttpReply save(SimHttpReply reply) =>
        state.save(who, {'orders': orders}, reply, fault);
    Map<String, dynamic> view(Map<String, dynamic> order) => {
      ...order,
      if (fault == SimFault.ineligible) 'checkStatus': -2,
    };
    final id = int.tryParse(uri.pathSegments.last);
    final order = orders.where((o) => o['id'] == id).singleOrNull;
    switch ((req.method, uri.path)) {
      case ('GET', '$base/sso/manageLogin'):
      case ('POST', '$base/api/login'):
        return roomFixture(req, uri);
      case ('GET', '$base/api/front/website/venues'):
        if (!compare) return roomFixture(req, uri);
        final site =
            jsonDecode(readFixtureText('readonly/cgyy-sites.json'))['data'][0]
                as Map;
        return ok([
          for (final key in _rooms.keys) {...site, 'id': int.parse(key)},
        ]);
      case ('GET', '$base/api/codes'):
        return ok([
          {'key': 3, 'name': '学术研讨类'},
        ]);
      case ('GET', '$base/api/reservation/day/info')
          when compare
              ? _rooms.containsKey(uri.queryParameters['venueSiteId'])
              : uri.queryParameters['venueSiteId'] == '4':
        final date = uri.queryParameters['searchDate'];
        if (date == null || DateTime.tryParse(date) == null) {
          return SimHttpReply.unsupported(req);
        }
        final body = jsonDecode(
          readFixtureText('readonly/cgyy-day.json'),
        )['data'];
        if (compare) {
          _comparison(
            body,
            date,
            uri.queryParameters['venueSiteId']!,
            busy(date),
          );
          return ok(body);
        }
        final slots = (body['reservationDateSpaceInfo'] as Map).values.single;
        if (!busy(date) && date.compareTo(school.day(0)) >= 0) {
          slots[0]['242'].addAll({
            'reservationStatus': 1,
            'startDate': '$date 14:00:00',
            'endDate': '$date 15:35:00',
          });
        }
        body['reservationDateList'] = [
          for (var i = 0; i < 7; i++) school.day(i),
        ];
        body['reservationDateSpaceInfo'] = {date: slots};
        return ok(body);
      case ('GET', '$base/api/captcha/get'):
        return ok({
          'success': true,
          'repData': {
            'secretKey': '0123456789abcdef',
            'token': 'fixture-${who.tag}',
            'originalImageBase64': _block(64, 32, 30, 10),
            'jigsawImageBase64': _block(12, 12, 0, 0),
          },
        });
      case ('POST', '$base/api/captcha/check'):
        final form = Uri.splitQueryString(req.bodyText);
        return ok({'success': form['token'] == 'fixture-${who.tag}'});
      case ('POST', '$base/api/reservation/order/info'):
      case ('POST', '$base/api/reservation/order/submit'):
        final form = Uri.splitQueryString(req.bodyText);
        final date = form['reservationDate'];
        final slot = (jsonDecode(
          form['reservationOrderJson'] ?? '[]',
        ) as List).singleOrNull;
        if (date == null ||
            DateTime.tryParse(date) == null ||
            form['venueSiteId'] != '4' ||
            slot?['spaceId'] != (compare ? 52 : 6) ||
            slot?['timeId'] != (compare ? 52 : 242) ||
            slot?['venueSpaceGroupId'] != null) {
          return SimHttpReply.unsupported(req);
        }
        if (date.compareTo(school.day(0)) < 0 ||
            busy(date) ||
            fault == SimFault.business) {
          return SimHttpReply.json({'code': 403});
        }
        if (uri.path.endsWith('/info')) return ok({});
        if (form['purposeType'] != '3' || (form['theme'] ?? '').isEmpty) {
          return SimHttpReply.unsupported(req);
        }
        final next = compare ? 852 : 88 + who.index + 2 * (orders.length - 1);
        final created = _reservation(next, date, form['theme']!);
        if (compare) {
          created['venueSpaceName'] = '竹影室';
          created['reservationStartDate'] = '$date 15:30:00';
          created['reservationEndDate'] = '$date 16:30:00';
        } else if (booking != null) {
          // 实际时段由独立订单查询交付，不能从申请时刻或提交收据推出。
          created['reservationStartDate'] = '$date 14:10:00';
          created['reservationEndDate'] = '$date 15:10:00';
          if (booking == SimBooking.pending) created['checkStatus'] = 2;
        }
        orders.insert(0, created);
        return save(
          ok({
            if (booking != SimBooking.missingId) 'orderInfo': {'id': next},
          }),
        );
      case ('GET', '$base/api/orders/mine'):
        final page = int.tryParse(uri.queryParameters['page'] ?? '0') ?? 0;
        final size = int.tryParse(uri.queryParameters['size'] ?? '20') ?? 20;
        if (page < 0 || size < 1) return SimHttpReply.unsupported(req);
        return ok({
          'totalElements': orders.length,
          'totalPages': (orders.length / size).ceil(),
          'number': page,
          'size': size,
          'content': orders.skip(page * size).take(size).map(view).toList(),
        });
      case ('GET', final path)
          when order != null && path == '$base/api/orders/$id':
        school.orderDetails++;
        school.task?.detailsServed++;
        return ok(view(order));
      case ('POST', final path)
          when order != null && path == '$base/api/orders/new/cancel/$id':
        if (order['orderStatus'] != 1 ||
            fault == SimFault.business ||
            fault == SimFault.ineligible) {
          return SimHttpReply.json({'code': 403});
        }
        order['orderStatus'] = 2;
        return save(SimHttpReply.json({'code': 200}));
    }
    return SimHttpReply.unsupported(req);
  }
}

// 每个站点开放一个房间，保留站点列表顺序。房间内的时段仍由 Core 解析。
const _rooms = {
  '3': (31, '松风室', '14:00', '15:00'),
  '4': (52, '竹影室', '15:30', '16:30'),
  '5': (76, '溪桥室', '17:30', '18:30'),
};

void _comparison(
  Map<String, dynamic> body,
  String date,
  String site,
  bool busy,
) {
  final (id, name, start, end) = _rooms[site]!;
  body['reservationDateList'] = [date];
  body['spaceTimeInfo'] = [
    {'id': id, 'beginTime': start, 'endTime': end},
  ];
  body['reservationDateSpaceInfo'] = {
    date: [
      {
        'id': id,
        'spaceName': name,
        'venueSiteId': int.parse(site),
        '$id': {
          'reservationStatus': busy && id == 52 ? 2 : 1,
          'orderId': null,
          'tradeNo': null,
          'takeUp': false,
          'startDate': '$date $start:00',
          'endDate': '$date $end:00',
        },
      },
    ],
  };
}
