import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/read_navigator.dart' show FeatureReadPage;
import 'access.dart';
import 'detail_list.dart';

/// 每日课程详情页承接签到二维码能力。
class SigninDetailView extends FeatureDetailView {
  const SigninDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.visible,
    super.readCacheEpoch,
    super.isLanding,
    super.key,
    this.access = const SigninDetailAccess(),
    this.paging = const FeatureDetailPaging(),
  }) : super(feature: FeatureId.signin);

  factory SigninDetailView.forPage(
    FeatureReadPage page, {
    required SigninDetailAccess access,
    required bool visible,
    required int readCacheEpoch,
  }) => SigninDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    visible: visible,
    isLanding: page.isLanding,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    readCacheEpoch: readCacheEpoch,
    access: access,
    paging: page.paging,
  );

  final SigninDetailAccess access;
  final FeatureDetailPaging paging;

  @override
  State<FeatureDetailView> createState() => _SigninDetailViewState();
}

class _SigninDetailViewState extends FeatureDetailViewState {
  SigninDetailView get _page => widget as SigninDetailView;

  @override
  Widget buildDetails(BuildContext context) => SigninDetailList(
    details: widget.snapshot.details,
    paging: _page.paging,
    filter: searchText,
    access: _page.access,
  );
}
