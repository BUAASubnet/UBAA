final class LibbookStoreyPresentation {
  const LibbookStoreyPresentation({
    required this.id,
    required this.name,
    required this.freeNum,
    required this.totalNum,
  });
  final String id;
  final String name;
  final int freeNum;
  final int totalNum;
}

final class LibbookTimeSlotPresentation {
  const LibbookTimeSlotPresentation({
    required this.id,
    required this.start,
    required this.end,
    required this.label,
  });
  final String id;
  final String start;
  final String end;
  final String label;
}

final class LibbookDaySchedulePresentation {
  const LibbookDaySchedulePresentation({
    this.bookStart,
    this.bookEnd,
    this.bookClose,
    required this.day,
    required this.timeSlots,
  });
  final String? bookStart;
  final String? bookEnd;
  final String? bookClose;
  final String day;
  final List<LibbookTimeSlotPresentation> timeSlots;
}
