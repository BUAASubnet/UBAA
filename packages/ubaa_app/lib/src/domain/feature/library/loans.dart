import 'package:ubaa_bindings/ubaa_bindings.dart'
    show LibraryLoan, LibraryLoans, LibraryLoanRenewRequest;

import '../../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show LibraryLoan, LibraryLoans, LibraryLoanRenewRequest, LibraryLoanStatus;

typedef LibraryLoansReader =
    Future<ReadResult<LibraryLoans>> Function({bool forceRefresh});

LibraryLoanRenewRequest libraryLoanRenewRequestFromLoan(LibraryLoan loan) =>
    LibraryLoanRenewRequest(
      loanId: loan.id,
      dueDate: loan.dueDate,
      renewTimes: loan.renewTimes,
      canRenewTimes: loan.canRenewTimes,
    );
