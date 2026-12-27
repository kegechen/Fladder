import 'dart:developer';

import 'package:chopper/chopper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:logging/logging.dart' as logging;

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/models/item_base_model.dart';
import 'package:fladder/models/items/episode_model.dart';
import 'package:fladder/models/items/item_shared_models.dart';
import 'package:fladder/models/items/season_model.dart';
import 'package:fladder/models/items/series_model.dart';
import 'package:fladder/models/items/special_feature_model.dart';
import 'package:fladder/models/seerr/seerr_dashboard_model.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/related_provider.dart';
import 'package:fladder/providers/seerr_api_provider.dart';
import 'package:fladder/providers/service_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/seerr/seerr_models.dart';
import 'package:fladder/util/item_base_model/item_base_model_extensions.dart';

final seriesDetailsProvider =
    StateNotifierProvider.autoDispose.family<SeriesDetailViewNotifier, SeriesModel?, String>((ref, id) {
  return SeriesDetailViewNotifier(ref);
});

class SeriesDetailViewNotifier extends StateNotifier<SeriesModel?> {
  SeriesDetailViewNotifier(this.ref) : super(null);

  final Ref ref;

  late final JellyService api = ref.read(jellyApiProvider);

  Future<Response?> fetchDetails(ItemBaseModel seriesModel) async {
    try {
      if (seriesModel is SeriesModel) {
        state = state ?? seriesModel;
      }
      SeriesModel? newState;
      final response = await api.usersUserIdItemsItemIdGet(itemId: seriesModel.id);
      if (response.body == null) return null;
      newState = (response.bodyOrThrow as SeriesModel).copyWith(
        related: state?.related ?? const [],
        seerrRelated: state?.seerrRelated ?? const [],
        seerrRecommended: state?.seerrRecommended ?? const [],
        availableEpisodes: state?.availableEpisodes ?? const [],
        seasons: state?.seasons ?? const [],
        canDownload: state?.canDownload ?? false,
      );

      state = newState;

      final seasonsFuture = api.showsSeriesIdSeasonsGet(
        seriesId: seriesModel.id,
        enableUserData: false,
      );

      final episodesFuture = api.showsSeriesIdEpisodesGet(
        seriesId: seriesModel.id,
        enableUserData: true,
        fields: [
          ItemFields.mediastreams,
          ItemFields.mediasources,
          ItemFields.overview,
          ItemFields.candownload,
        ],
      );

      final (seasons, episodes) = await (seasonsFuture, episodesFuture).wait;
      if (!mounted) return response;

      final newEpisodes = EpisodeModel.episodesFromDto(
        episodes.body?.items,
        ref,
      );

      final episodesCanDownload = newEpisodes.any((episode) => episode.canDownload == true);

      newState = newState.copyWith(
        seasons: SeasonModel.seasonsFromDto(seasons.body?.items, ref).map(
          (element) {
            final unPlayedCount = newEpisodes
                .where((episode) =>
                    episode.season == element.season &&
                    episode.status == EpisodeStatus.available &&
                    episode.userData.played == false)
                .length;
            return element.copyWith(
              canDownload: true,
              episodes: newEpisodes.where((episode) => episode.season == element.season).toList(),
              userData: UserData(
                unPlayedItemCount: unPlayedCount,
                played: unPlayedCount == 0,
              ),
            );
          },
        ).toList(),
        canDownload: episodesCanDownload,
        availableEpisodes: newEpisodes,
      );

      // Publish seasons and episodes immediately so the episode strip renders without
      // waiting on secondary calls (special features, related, seerr).
      state = newState;

      final specialFeaturesFuture = () async {
        try {
          return (await api.itemsItemIdSpecialFeaturesGet(itemId: seriesModel.id)).body ?? <BaseItemDto>[];
        } catch (e, s) {
          log("Failed to get special features for series id ${seriesModel.id} due to $e",
              level: logging.Level.WARNING.value, error: e, stackTrace: s);
          return <BaseItemDto>[];
        }
      }();

      final relatedFuture = () async {
        try {
          return (await ref.read(relatedUtilityProvider).relatedContent(seriesModel.id)).body ?? <ItemBaseModel>[];
        } catch (e, s) {
          log("Failed to get related content for series id ${seriesModel.id} due to $e",
              level: logging.Level.WARNING.value, error: e, stackTrace: s);
          return <ItemBaseModel>[];
        }
      }();

      final (specialFeatures, relatedItems) = await (specialFeaturesFuture, relatedFuture).wait;
      if (!mounted) return response;

      List<SeerrDashboardPosterModel> seerrRelated = const [];
      List<SeerrDashboardPosterModel> seerrRecommended = const [];

      String? seerrUrl;

      final seerrCreds = ref.read(userProvider)?.seerrCredentials;
      if (seerrCreds?.isConfigured == true) {
        final tmdbId = (state ?? newState).tmdbId;
        if (tmdbId != null) {
          try {
            final seerr = ref.read(seerrApiProvider);
            seerrRelated = await seerr.discoverRelatedSeries(tmdbId: tmdbId);
            seerrRecommended = await seerr.discoverRecommendedSeries(tmdbId: tmdbId);
            final seerrPoster = await seerr.fetchDashboardPosterFromIds(
              tmdbId: tmdbId,
              mediaType: SeerrMediaType.tvshow,
            );
            final status = seerrPoster?.mediaInfo?.mediaStatus;
            if (status != SeerrMediaStatus.unknown) {
              final seerrServerUrl = ref.read(userProvider.select((value) => value?.seerrCredentials?.serverUrl));
              seerrUrl = '${seerrServerUrl}tv/$tmdbId';
            }
          } catch (e, s) {
            log("Failed to get Seerr metadata for series id ${seriesModel.id} due to $e",
                level: logging.Level.WARNING.value, error: e, stackTrace: s);
          }
        }
      }

      if (!mounted) return response;
      final current = state ?? newState;
      state = current.copyWith(
        specialFeatures: SpecialFeatureModel.specialFeaturesFromDto(specialFeatures, ref),
        related: relatedItems,
        seerrRelated: seerrRelated,
        seerrRecommended: seerrRecommended,
        overview: current.overview.copyWith(
          seerrUrl: seerrUrl,
        ),
      );
      return response;
    } catch (e) {
      log("Error fetching series details: $e");
      return null;
    }
  }

  void updateEpisodeInfo(EpisodeModel episode) {
    final index = state?.availableEpisodes?.indexWhere((e) => e.id == episode.id);

    final newList = state?.availableEpisodes?.toList() ?? [];
    newList[index ?? 0] = episode;

    if (index != null) {
      state = state?.copyWith(
        availableEpisodes: newList,
      );
    }
  }

  void setCurrentEpisode(EpisodeModel? episodeModel) {
    state = state?.copyWith(selectedEpisode: episodeModel);
  }
}
