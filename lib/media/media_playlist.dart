import '../utils/global_key_utils.dart';
import 'ids.dart';
import 'media_backend.dart';
import 'media_item.dart';
import 'media_kind.dart';

/// Backend-neutral playlist record. Holds metadata only — items are fetched
/// separately via the client.
class MediaPlaylist {
  /// Backend-opaque identifier (Plex `ratingKey`, Jellyfin playlist `Id`).
  final String id;
  final MediaBackend backend;
  final String title;
  final String? summary;
  final String? guid;

  /// Plex smart-playlist marker; always false for Jellyfin (no equivalent).
  final bool smart;

  /// `video`, `audio`, or `photo`. Drives default sort and rendering.
  final String playlistType;

  final int? durationMs;

  /// Number of items in the playlist.
  final int? leafCount;
  final int? viewCount;

  final int? addedAt;
  final int? updatedAt;
  final int? lastViewedAt;

  /// Plex composite (auto-generated grid). Null on Jellyfin.
  final String? compositeImagePath;
  final String? thumbPath;

  final String? serverId;
  final String? serverName;

  const MediaPlaylist({
    required this.id,
    required this.backend,
    required this.title,
    required this.playlistType,
    this.summary,
    this.guid,
    this.smart = false,
    this.durationMs,
    this.leafCount,
    this.viewCount,
    this.addedAt,
    this.updatedAt,
    this.lastViewedAt,
    this.compositeImagePath,
    this.thumbPath,
    this.serverId,
    this.serverName,
  });

  /// Image used to represent the playlist in browse views. A user-assigned
  /// poster ([thumbPath]) wins over the Plex auto-generated composite.
  String? get displayImagePath => thumbPath ?? compositeImagePath;

  /// Display-friendly title (alias of [title] for parity with [MediaItem]).
  String get displayTitle => title;

  String get globalKey => serverId != null ? buildGlobalKey(ServerId(serverId!), id) : id;

  /// This playlist as the metadata editor takes it.
  MediaItem toEditableItem() => MediaItem(
    id: id,
    backend: backend,
    kind: MediaKind.playlist,
    title: title,
    summary: summary,
    thumbPath: thumbPath,
    serverId: serverId,
    serverName: serverName,
  );

  /// This playlist with what editing can change taken from [edited]. The rest
  /// stays, as a single playlist is fetched without its server.
  MediaPlaylist withEditsFrom(MediaPlaylist edited) => MediaPlaylist(
    id: id,
    backend: backend,
    title: edited.title,
    summary: edited.summary,
    guid: guid,
    smart: smart,
    playlistType: playlistType,
    durationMs: durationMs,
    leafCount: leafCount,
    viewCount: viewCount,
    addedAt: addedAt,
    updatedAt: edited.updatedAt ?? updatedAt,
    lastViewedAt: lastViewedAt,
    compositeImagePath: edited.compositeImagePath ?? compositeImagePath,
    thumbPath: edited.thumbPath,
    serverId: serverId,
    serverName: serverName,
  );
}
