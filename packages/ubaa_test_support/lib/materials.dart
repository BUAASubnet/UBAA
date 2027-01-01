import 'package:ubaa_app/shared_accounts.dart';
import 'package:flutter_test/flutter_test.dart';

LocalAccountStore syntheticMaterials(
  SecureStorageTransport transport, {
  WidgetTester? tester,
}) => LocalAccountStore(SecureStorage(transport: transport));
