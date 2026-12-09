import 'package:meta/meta.dart';

/// 图书馆对一条在借记录给出的业务状态；未识别的值保持为 unknown。
enum LibraryLoanStatus { normal, soon, overdue, other }

/// 一条当前借阅记录；标识只在当前账号与路线内作为续借目标。
@immutable
class LibraryLoan {
  const LibraryLoan({
    required this.id,
    required this.title,
    this.author,
    this.loanDate,
    this.dueDate,
    this.renewTimes,
    this.canRenewTimes,
    this.status = LibraryLoanStatus.other,
    this.location,
  });

  final String id;
  final String title;
  final String? author;
  final String? loanDate;
  final String? dueDate;
  final int? renewTimes;
  final int? canRenewTimes;
  final LibraryLoanStatus status;
  final String? location;
}

typedef LibraryLoansReader =
    Future<List<LibraryLoan>> Function({bool forceRefresh});

/// 续借请求携带用户查看借阅记录时的应还日期和续借次数。
@immutable
final class LibraryLoanRenewRequest {
  const LibraryLoanRenewRequest({
    required this.loanId,
    this.dueDate,
    this.renewTimes,
    this.canRenewTimes,
  });

  LibraryLoanRenewRequest.fromLoan(LibraryLoan loan)
    : loanId = loan.id,
      dueDate = loan.dueDate,
      renewTimes = loan.renewTimes,
      canRenewTimes = loan.canRenewTimes;

  final String loanId;
  final String? dueDate;
  final int? renewTimes;
  final int? canRenewTimes;
}
