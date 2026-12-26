import 'package:ubaa_bindings/ubaa_bindings.dart'
    show FinanceIncomes, FinancePrivateReimbursements;

import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        FinanceIncome,
        FinanceIncomes,
        FinancePrivateReimbursement,
        FinancePrivateReimbursements,
        FinanceReimbursementStatus;

abstract interface class FinanceService {
  Future<ReadResult<FinanceIncomes>?> cached();
  Future<ReadResult<FinanceIncomes>> refresh();
  Future<ReadResult<FinancePrivateReimbursements>?>
  cachedPrivateReimbursements();
  Future<ReadResult<FinancePrivateReimbursements>>
  refreshPrivateReimbursements();
}
