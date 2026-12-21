import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';

import '../services/ppg_recording_catalog.dart';
import '../services/ppg_storage_reader.dart';
import '../widgets/recorded_ppg_plot.dart';
import '../services/ppg_export_service.dart';

class PPGPlaybackScreen extends StatefulWidget {
  const PPGPlaybackScreen({super.key, required this.recording});

  final PPGRecordingSummary recording;

  @override
  State<PPGPlaybackScreen> createState() => _PPGPlaybackScreenState();
}

class _PPGPlaybackScreenState extends State<PPGPlaybackScreen> {
  final PPGStorageReader _reader = PPGStorageReader();

  final PPGExportService _exportService = PPGExportService();

  bool _isExporting = false;

  PPGLoadedRecording? _loaded;

  Float32List _samples = Float32List(0);

  Int64List _sampleIndices = Int64List(0);

  bool _isLoading = true;
  bool _isPlaying = false;

  String? _error;

  Timer? _playbackTimer;

  final Stopwatch _playbackClock = Stopwatch();

  double _playbackOrigin = 0.0;
  double _positionSeconds = 0.0;

  static const double _displayWindow = 5.0;

  static const _background = Color(0xFF0B192C);

  static const _surface = Color(0xFF142B48);

  static const _foreground = Color(0xFFF1F5FF);

  static const _muted = Color(0xFFB0C4DE);

  static const _accent = Color(0xFF60A5FA);

  static const _actionBlue = Color(0xFF2563EB);

  double get _duration => _loaded?.durationSeconds ?? 0.0;

  double get _visibleSeconds => math.min(_displayWindow, _duration);

  double get _maxPosition => math.max(0.0, _duration - _visibleSeconds);

  @override
  void initState() {
    super.initState();

    unawaited(_loadRecording());
  }

  // =====================================
  // LOAD ACTUAL RECORDING
  // =====================================

  Future<void> _loadRecording() async {
    try {
      final loaded = await _reader.loadRecording(
        directoryPath: widget.recording.directoryPath,
      );

      if (!mounted) return;

      if (loaded.sessionId != widget.recording.sessionId) {
        throw StateError('Recording session ID mismatch');
      }

      setState(() {
        _loaded = loaded;

        // Cache arrays once, not on every frame.
        _samples = loaded.samples;
        _sampleIndices = loaded.sampleIndices;

        _positionSeconds = 0.0;
        _isLoading = false;
        _error = null;
      });

      debugPrint(
        '[PLAYBACK LOADED] '
        'Session: ${loaded.sessionId} | '
        'Samples: ${loaded.validSamples} | '
        'Duration: ${loaded.durationSeconds} s',
      );
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _error = error.toString();
        _isLoading = false;
      });

      debugPrint('[PLAYBACK LOAD ERROR] $error');
    }
  }

  // =====================================
  // PLAYBACK CONTROL
  // =====================================

  void _startPlayback() {
    if (_loaded == null || _isPlaying || _maxPosition <= 0) {
      return;
    }

    if (_positionSeconds >= _maxPosition) {
      _positionSeconds = 0.0;
    }

    _playbackOrigin = _positionSeconds;

    _playbackClock
      ..reset()
      ..start();

    setState(() {
      _isPlaying = true;
    });

    _playbackTimer = Timer.periodic(const Duration(milliseconds: 40), (_) {
      if (!mounted) return;

      final elapsedSeconds =
          _playbackClock.elapsedMicroseconds / Duration.microsecondsPerSecond;

      final nextPosition = _playbackOrigin + elapsedSeconds;

      if (nextPosition >= _maxPosition) {
        _playbackTimer?.cancel();
        _playbackTimer = null;

        _playbackClock.stop();

        setState(() {
          _positionSeconds = _maxPosition;
          _isPlaying = false;
        });

        debugPrint('[PLAYBACK COMPLETED]');

        return;
      }

      setState(() {
        _positionSeconds = nextPosition;
      });
    });

    debugPrint('[PLAYBACK STARTED]');
  }

  void _pausePlayback() {
    _playbackTimer?.cancel();
    _playbackTimer = null;

    _playbackClock.stop();

    if (!mounted) return;

    setState(() {
      _isPlaying = false;
    });

    debugPrint('[PLAYBACK PAUSED]');
  }

  void _seek(double position) {
    if (_isPlaying) {
      _pausePlayback();
    }

    setState(() {
      _positionSeconds = position.clamp(0.0, _maxPosition).toDouble();
    });
  }

  void _togglePlayback() {
    if (_isPlaying) {
      _pausePlayback();
    } else {
      _startPlayback();
    }
  }

  Future<void> _exportRecording(BuildContext buttonContext) async {
    if (_isExporting || _loaded == null) {
      return;
    }

    // Pause playback before opening share sheet.
    if (_isPlaying) {
      _pausePlayback();
    }

    final renderObject = buttonContext.findRenderObject();

    final shareOrigin = renderObject is RenderBox
        ? renderObject.localToGlobal(Offset.zero) & renderObject.size
        : null;

    setState(() {
      _isExporting = true;
    });

    try {
      await _exportService.exportRecording(
        recording: widget.recording,
        sharePositionOrigin: shareOrigin,
      );
    } catch (error) {
      debugPrint('[PPG EXPORT ERROR] $error');

      if (!mounted) return;

      await showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('Export Failed'),
          content: Text('$error'),
          actions: [
            CupertinoDialogAction(
              onPressed: () {
                Navigator.of(dialogContext).pop();
              },
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isExporting = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _playbackTimer?.cancel();
    _playbackClock.stop();

    super.dispose();
  }

  // =====================================
  // SUMMARY CARD
  // =====================================

  Widget _metric(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _surface,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: _muted, fontSize: 12)),

            const SizedBox(height: 6),

            Text(
              value,
              style: const TextStyle(
                color: _foreground,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // =====================================
  // SCREEN BODY
  // =====================================

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CupertinoActivityIndicator(radius: 16));
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                CupertinoIcons.exclamationmark_triangle,
                color: Color(0xFFFBBF24),
                size: 32,
              ),

              const SizedBox(height: 16),

              const Text(
                'Unable to open recording',
                style: TextStyle(color: _foreground, fontSize: 18),
              ),

              const SizedBox(height: 8),

              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _muted, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    final loaded = _loaded!;

    final source = loaded.dataSource == 'simulation'
        ? 'Simulation'
        : 'Real Sensor';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Recorded PPG',
          style: TextStyle(
            color: _foreground,
            fontSize: 28,
            fontWeight: FontWeight.w700,
          ),
        ),

        const SizedBox(height: 6),

        Text(
          '$source · ${loaded.sampleRate} Hz',
          style: const TextStyle(color: _muted, fontSize: 14),
        ),

        const SizedBox(height: 16),

        Row(
          children: [
            _metric('Duration', '${_duration.toStringAsFixed(1)} s'),

            const SizedBox(width: 10),

            _metric('Valid samples', '${loaded.validSamples}'),
          ],
        ),

        const SizedBox(height: 10),

        Row(
          children: [
            _metric('Missing samples', '${loaded.missingSamples}'),

            const SizedBox(width: 10),

            _metric(
              'Completeness',
              '${loaded.completenessPercent.toStringAsFixed(1)}%',
            ),
          ],
        ),

        const SizedBox(height: 16),

        // =====================================
        // PPG GRAPH
        // =====================================
        RecordedPPGPlot(
          samples: _samples,
          sampleIndices: _sampleIndices,
          sampleRate: loaded.sampleRate,
          startSeconds: _positionSeconds,
          durationSeconds: _visibleSeconds,
        ),

        const SizedBox(height: 18),

        // =====================================
        // SEEK CONTROL
        // =====================================
        if (_maxPosition > 0)
          CupertinoSlider(
            value: _positionSeconds,
            min: 0.0,
            max: _maxPosition,
            activeColor: _accent,
            onChanged: _seek,
          ),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Start: '
              '${_positionSeconds.toStringAsFixed(1)} s',
              style: const TextStyle(color: _muted, fontSize: 12),
            ),

            Text(
              'End: '
              '${(_positionSeconds + _visibleSeconds).toStringAsFixed(1)} s',
              style: const TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),

        const SizedBox(height: 16),

        // =====================================
        // PLAYBACK BUTTONS
        // =====================================
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CupertinoButton(
              onPressed: _maxPosition > 0 ? () => _seek(0.0) : null,
              child: const Icon(
                CupertinoIcons.backward_end_fill,
                color: _accent,
              ),
            ),

            const SizedBox(width: 10),

            CupertinoButton(
              color: _actionBlue,
              onPressed: _maxPosition > 0 ? _togglePlayback : null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _isPlaying
                        ? CupertinoIcons.pause_fill
                        : CupertinoIcons.play_fill,
                    color: _foreground,
                  ),

                  const SizedBox(width: 8),

                  Text(
                    _isPlaying ? 'Pause' : 'Play',
                    style: const TextStyle(color: _foreground),
                  ),
                ],
              ),
            ),

            const SizedBox(width: 10),

            CupertinoButton(
              onPressed: _maxPosition > 0 ? () => _seek(_maxPosition) : null,
              child: const Icon(
                CupertinoIcons.forward_end_fill,
                color: _accent,
              ),
            ),
          ],
        ),

        if (_maxPosition <= 0)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Entire recording is displayed.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ),

        const SizedBox(height: 20),

        const SizedBox(height: 16),

        Builder(
          builder: (buttonContext) {
            return CupertinoButton(
              color: _actionBlue,

              onPressed: _isExporting
                  ? null
                  : () => _exportRecording(buttonContext),

              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_isExporting)
                    const CupertinoActivityIndicator(color: _foreground)
                  else
                    const Icon(CupertinoIcons.share, color: _foreground),

                  const SizedBox(width: 10),

                  Text(
                    _isExporting ? 'Exporting...' : 'Export Recording',
                    style: const TextStyle(
                      color: _foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            );
          },
        ),

        const SizedBox(height: 8),

        const Text(
          'CSV + JSON metadata',
          textAlign: TextAlign.center,
          style: TextStyle(color: _muted, fontSize: 12),
        ),

        const SizedBox(height: 20),

        Text(
          loaded.sessionId,
          textAlign: TextAlign.center,
          style: const TextStyle(color: _muted, fontSize: 11),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: _background,
      navigationBar: const CupertinoNavigationBar(
        backgroundColor: _surface,
        middle: Text('Recording Detail', style: TextStyle(color: _foreground)),
      ),
      child: SafeArea(child: _buildBody()),
    );
  }
}
