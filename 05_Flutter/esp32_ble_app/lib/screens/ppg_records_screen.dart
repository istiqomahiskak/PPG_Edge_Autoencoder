import 'dart:io';

import 'package:flutter/cupertino.dart';

import '../services/ppg_recording_catalog.dart';
import 'ppg_playback_screen.dart';
import 'paired_playback_screen.dart';
import 'ppg_arrhythmia_screen.dart';

class PPGRecordsScreen extends StatefulWidget {
  const PPGRecordsScreen({super.key});

  @override
  State<PPGRecordsScreen> createState() => _PPGRecordsScreenState();
}

class _PPGRecordsScreenState extends State<PPGRecordsScreen> {
  final PPGRecordingCatalog _catalog = PPGRecordingCatalog();

  bool _isDeleting = false;

  late Future<List<PPGRecordingSummary>> _recordingsFuture;

  static const _background = Color(0xFF0B192C);

  static const _surface = Color(0xFF142B48);

  static const _foreground = Color(0xFFF1F5FF);

  static const _muted = Color(0xFFB0C4DE);

  static const _accent = Color(0xFF60A5FA);

  static const _border = Color(0xFF29415F);

  @override
  void initState() {
    super.initState();

    _recordingsFuture = _catalog.listRecordings();
  }

  void _refresh() {
    setState(() {
      _recordingsFuture = _catalog.listRecordings();
    });
  }

  Future<void> _openRecording(PPGRecordingSummary recording) async {
    if (_isDeleting || !mounted) return;
    debugPrint(
      '[RECORDING SELECTED] '
      '${recording.sessionId}',
    );

    final availability = _ecgAvailability(recording);
    debugPrint('[RECORDING PLAYBACK] ${recording.sessionId} | $availability');

    await Navigator.of(context).push<void>(
      CupertinoPageRoute<void>(
        builder: (_) => PairedPlaybackScreen(
          directoryPath: recording.directoryPath,
          recording: recording,
          legacyBuilder: (_) => PPGPlaybackScreen(recording: recording),
        ),
      ),
    );
    if (mounted) _refresh();
  }

  Future<void> _deleteRecording(PPGRecordingSummary recording) async {
    if (_isDeleting || !mounted) return;

    setState(() {
      _isDeleting = true;
    });

    try {
      final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('Delete Recording?'),
          content: Text(
            'Recording from '
            '${_formatDate(recording.startedAt)} '
            'will be permanently deleted.',
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () {
                Navigator.of(dialogContext).pop(false);
              },
              child: const Text('Cancel'),
            ),

            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.of(dialogContext).pop(true);
              },
              child: const Text('Delete'),
            ),
          ],
        ),
      );

      if (!mounted || confirmed != true) {
        return;
      }

      // Delete selected recording.
      await _catalog.deleteRecording(recording);

      if (!mounted) return;

      // Reload recording list.
      _refresh();
    } catch (error) {
      debugPrint('[RECORDING DELETE ERROR] $error');

      if (!mounted) return;

      _refresh();

      await showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('Delete Failed'),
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
          _isDeleting = false;
        });
      }
    }
  }

  // =====================================
  // DATE FORMATTER
  // =====================================

  String _formatDate(DateTime value) {
    final date = value.toLocal();

    String pad(int value) => value.toString().padLeft(2, '0');

    return '${date.year}-'
        '${pad(date.month)}-'
        '${pad(date.day)} '
        '${pad(date.hour)}:'
        '${pad(date.minute)}:'
        '${pad(date.second)}';
  }

  // Check file presence only. The playback reader validates contents.
  String _ecgAvailability(PPGRecordingSummary recording) {
    final directory = recording.directoryPath;
    final hasCsv = File('$directory/ppg_ecg.csv').existsSync();
    final hasMetadata = File('$directory/ecg_metadata.json').existsSync();

    if (hasCsv && hasMetadata) return 'PPG + ECG files';
    if (hasCsv || hasMetadata) return 'ECG files incomplete';
    return 'PPG only';
  }

  // =====================================
  // RECORDING LIST ITEM
  // =====================================

  Widget _buildRecordingCard(PPGRecordingSummary recording, int number) {
    final source = recording.dataSource == 'simulation'
        ? 'Simulation'
        : 'Real Sensor';

    final availability = _ecgAvailability(recording);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _surface,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          Row(
            children: [
              const Icon(CupertinoIcons.waveform, color: _accent, size: 26),

              const SizedBox(width: 10),

              Expanded(
                child: Text(
                  'Record $number',
                  style: const TextStyle(
                    color: _foreground,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),

              Text(
                '${recording.durationSeconds.toStringAsFixed(1)} s',
                style: const TextStyle(
                  color: _accent,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(width: 8),

              const Icon(CupertinoIcons.chevron_right, color: _muted, size: 16),
            ],
          ),

          const SizedBox(height: 10),

          Text(
            _formatDate(recording.startedAt),
            style: const TextStyle(color: _foreground, fontSize: 14),
          ),

          const SizedBox(height: 8),

          Text(
            '$source · ${recording.sampleRate} Hz',
            style: const TextStyle(color: _muted, fontSize: 13),
          ),

          const SizedBox(height: 4),

          Text(
            availability,
            style: TextStyle(
              color: availability == 'PPG + ECG files'
                  ? const Color(0xFF34D399)
                  : availability == 'ECG files incomplete'
                  ? const Color(0xFFFBBF24)
                  : _muted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            'Valid samples: ${recording.validSamples}',
            style: const TextStyle(color: _muted, fontSize: 13),
          ),

          const SizedBox(height: 4),

          Text(
            'Missing samples: ${recording.missingSamples}',
            style: TextStyle(
              color: recording.missingSamples == 0
                  ? const Color(0xFF34D399)
                  : const Color(0xFFFBBF24),
              fontSize: 13,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            'Completeness: '
            '${recording.completenessPercent.toStringAsFixed(1)}%',
            style: const TextStyle(color: _muted, fontSize: 13),
          ),

          const SizedBox(height: 10),

          Text(
            recording.sessionId,
            style: const TextStyle(color: _muted, fontSize: 10),
          ),

          // =====================================
          // DELETE RECORDING BUTTON
          // =====================================
          const SizedBox(height: 10),

          Container(height: 1, color: _border),

          Align(
            alignment: Alignment.centerLeft,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onPressed: _isDeleting
                  ? null
                  : () {
                      Navigator.of(context).push<void>(
                        CupertinoPageRoute<void>(
                          builder: (_) => PPGArrhythmiaScreen(
                            directoryPath: recording.directoryPath,
                          ),
                        ),
                      );
                    },
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.waveform),
                  SizedBox(width: 8),
                  Text('Analyze Arrhythmia'),
                ],
              ),
            ),
          ),

          Align(
            alignment: Alignment.centerRight,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onPressed: _isDeleting ? null : () => _deleteRecording(recording),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    CupertinoIcons.trash,
                    color: Color(0xFFF87171),
                    size: 17,
                  ),

                  SizedBox(width: 6),

                  Text(
                    'Delete',
                    style: TextStyle(color: Color(0xFFF87171), fontSize: 14),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =====================================
  // SCREEN UI
  // =====================================

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: _background,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: _surface,
        middle: const Text(
          'Saved Recordings',
          style: TextStyle(color: _foreground),
        ),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _refresh,
          child: const Icon(CupertinoIcons.refresh, color: _accent),
        ),
      ),
      child: SafeArea(
        child: FutureBuilder<List<PPGRecordingSummary>>(
          future: _recordingsFuture,
          builder: (context, snapshot) {
            // Loading state
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CupertinoActivityIndicator(radius: 15),
              );
            }

            // Error state
            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Unable to load recordings',
                        style: TextStyle(color: _foreground, fontSize: 16),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${snapshot.error}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                      CupertinoButton(
                        onPressed: _refresh,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              );
            }

            final recordings = snapshot.data ?? <PPGRecordingSummary>[];

            // Empty state
            if (recordings.isEmpty) {
              return const Center(
                child: Text(
                  'No saved recordings yet.',
                  style: TextStyle(color: _muted, fontSize: 15),
                ),
              );
            }

            // Recording list
            return ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: recordings.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      '${recordings.length} saved recordings',
                      style: const TextStyle(color: _muted, fontSize: 14),
                    ),
                  );
                }

                final recording = recordings[index - 1];

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openRecording(recording),
                  child: _buildRecordingCard(
                    recording,
                    recordings.length - index + 1,
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
