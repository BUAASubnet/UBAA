import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_keys.dart';
import '../../support/mapping.dart'
    show
        bridgeActionEligibility,
        bridgeCompactFields,
        bridgeCountResult,
        bridgeField,
        bridgePagination,
        bridgeRequiredQueryValue;
part 'cache_projection.dart';

String _libbookEligibilityLabel(ActionEligibility eligibility) =>
    switch (eligibility) {
      ActionEligibility.allowed => '是',
      ActionEligibility.denied => '否',
      ActionEligibility.unknown => '未知',
    };
