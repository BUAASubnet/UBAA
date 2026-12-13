part of 'sim_campus_state.dart';

/// 只为助手的合成校园保存命中的操作和路线，不保留请求或表单。
enum TaskEndpoint {
  exams,
  schedule,
  loans,
  limits,
  renew,
  venues,
  slots,
  orderInfo,
  challenge,
  challengeCheck,
  submit,
  orders,
  detail,
}

enum SimBooking { established, missingId, pending, comparison }

final class SimTaskCampus {
  SimTaskCampus({
    this.examOffset,
    this.booking,
    this.outside = false,
    this.compareBooks = false,
  });

  final bool outside, compareBooks;
  final int? examOffset;
  final SimBooking? booking;
  final calls = <({TaskEndpoint endpoint, String route, int? orderId})>[];
  ({String due, int renewals})? loanList;

  int? loanLimit;
  bool failRenewalCheck = false;
  bool challengeAfterRenewal = false;
  bool needsLogin = false;
  int images = 0, answers = 0, detailsServed = 0;

  void observe(SimRecordedRequest req, Uri uri) {
    const academic = '/jwapp/sys/homeapp/api/home/student';
    const library = '/meta-local/opac/users';
    const rooms = '/venue-zhjs-server/api';
    int? orderId;
    final endpoint = switch ((uri.host, req.method, uri.path)) {
      ('byxt.buaa.edu.cn', 'GET', '$academic/exams.do') => TaskEndpoint.exams,
      ('byxt.buaa.edu.cn', 'POST', '$academic/getMyScheduleDetail.do') =>
        TaskEndpoint.schedule,
      ('space.lib.buaa.edu.cn', 'GET', '$library/loans') => TaskEndpoint.loans,
      ('space.lib.buaa.edu.cn', 'GET', '$library/loan_max_renew_times') =>
        TaskEndpoint.limits,
      ('space.lib.buaa.edu.cn', 'POST', '$library/batch_renew') =>
        TaskEndpoint.renew,
      ('cgyy.buaa.edu.cn', 'GET', '$rooms/front/website/venues') =>
        TaskEndpoint.venues,
      ('cgyy.buaa.edu.cn', 'GET', '$rooms/reservation/day/info') =>
        TaskEndpoint.slots,
      ('cgyy.buaa.edu.cn', 'POST', '$rooms/reservation/order/info') =>
        TaskEndpoint.orderInfo,
      ('cgyy.buaa.edu.cn', 'GET', '$rooms/captcha/get') =>
        TaskEndpoint.challenge,
      ('cgyy.buaa.edu.cn', 'POST', '$rooms/captcha/check') =>
        TaskEndpoint.challengeCheck,
      ('cgyy.buaa.edu.cn', 'POST', '$rooms/reservation/order/submit') =>
        TaskEndpoint.submit,
      ('cgyy.buaa.edu.cn', 'GET', '$rooms/orders/mine') => TaskEndpoint.orders,
      ('cgyy.buaa.edu.cn', 'GET', final path)
          when path.startsWith('$rooms/orders/') =>
        TaskEndpoint.detail,
      _ => null,
    };
    if (endpoint == null) return;
    if (endpoint == TaskEndpoint.detail) {
      orderId = int.tryParse(uri.pathSegments.last);
    }
    calls.add((endpoint: endpoint, route: req.route, orderId: orderId));
  }
}
