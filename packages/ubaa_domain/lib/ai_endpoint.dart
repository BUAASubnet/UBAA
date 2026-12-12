/// 服务设置与本机材料使用同一地址规则。模拟中继只接受调试入口的回环原点。
bool validAiEndpoint(String address) {
  const simulation =
      bool.fromEnvironment('UBAA_UX_SIM') &&
      !bool.fromEnvironment('dart.vm.product') &&
      !bool.fromEnvironment('dart.vm.profile');
  final url = Uri.tryParse(address);
  if (url == null) return false;
  if (simulation && url.scheme == 'http') {
    return url.port > 0 &&
        url.port <= 65535 &&
        address == 'http://127.0.0.1:${url.port}';
  }
  return url.scheme == 'https' &&
      url.host.isNotEmpty &&
      url.userInfo.isEmpty &&
      !url.hasQuery &&
      !url.hasFragment;
}
