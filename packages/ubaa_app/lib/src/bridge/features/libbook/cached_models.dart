part of 'projection.dart';

bool bridgeIsLibbookCacheQuery(FeatureId feature, FeatureQuery query) =>
    feature == FeatureId.libbook &&
    {
      FeatureQueryView.summary,
      FeatureQueryView.libbookAreas,
      FeatureQueryView.libbookAreaDetail,
      FeatureQueryView.libbookSeats,
      FeatureQueryView.libbookBookings,
    }.contains(query.view);

bool bridgeLibbookDated(FeatureQuery query) => {
  FeatureQueryView.summary,
  FeatureQueryView.libbookAreas,
  FeatureQueryView.libbookSeats,
}.contains(query.view);
