import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../features/exam/timeline.dart' show uiAcademicSearchValues;
import '../../features/coursework/course_participation.dart'
    show CourseParticipationContent;
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import 'access.dart';

/// 每日课程列表承接二维码和签到状态读取能力。
class SigninDetailList extends StatefulWidget {
  const SigninDetailList({
    required this.details,
    required this.paging,
    required this.filter,
    required this.access,
  });

  final List<FeatureDetail> details;
  final FeatureDetailPaging paging;
  final String filter;
  final SigninDetailAccess access;

  @override
  State<SigninDetailList> createState() => _SigninDetailListState();
}

class _SigninDetailListState extends State<SigninDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant SigninDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _filterGeneration++;
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.filter.trim().toLowerCase();
    final details = query.isEmpty
        ? widget.details
        : widget.details
              .where(
                (detail) => <String>[
                  detail.title,
                  ...uiAcademicSearchValues(detail.presentation),
                  if (detail.subtitle case final subtitle?) subtitle,
                  for (final field in detail.fields) ...[
                    field.label,
                    field.value,
                  ],
                ].any((value) => value.toLowerCase().contains(query)),
              )
              .toList(growable: false);
    final paging = widget.paging;
    return InfiniteScroll(
      onLoadMore: paging.onLoadMore,
      loading: paging.loading,
      error: paging.error,
      hasMore: paging.hasMore,
      child: KeyedSubtree(
        key: ValueKey((paging.generation, _filterGeneration)),
        child: details.isEmpty
            ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
            : details.every(
                (detail) => detail.presentation is SigninPresentation,
              )
            ? CourseParticipationContent(
                feature: FeatureId.signin,
                details: details,
                evaluationRow: (_) => const SizedBox.shrink(),
                onFetchSigninQr: widget.access.fetchQr,
                onSaveSigninQr: widget.access.saveQr,
                onCheckSigninStatus: widget.access.checkStatus,
              )
            : ListView.separated(
                padding: UbaaTheme.pageInsets(context, top: 8),
                itemCount: details.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, index) => FeatureDetailCard(
                  detail: details[index],
                  actions: const [],
                ),
              ),
      ),
    );
  }
}
