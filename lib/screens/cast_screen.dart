import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../i18n/strings.g.dart';
import '../media/media_item.dart';
import '../media/media_item_types.dart';
import '../services/cast/cast_controller.dart';
import '../services/cast/cast_session.dart';
import '../theme/mono_tokens.dart';
import '../utils/formatters.dart';
import '../utils/provider_extensions.dart';
import '../media/ids.dart';
import '../utils/video_player_navigation.dart';
import '../widgets/app_icon.dart';
import '../widgets/focused_scroll_scaffold.dart';
import '../widgets/optimized_media_image.dart';

Future<void> openCastScreen(NavigatorState navigator) =>
    navigator.push(MaterialPageRoute<void>(builder: (_) => const CastScreen()));

/// The remote for a video playing on a television.
class CastScreen extends StatefulWidget {
  const CastScreen({super.key, this.controller});

  final CastController? controller;

  @override
  State<CastScreen> createState() => _CastScreenState();
}

class _CastScreenState extends State<CastScreen> {
  late final CastController _cast = widget.controller ?? CastController.instance;
  late final Timer _clock;

  /// Held while a slider is dragged, so the receiver's reports do not pull it
  /// out from under the finger.
  double? _seekingTo;
  double? _volumeTo;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _cast.addListener(_onCastChanged);
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_cast.isPlaying && _seekingTo == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _cast.removeListener(_onCastChanged);
    super.dispose();
  }

  void _onCastChanged() {
    if (!mounted || _leaving) return;
    if (!_cast.isCasting) {
      _leaving = true;
      // Remove this page only, whatever was opened over it.
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
      return;
    }
    setState(() {});
  }

  Future<void> _continueHere() async {
    _leaving = true;
    final back = await _cast.stop();
    if (!mounted) return;
    if (back == null) return Navigator.of(context).pop();
    await navigateToVideoPlayer(
      context,
      metadata: back.item.copyWith(viewOffsetMs: back.position.inMilliseconds),
      selectedMediaIndex: back.mediaIndex,
      selectedMediaSourceId: back.mediaSourceId,
      initialPosition: back.position,
      resolveWatchState: false,
      usePushReplacement: true,
    );
  }

  Future<void> _seek(Duration target) async {
    setState(() => _seekingTo = target.inMilliseconds.toDouble());
    await _cast.seek(target);
    if (mounted) setState(() => _seekingTo = null);
  }

  @override
  Widget build(BuildContext context) {
    final item = _cast.item;
    final device = _cast.device;
    if (item == null || device == null) return const Scaffold();
    return FocusedScrollScaffold(
      title: Text(
        _cast.isReconnecting ? t.cast.reconnecting(device: device.name) : t.cast.castingTo(device: device.name),
      ),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          sliver: SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(children: [_artwork(item), const SizedBox(height: 24), ..._controls(item)]),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _artwork(MediaItem item) => ClipRRect(
    borderRadius: BorderRadius.circular(tokens(context).radiusSm),
    child: OptimizedMediaImage.poster(
      client: context.tryGetMediaClientForServer(serverIdOrNull(item.serverId)),
      imagePath: item.grandparentThumbPath ?? item.thumbPath,
      width: 180,
      height: 270,
    ),
  );

  List<Widget> _controls(MediaItem item) {
    final theme = Theme.of(context);
    final enabled = !_cast.isReconnecting;
    final end = _cast.duration.inMilliseconds.toDouble();
    final shown = (_seekingTo ?? _cast.position.inMilliseconds.toDouble()).clamp(0.0, end);
    final waiting = _cast.state == CastPlayerState.buffering || _cast.state == CastPlayerState.loading;
    final volume = _volumeTo ?? _cast.volume;
    return [
      Text(item.displayTitle, style: theme.textTheme.titleLarge, textAlign: .center),
      if (item.isEpisode && item.title != null)
        Text(item.title!, style: theme.textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted)),
      const SizedBox(height: 16),
      if (end > 0) ...[
        Slider(
          value: shown,
          max: end,
          onChanged: enabled ? (value) => setState(() => _seekingTo = value) : null,
          onChangeEnd: (value) => unawaited(_seek(Duration(milliseconds: value.round()))),
        ),
        Row(
          mainAxisAlignment: .spaceBetween,
          children: [
            Text(formatDurationTimestamp(Duration(milliseconds: shown.round()))),
            Text(formatDurationTimestamp(_cast.duration)),
          ],
        ),
      ],
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: .center,
        children: [
          IconButton(
            iconSize: 36,
            tooltip: t.videoControls.seekBackwardButton(seconds: 10),
            onPressed: enabled ? () => unawaited(_seek(_cast.position - const Duration(seconds: 10))) : null,
            icon: const AppIcon(Symbols.replay_10_rounded),
          ),
          const SizedBox(width: 16),
          IconButton.filled(
            iconSize: 48,
            tooltip: _cast.isPlaying ? t.common.pause : t.common.play,
            onPressed: enabled && !waiting ? () => unawaited(_cast.togglePlayback()) : null,
            icon: AppIcon(_cast.isPlaying ? Symbols.pause_rounded : Symbols.play_arrow_rounded, fill: 1),
          ),
          const SizedBox(width: 16),
          IconButton(
            iconSize: 36,
            tooltip: t.videoControls.seekForwardButton(seconds: 30),
            onPressed: enabled ? () => unawaited(_seek(_cast.position + const Duration(seconds: 30))) : null,
            icon: const AppIcon(Symbols.forward_30_rounded),
          ),
        ],
      ),
      if (volume != null) ...[
        const SizedBox(height: 16),
        Row(
          children: [
            AppIcon(Symbols.volume_up_rounded, semanticLabel: t.cast.volume),
            Expanded(
              child: Slider(
                value: volume.clamp(0.0, 1.0),
                onChanged: enabled ? (value) => setState(() => _volumeTo = value) : null,
                onChangeEnd: (value) => unawaited(
                  _cast.setVolume(value).whenComplete(() {
                    if (mounted) setState(() => _volumeTo = null);
                  }),
                ),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: 24),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        alignment: .center,
        children: [
          FilledButton(onPressed: () => unawaited(_continueHere()), child: Text(t.cast.playHere)),
          OutlinedButton(onPressed: () => unawaited(_cast.stop()), child: Text(t.cast.stop)),
        ],
      ),
    ];
  }
}
