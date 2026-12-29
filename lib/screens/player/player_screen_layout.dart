part of '../player_screen.dart';

extension _PlayerScreenLayout on _PlayerScreenState {
  Widget _buildDropTarget({required Widget child}) {
    return DropTarget(
      onDragEntered: (_) => _onDragEntered(),
      onDragExited: (_) => _onDragExited(),
      onDragDone: _onDragDone,
      child: child,
    );
  }

  Widget _buildMediaStack() {
    return Stack(
      key: _mediaStackKey,
      fit: StackFit.expand,
      children: [
        _buildMediaSurface(),
        BufferingIndicator(buffering: _player.isBuffering),
        PlayerDragOverlay(visible: _isDragging),
        Positioned(
          left: 0,
          top: 0,
          width: 0,
          height: 0,
          child: RouteCurrentProbe(onChanged: _window.onChromeHoldsChanged),
        ),
      ],
    );
  }

  Widget _buildWindowedBody() {
    return Column(
      children: [
        CustomTitleBar(title: _windowTitle()),
        Expanded(
          child: _buildDropTarget(
            child: Column(
              children: [
                Expanded(child: _buildMediaStack()),
                _buildBottomDock(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactBody() {
    return _buildDropTarget(
      child: ListenableBuilder(
        listenable: Listenable.merge([_playlist, _settings]),
        builder: (context, _) {
          return MiniPlayerLayout(
            key: const ValueKey('mini-player-layout'),
            revealRequests: _miniRevealRequests,
            onHiddenWithFocus: _restoreFocusAfterHide,
            surface: _buildMediaStack(),
            title: _miniPlayerTitle(),
            artist: _player.isAudioFile ? _media.displayArtist : null,
            hasMedia: _currentFile != null,
            isPlaying: _player.isPlaying,
            position: _player.position,
            livePosition: _player.seekBarPosition,
            duration: _player.duration,
            canGoPrevious: PlaylistAdvancePolicy.canGoPrevious(
              queueLength: _playlist.length,
              loopMode: _settings.loopMode,
              hasPreviousInOrder: _playlist.hasPrevious,
            ),
            canGoNext: PlaylistAdvancePolicy.canGoNext(
              queueLength: _playlist.length,
              loopMode: _settings.loopMode,
              hasNextInOrder: _playlist.hasNext,
            ),
            onExit: () => unawaited(_window.toggleCompactMode()),
            onPlayPause: _transport.onControlPlayPause,
            onPrevious: () => unawaited(_sourceLoad.advancePlaylist(-1)),
            onNext: () => unawaited(_sourceLoad.advancePlaylist(1)),
            onSeekStart: _transport.onSeekStart,
            onSeekChange: _transport.onSeekChange,
            onSeekEnd: _transport.onSeekEnd,
            onSeekCancel: _transport.onSeekCancel,
            onDragWindow: _window.startWindowDrag,
          );
        },
      ),
    );
  }

  Widget _buildFullscreenBody() {
    final chromeVisible = _window.fullscreenChromeVisible;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerHover: (_) => _window.revealFullscreenChrome(),
      onPointerMove: (_) => _window.revealFullscreenChrome(),
      onPointerDown: (_) => _window.revealFullscreenChrome(),
      child: _buildDropTarget(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: _buildMediaStack()),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FullscreenChromeOverlay(
                key: const ValueKey('fullscreen-title-overlay'),
                edge: FullscreenChromeEdge.top,
                visible: chromeVisible,
                onPointerOverChanged: _window.setPointerOverChrome,
                onPointerDown: _window.pointerDownInChrome,
                onPointerUp: _window.pointerUpInChrome,
                onHiddenWithFocus: _restoreFocusAfterHide,
                child: CustomTitleBar(
                  title: _windowTitle(),
                  onLeaveFullscreen: _window.exitFullscreen,
                ),
              ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: FullscreenChromeOverlay(
                key: const ValueKey('fullscreen-dock-overlay'),
                edge: FullscreenChromeEdge.bottom,
                visible: chromeVisible,
                onPointerOverChanged: _window.setPointerOverChrome,
                onPointerDown: _window.pointerDownInChrome,
                onPointerUp: _window.pointerUpInChrome,
                onHiddenWithFocus: _restoreFocusAfterHide,
                child: _buildBottomDock(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomDock() {
    return PlayerBottomDock(
      sleepTimer: _sleepTimer,
      advancedPlayback: _advancedPlayback,
      player: _player,
      settings: _settings,
      seekPreviewService: _seekPreviewService,
      hasMedia: _currentFile != null,
      playlist: _playlist,
      onSeekStart: _transport.onSeekStart,
      onSeekChange: _transport.onSeekChange,
      onSeekEnd: _transport.onSeekEnd,
      onSeekCancel: _transport.onSeekCancel,
      onPlayPause: _transport.onControlPlayPause,
      onStop: () async {
        _log('control_stop_pressed', category: DebugLogCategory.ui);
        await _sourceLoad.stopPlaybackAndResetUi();
      },
      onOpenFile: _open.openFile,
      onOpenFolder: () => unawaited(_open.openFolder()),
      onOpenUrl: () => unawaited(_open.openUrl()),
      onReopenLast: () {
        _log('control_reopen_last_pressed', category: DebugLogCategory.ui);
        unawaited(_open.reopenLastFile());
      },
      onVolumeChanged: (vol) async {
        _log(
          'control_volume_changed',
          category: DebugLogCategory.ui,
          detailsBuilder: () => {'volume': vol.toStringAsFixed(2)},
        );
        try {
          await _playerService.setVolume(vol);
          _settings.volume = vol;
        } catch (e) {
          _log(
            'control_volume_apply_failed',
            category: DebugLogCategory.ui,
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        }
      },
      onLoopModeChanged: (mode) {
        _log(
          'control_loop_mode_changed',
          category: DebugLogCategory.ui,
          detailsBuilder: () => {'loop_mode': mode.name},
        );
        _settings.loopMode = mode;
      },
      onRecentFileSelected: _open.loadRecentFile,
      onClearRecentFiles: _open.clearRecentFiles,
      onSettingsPressed: _openSettings,
      onMoreActions: (anchor) =>
          unawaited(_moreMenu.showMoreMenu(context, anchor: anchor)),
      onPrevious: () => unawaited(_sourceLoad.advancePlaylist(-1)),
      onNext: () => unawaited(_sourceLoad.advancePlaylist(1)),
      onToggleQueue: () => _scaffoldKey.currentState?.openEndDrawer(),
      onToggleMute: _transport.toggleMute,
      onCycleSpeed: _transport.cyclePlaybackSpeed,
    );
  }

  /// Loads [source] and reports whether it is now the loaded source.
  Future<bool> _activateQueueItem(PlayableSource source) async {
    final before = _player.currentSource;
    await _sourceLoad.loadSource(
      source,
      syncPlaylist: false,
      origin: SourceOrigin.queue,
    );
    final after = _player.currentSource;
    if (after == source) return true;
    // A refused or failed open clears the source or leaves it unchanged.
    return after != null && after != before;
  }

  Widget _buildPlayQueueDrawer() {
    return PlayQueueDrawer(
      playlist: _playlist,
      hasCurrentFile: () => _currentFile != null,
      onShowMediaInfo: () => unawaited(_mediaInfo.show(context)),
      onSetShuffle: _transport.setShuffle,
      onClearQueue: () => unawaited(_open.clearQueueWithConfirmation()),
      onActivateItem: _activateQueueItem,
      onRemoveItem: (index) => unawaited(_open.removeQueueItem(index)),
      onAddFiles: _open.pickFilesToEnqueue,
      onAddFolder: (playNow) => unawaited(_open.openFolder(playNow: playNow)),
      onOpenPlaylist: (playNow) =>
          unawaited(_open.openPlaylistPicker(playNow: playNow)),
      onSavePlaylist: () => unawaited(_open.exportPlaylistQueue()),
      onRemoveMissing: () => unawaited(_open.removeMissingQueueItems()),
    );
  }
}
