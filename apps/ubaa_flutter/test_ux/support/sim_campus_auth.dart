part of 'sim_campus_routes.dart';

// 对应 Core tests/facade/sso_identity.rs 的合成网关自指回调，仍用本次路线的学生身份。
SimHttpReply? _gateway(SimRecordedRequest req, Uri uri, SimStudent who) {
  const origin = 'https://d.buaa.edu.cn';
  if (uri.host == 'sso.buaa.edu.cn' &&
      uri.path == '/login' &&
      uri.queryParameters['service'] == '$origin/login?cas_login=true') {
    return SimHttpReply.redirect(
      '$origin/https/77726476706e69737468656265737421f4b94389263126557a1dc7af96/login?cas_login=true&ticket=ST-${who.tag}',
      finalUrl: req.url,
    );
  }
  if (uri.host != 'd.buaa.edu.cn') return null;
  if (uri.path == '/login' &&
      uri.queryParameters['ticket'] == 'ST-${who.tag}' &&
      uri.queryParameters['cas_login'] == 'true') {
    return SimHttpReply.redirect(
      '$origin/token-login?token=${who.tag}',
      finalUrl: req.url,
    );
  }
  if (uri.path == '/token-login' && uri.queryParameters['token'] == who.tag) {
    return SimHttpReply.redirect(
      '$origin/',
      finalUrl: req.url,
      headers: {
        'Set-Cookie': ['GATEWAY=${who.tag}; Path=/; Secure'],
      },
    );
  }
  if (uri.path == '/' && req.cookieHeader.contains('GATEWAY=${who.tag}')) {
    return SimHttpReply.text('gateway ready', finalUrl: req.url);
  }
  return null;
}

// 原地登录沿用 interactive_auth 的图像挑战与原表单。答案只在本次请求中比较。
SimHttpReply? _challenge(SimRecordedRequest req, Uri uri, SimTaskCampus task) {
  if (req.method == 'GET' &&
      uri.path == '/captcha' &&
      uri.queryParameters['captchaId'] == 'synthetic-id') {
    task.images++;
    return simLoginImage();
  }
  if (uri.path != '/login') return null;
  if (req.method == 'GET') {
    return SimHttpReply.text(
      '''<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution"></form><script>config.captcha = { type: 'image', id: 'synthetic-id' }</script>''',
      contentType: 'text/html; charset=utf-8',
    );
  }
  if (req.method == 'POST') {
    final fields = Uri.splitQueryString(req.bodyText);
    if (fields['execution'] != 'synthetic-execution' ||
        fields['captcha'] != 'a2b3c4' ||
        fields['captchaResponse'] != fields['captcha'] ||
        fields['username'] != SimStudent.first.username ||
        fields['password'] != 'fixture-password' ||
        task.images == 0) {
      return const SimHttpReply(status: 401);
    }
    task.answers++;
    task.needsLogin = false;
  }
  return null;
}
