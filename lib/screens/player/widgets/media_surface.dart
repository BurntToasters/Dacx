import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../playback/player_controller.dart';
import '../../../services/player_shortcuts_service.dart';
import '../../../services/settings_service.dart';
import '../../../widgets/osd_overlay.dart';
import 'audio_now_playing_view.dart';
import 'mini_audio_surface.dart';
import 'player_empty_state.dart';
import 'video_surface.dart';

const _contentSwitchDuration = Duration(milliseconds: 240);

class MediaSurface extends StatelessWidget {
  const MediaSurface({
    super.key,
    required this.player,
    required this.settings,
    required this.hasMedia,
    required this.videoController,
    required this.mediaDisplayTitle,
    required this.mediaDisplayArtist,
    required this.mediaDisplayAlbum,
    required this.recentFiles,
    required this.onOpenRecent,
    required this.compactMode,
    required this.isFullscreen,
    required this.fullscreenChromeVisible,
    required this.onTap,
    required this.onDoubleTap,
    required this.onHover,
    required this.onScrollVolume,
    required this.onDismissEmptyStateTip,
    required this.onOpenFile,
    required this.onOpenFolder,
    required this.onOpenPlaylist,
    required this.onOpenUrl,
    required this.onReopenLast,
  });

  final PlayerController player;
  final SettingsService settings;
  final bool hasMedia;
  final VideoController? videoController;
  final String? mediaDisplayTitle;
  final String? mediaDisplayArtist;
  final String? mediaDisplayAlbum;
  final List<String> recentFiles;
  final ValueChanged<String> onOpenRecent;
  final bool compactMode;
  final bool isFullscreen;
  final bool fullscreenChromeVisible;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onHover;
  final void Function(double scrollDeltaY, Duration timeStamp) onScrollVolume;
  final VoidCallback onDismissEmptyStateTip;
  final VoidCallback onOpenFile;
  final VoidCallback onOpenFolder;
  final VoidCallback onOpenPlaylist;
  final VoidCallback onOpenUrl;
  final VoidCallback onReopenLast;

  Widget _buildContent() {
    if (!hasMedia) {
      return KeyedSubtree(
        key: const ValueKey('media-drop-zone'),
        child: PlayerEmptyState(
          tipDismissed: settings.emptyStateTipDismissed,
          onDismissTip: onDismissEmptyStateTip,
          onOpenFile: onOpenFile,
          onOpenFolder: onOpenFolder,
          onOpenPlaylist: onOpenPlaylist,
          onOpenUrl: onOpenUrl,
          onReopenLast: onReopenLast,
          recentFiles: recentFiles,
          onOpenRecent: onOpenRecent,
          reopenLastShortcut: PlayerShortcutsService.displayHint(
            settings,
            PlayerShortcutAction.reopenLast,
          ),
        ),
      );
    }

    if (player.isAudioFile) {
      final showAlbumArt = player.hasAlbumArtTrack;
      if (compactMode) {
        return KeyedSubtree(
          key: ValueKey(
            showAlbumArt ? 'media-mini-audio-with-art' : 'media-mini-audio',
          ),
          child: MiniAudioSurface(
            showAlbumArt: showAlbumArt,
            videoController: videoController,
          ),
        );
      }
      return KeyedSubtree(
        key: ValueKey(showAlbumArt ? 'media-audio-with-art' : 'media-audio'),
        child: AudioNowPlayingView(
          showAlbumArt: showAlbumArt,
          source: player.currentSource,
          mediaDisplayTitle: mediaDisplayTitle,
          mediaDisplayArtist: mediaDisplayArtist,
          album: mediaDisplayAlbum,
          videoController: videoController,
        ),
      );
    }

    return Container(
      key: const ValueKey('media-video'),
      color: Colors.black,
      child: VideoSurface(controller: videoController),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: hasMedia ? onTap : null,
      onDoubleTap: hasMedia ? onDoubleTap : null,
      child: MouseRegion(
        cursor: !isFullscreen || fullscreenChromeVisible
            ? MouseCursor.defer
            : SystemMouseCursors.none,
        onHover: (_) => onHover(),
        child: Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              onScrollVolume(event.scrollDelta.dy, event.timeStamp);
            }
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: _contentSwitchDuration,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) {
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        ...previousChildren,
                        ...(currentChild == null
                            ? const <Widget>[]
                            : <Widget>[currentChild]),
                      ],
                    );
                  },
                  transitionBuilder: (child, animation) {
                    final fade = CurvedAnimation(
                      parent: animation,
                      curve: Curves.easeOutCubic,
                    );
                    final scale = Tween<double>(
                      begin: 0.985,
                      end: 1.0,
                    ).animate(fade);
                    return FadeTransition(
                      opacity: fade,
                      child: ScaleTransition(scale: scale, child: child),
                    );
                  },
                  child: _buildContent(),
                ),
              ),
              if (hasMedia && settings.osdEnabled)
                Positioned.fill(
                  child: OsdOverlay(
                    title: compactMode ? '' : player.osdTitle(),
                    position: player.position,
                    duration: player.duration,
                    visible: player.osdVisible,
                    transientMessage: PlayerController.stripOsdTimestamp(
                      player.osdTransientMessage,
                    ),
                    transientToken: player.osdTransientMessage,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
