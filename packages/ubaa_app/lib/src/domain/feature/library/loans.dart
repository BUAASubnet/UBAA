import 'package:ubaa_bindings/ubaa_bindings.dart'
    show LibraryLoan, LibraryLoanRenewRequest;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus;

typedef LibraryLoansReader =
    Future<List<LibraryLoan>> Function({bool forceRefresh});

LibraryLoanRenewRequest libraryLoanRenewRequestFromLoan(LibraryLoan loan) =>
    LibraryLoanRenewRequest(
      loanId: loan.id,
      dueDate: loan.dueDate,
      renewTimes: loan.renewTimes,
      canRenewTimes: loan.canRenewTimes,
    );
