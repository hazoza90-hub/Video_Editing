import 'package:ai_video_editing/features/media_cutter/data/services/ffmpeg_media_cutter_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Exact audio PTS subtraction in video remove commands', () {
    test('buildRemoveCommand subtracts segment start via PTS-start/TB + aresample', () {
      final cmd = FfmpegMediaCutterService.buildRemoveCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/out.mp4',
        removeStartSeconds: 2.5,
        removeEndSeconds: 6.0,
        totalDurationSeconds: 12.0,
        mediaType: CutterMediaType.video,
        hasAudio: true,
      );

      expect(
        cmd,
        contains(
          '[0:a]atrim=start=0.000:end=2.500,asetpts=PTS-0.000/TB,aresample=async=1:first_pts=0[a0];',
        ),
      );
      expect(
        cmd,
        contains(
          '[0:a]atrim=start=6.000:end=12.000,asetpts=PTS-6.000/TB,aresample=async=1:first_pts=0[a1];',
        ),
      );
    });

    test('buildMultiRemoveCommand subtracts each kept segment start for video+audio', () {
      final cmd = FfmpegMediaCutterService.buildMultiRemoveCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/out.mp4',
        ranges: const [
          RemoveRange(start: 3.0, end: 5.0),
          RemoveRange(start: 8.5, end: 10.0),
        ],
        totalDurationSeconds: 15.0,
        mediaType: CutterMediaType.video,
        hasAudio: true,
      );

      expect(
        cmd,
        contains(
          '[0:a]atrim=start=0.000:end=3.000,asetpts=PTS-0.000/TB,aresample=async=1:first_pts=0[a0];',
        ),
      );
      expect(
        cmd,
        contains(
          '[0:a]atrim=start=5.000:end=8.500,asetpts=PTS-5.000/TB,aresample=async=1:first_pts=0[a1];',
        ),
      );
      expect(
        cmd,
        contains(
          '[0:a]atrim=start=10.000:end=15.000,asetpts=PTS-10.000/TB,aresample=async=1:first_pts=0[a2];',
        ),
      );
    });

    test('buildRemovePreviewCommand and buildMultiRemovePreviewCommand use PTS-start/TB for video+audio', () {
      final singlePreview = FfmpegMediaCutterService.buildRemovePreviewCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/preview.mp4',
        removeStartSeconds: 10.0,
        removeEndSeconds: 14.0,
        totalDurationSeconds: 30.0,
        mediaType: CutterMediaType.video,
        hasAudio: true,
        windowSeconds: 4.0,
      );
      expect(
        singlePreview,
        contains(
          '[0:a]atrim=start=6.000:end=10.000,asetpts=PTS-6.000/TB,aresample=async=1:first_pts=0[a0];',
        ),
      );
      expect(
        singlePreview,
        contains(
          '[0:a]atrim=start=14.000:end=18.000,asetpts=PTS-14.000/TB,aresample=async=1:first_pts=0[a1];',
        ),
      );

      final multiPreview =
          FfmpegMediaCutterService.buildMultiRemovePreviewCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/preview_multi.mp4',
        ranges: const [RemoveRange(start: 10.0, end: 14.0)],
        totalDurationSeconds: 30.0,
        mediaType: CutterMediaType.video,
        hasAudio: true,
        windowSeconds: 4.0,
      );
      expect(
        multiPreview,
        contains(
          '[0:a]atrim=start=6.000:end=10.000,asetpts=PTS-6.000/TB,aresample=async=1:first_pts=0[a0];',
        ),
      );
      expect(
        multiPreview,
        contains(
          '[0:a]atrim=start=14.000:end=18.000,asetpts=PTS-14.000/TB,aresample=async=1:first_pts=0[a1];',
        ),
      );
    });

    test('audio-only remove commands keep PTS-STARTPTS', () {
      final audioCmd = FfmpegMediaCutterService.buildRemoveCommand(
        inputPath: 'C:/clips/src.mp3',
        outputPath: 'C:/clips/out.m4a',
        removeStartSeconds: 2.0,
        removeEndSeconds: 5.0,
        totalDurationSeconds: 10.0,
        mediaType: CutterMediaType.audio,
      );
      expect(audioCmd, contains('asetpts=PTS-STARTPTS[a0];'));
      expect(audioCmd, isNot(contains('aresample=')));
    });
  });

  group('Fast Copy A/V drift guard', () {
    test('isFastCopyAvSyncValid passes within 0.04s and rejects drift > 0.04s', () {
      expect(
        FfmpegMediaCutterService.isFastCopyAvSyncValid(
          videoDurationSeconds: 10.00,
          audioDurationSeconds: 10.03,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.02,
        ),
        isTrue,
      );

      expect(
        FfmpegMediaCutterService.isFastCopyAvSyncValid(
          videoDurationSeconds: 10.00,
          audioDurationSeconds: 10.06,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.0,
        ),
        isFalse,
      );

      expect(
        FfmpegMediaCutterService.isFastCopyAvSyncValid(
          videoDurationSeconds: 10.00,
          audioDurationSeconds: 10.01,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.07,
          checkStartTimes: true,
        ),
        isFalse,
      );

      expect(
        FfmpegMediaCutterService.isFastCopyAvSyncValid(
          videoDurationSeconds: 10.00,
          audioDurationSeconds: 10.01,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.07,
          checkStartTimes: false,
        ),
        isTrue,
      );

      expect(
        FfmpegMediaCutterService.isFastCopyAvSyncValid(
          videoDurationSeconds: 10.00,
          audioDurationSeconds: null,
        ),
        isFalse,
      );
    });
  });
}
