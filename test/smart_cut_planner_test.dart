import 'package:ai_video_editing/features/media_cutter/data/services/smart_cut_planner.dart';
import 'package:flutter_test/flutter_test.dart';

List<SmartCutPacket> _buildCfrPackets({
  required double durationSeconds,
  required double fps,
  required int gopSize,
  bool withClosedBFrames = false,
}) {
  final totalFrames = (durationSeconds * fps).round();
  final frameDur = 1.0 / fps;
  final displayPackets = <SmartCutPacket>[
    for (var i = 0; i < totalFrames; i++)
      SmartCutPacket(
        pts: i * frameDur,
        dts: i * frameDur,
        isKeyFrame: i % gopSize == 0,
      ),
  ];
  if (!withClosedBFrames) return displayPackets;

  // Emulate closed-GOP decode order (I P B B within each GOP, never crossing
  // a keyframe boundary).
  final decodePackets = <SmartCutPacket>[];
  var dtsIndex = -1;
  for (var gopStart = 0; gopStart < totalFrames; gopStart += gopSize) {
    final gopEnd = (gopStart + gopSize).clamp(0, totalFrames);
    final key = displayPackets[gopStart];
    decodePackets.add(
      SmartCutPacket(
        pts: key.pts,
        dts: dtsIndex * frameDur,
        isKeyFrame: true,
      ),
    );
    dtsIndex++;

    var cursor = gopStart + 1;
    while (cursor < gopEnd) {
      final pIndex = (cursor + 2).clamp(cursor, gopEnd - 1);
      if (pIndex > cursor) {
        decodePackets.add(
          SmartCutPacket(pts: displayPackets[pIndex].pts, dts: dtsIndex * frameDur),
        );
        dtsIndex++;
      }
      for (var b = cursor; b < pIndex; b++) {
        decodePackets.add(
          SmartCutPacket(pts: displayPackets[b].pts, dts: dtsIndex * frameDur),
        );
        dtsIndex++;
      }
      if (pIndex == cursor) {
        decodePackets.add(
          SmartCutPacket(
            pts: displayPackets[cursor].pts,
            dts: dtsIndex * frameDur,
          ),
        );
        dtsIndex++;
      }
      cursor = pIndex + 1;
    }
  }
  return decodePackets;
}

SmartCutVideoParams _validParams({
  String codecName = 'h264',
  String? profile = 'High',
  String? level = '41',
  String? pixFmt = 'yuv420p',
  int width = 1920,
  int height = 1080,
  double fps = 30.0,
  String? timeBase = '1/90000',
  int hasBFrames = 2,
  String? colorSpace = 'bt709',
  String? colorPrimaries = 'bt709',
  String? colorTransfer = 'bt709',
  String? colorRange = 'tv',
  bool isVfr = false,
  int rotation = 0,
  double startTimeSeconds = 0.0,
  int? refs,
  double audioStartTimeSeconds = 0.0,
  int? reorderFrames,
}) {
  return SmartCutVideoParams(
    codecName: codecName,
    profile: profile,
    level: level,
    pixFmt: pixFmt,
    width: width,
    height: height,
    fps: fps,
    timeBase: timeBase,
    hasBFrames: hasBFrames,
    colorSpace: colorSpace,
    colorPrimaries: colorPrimaries,
    colorTransfer: colorTransfer,
    colorRange: colorRange,
    isVfr: isVfr,
    rotation: rotation,
    startTimeSeconds: startTimeSeconds,
    refs: refs,
    audioStartTimeSeconds: audioStartTimeSeconds,
    reorderFrames: reorderFrames,
  );
}

void main() {
  group('SmartCutPlanner.planSegment', () {
    test('exact keyframe boundaries yield pure copy plan', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60, // keyframes at 0, 2, 4, 6, 8s
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.0,
        6.0,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.isPureCopy, isTrue);
      expect(plan.parts, hasLength(1));
      final copy = plan.parts.single;
      expect(copy.kind, SmartCutPartKind.copy);
      expect(copy.start, closeTo(2.0, 1e-6));
      expect(copy.end, closeTo(6.0, 1e-6));
      expect(copy.frameCount, 120);
      expect(copy.keyDts, isNotNull);
      expect(copy.endDts, isNotNull);
    });

    test('mid-GOP start and end split into head reencode + copy + tail reencode', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.5,
        6.5,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.hasCopyParts, isTrue);
      expect(plan.isPureCopy, isFalse);
      expect(plan.parts, hasLength(3));

      expect(plan.parts[0].kind, SmartCutPartKind.reencode);
      expect(plan.parts[0].start, closeTo(2.5, 1e-6));
      expect(plan.parts[0].end, closeTo(4.0, 1e-6));
      expect(plan.parts[0].frameCount, 45);

      expect(plan.parts[1].kind, SmartCutPartKind.copy);
      expect(plan.parts[1].start, closeTo(4.0, 1e-6));
      expect(plan.parts[1].end, closeTo(6.0, 1e-6));
      expect(plan.parts[1].frameCount, 60);
      expect(plan.parts[1].keyDts, closeTo(4.0, 1e-6));
      expect(plan.parts[1].endDts, closeTo(6.0, 1e-6));

      expect(plan.parts[2].kind, SmartCutPartKind.reencode);
      expect(plan.parts[2].start, closeTo(6.0, 1e-6));
      expect(plan.parts[2].end, closeTo(6.5, 1e-6));
      expect(plan.parts[2].frameCount, 15);
    });

    test('short segment without internal keyframe plans a single reencode part', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.2,
        3.5,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.hasCopyParts, isFalse);
      expect(plan.parts, hasLength(1));
      expect(plan.parts.single.kind, SmartCutPartKind.reencode);
      expect(plan.parts.single.frameCount, 39);
      expect(plan.expectedDuration, closeTo(1.3, 1e-4));
    });

    test('single internal keyframe ending mid-GOP reencodes cleanly', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.5,
        5.5,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.hasCopyParts, isFalse);
      expect(plan.parts, hasLength(1));
      expect(plan.parts.single.kind, SmartCutPartKind.reencode);
      expect(plan.parts.single.frameCount, 90);
    });

    test('segment extending to EOF copies through end without tail reencode', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.5,
        10.0,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.parts, hasLength(2));

      expect(plan.parts[0].kind, SmartCutPartKind.reencode);
      expect(plan.parts[0].start, closeTo(2.5, 1e-6));
      expect(plan.parts[0].end, closeTo(4.0, 1e-6));
      expect(plan.parts[0].frameCount, 45);

      expect(plan.parts[1].kind, SmartCutPartKind.copy);
      expect(plan.parts[1].start, closeTo(4.0, 1e-6));
      expect(plan.parts[1].end, closeTo(10.0, 1e-6));
      expect(plan.parts[1].frameCount, 180);
      expect(plan.parts[1].endDts, isNull);
    });

    test('full duration from 0 to EOF starting on keyframe is pure copy', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
      );

      final plan = SmartCutPlanner.planSegment(
        packets,
        0.0,
        10.0,
        10.0,
        fps: 30.0,
      );

      expect(plan.canSmartCut, isTrue);
      expect(plan.isPureCopy, isTrue);
      expect(plan.parts.single.frameCount, 300);
      expect(plan.parts.single.endDts, isNull);
    });
  });

  group('Open-GOP detection', () {
    test('closed GOP with B-frames is accepted', () {
      final packets = _buildCfrPackets(
        durationSeconds: 10.0,
        fps: 30.0,
        gopSize: 60,
        withClosedBFrames: true,
      );

      final secondKeyIndex = packets.indexWhere(
        (p) => p.isKeyFrame && p.pts > 1.0,
      );
      expect(SmartCutPlanner.isOpenGop(packets, secondKeyIndex), isFalse);

      final plan = SmartCutPlanner.planSegment(
        packets,
        2.5,
        6.5,
        10.0,
        fps: 30.0,
      );
      expect(plan.canSmartCut, isTrue);
      expect(plan.parts, hasLength(3));
    });

    test('detects Open-GOP when post-keyframe packet has PTS < keyframe PTS', () {
      final packets = <SmartCutPacket>[
        const SmartCutPacket(pts: 0.0, dts: -0.1, isKeyFrame: true),
        const SmartCutPacket(pts: 1.0, dts: 0.9),
        // Second GOP keyframe at pts=2.0 followed in decode order by B-frame
        // displaying at pts=1.96 (prior to keyframe).
        const SmartCutPacket(pts: 2.0, dts: 1.9, isKeyFrame: true),
        const SmartCutPacket(pts: 1.96, dts: 1.93),
        const SmartCutPacket(pts: 2.5, dts: 2.4),
        const SmartCutPacket(pts: 4.0, dts: 3.9, isKeyFrame: true),
        const SmartCutPacket(pts: 4.5, dts: 4.4),
      ];

      expect(SmartCutPlanner.isOpenGop(packets, 0), isFalse);
      expect(SmartCutPlanner.isOpenGop(packets, 2), isTrue);

      final plan = SmartCutPlanner.planSegment(
        packets,
        0.5,
        4.5,
        6.0,
        fps: 30.0,
      );
      expect(plan.canSmartCut, isFalse);
      expect(plan.fallbackReason, SmartCutFallbackReason.openGop);
    });

    test('triggers openGop fallback when trailing copy boundary keyframe is open', () {
      final packets = <SmartCutPacket>[
        const SmartCutPacket(pts: 0.0, dts: 0.0, isKeyFrame: true),
        const SmartCutPacket(pts: 0.5, dts: 0.5),
        // Closed keyframe k1 at 2.0
        const SmartCutPacket(pts: 2.0, dts: 2.0, isKeyFrame: true),
        const SmartCutPacket(pts: 2.5, dts: 2.5),
        // Open keyframe k2 at 4.0 (followed by pts=3.95)
        const SmartCutPacket(pts: 4.0, dts: 3.9, isKeyFrame: true),
        const SmartCutPacket(pts: 3.95, dts: 3.93),
        const SmartCutPacket(pts: 4.5, dts: 4.5),
      ];

      final plan = SmartCutPlanner.planSegment(
        packets,
        0.5,
        4.5,
        6.0,
        fps: 30.0,
      );
      expect(plan.canSmartCut, isFalse);
      expect(plan.fallbackReason, SmartCutFallbackReason.openGop);
    });
  });

  group('Compatibility & VFR detection', () {
    test('canAttemptSmartCut accepts valid H.264 CFR source', () {
      final params = _validParams();
      expect(SmartCutPlanner.canAttemptSmartCut(params), isTrue);
      expect(SmartCutPlanner.checkCompatibility(params), isNull);
    });

    test('rejects unsupported codecs, 10-bit pixFmt, invalid fps, and VFR', () {
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(codecName: 'hevc')),
        SmartCutFallbackReason.unsupportedCodec,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(codecName: 'vp9')),
        SmartCutFallbackReason.unsupportedCodec,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(isVfr: true)),
        SmartCutFallbackReason.vfrSource,
      );
      expect(
        SmartCutPlanner.canAttemptSmartCut(_validParams(isVfr: true)),
        isFalse,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(fps: 0.0)),
        SmartCutFallbackReason.unsupportedCodec,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(pixFmt: 'yuv420p10le')),
        SmartCutFallbackReason.unsupportedCodec,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(pixFmt: 'unknown')),
        SmartCutFallbackReason.unsupportedCodec,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(width: 0)),
        SmartCutFallbackReason.unsupportedCodec,
      );
    });

    test('parseFrameRate and detectVfr handle rational and CFR/VFR rates', () {
      expect(SmartCutPlanner.parseFrameRate('30000/1001'), closeTo(29.97, 0.01));
      expect(SmartCutPlanner.parseFrameRate('60/1'), 60.0);
      expect(SmartCutPlanner.parseFrameRate('0/0'), 0.0);
      expect(SmartCutPlanner.parseFrameRate('N/A'), 0.0);

      expect(
        SmartCutPlanner.detectVfr(
          avgFrameRate: '30000/1001',
          rFrameRate: '30000/1001',
        ),
        isFalse,
      );
      expect(
        SmartCutPlanner.detectVfr(
          avgFrameRate: '27500/1000',
          rFrameRate: '30000/1000',
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.detectVfr(
          avgFrameRate: '30/1',
          rFrameRate: '1000/1',
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.detectVfr(
          avgFrameRate: '29.55',
          rFrameRate: '30/1',
        ),
        isTrue,
      );
    });

    test('isVfrPackets accepts CFR and detects jittery or drifting VFR packets', () {
      final cfr = _buildCfrPackets(
        durationSeconds: 2.0,
        fps: 30.0,
        gopSize: 30,
      );
      expect(SmartCutPlanner.isVfrPackets(cfr, 30.0), isFalse);

      // < 5 packets cannot establish VFR
      expect(SmartCutPlanner.isVfrPackets(cfr.take(4).toList(), 30.0), isFalse);

      // >5% of intervals deviate > max(4ms, 15% of frameDur)
      final jittery = List<SmartCutPacket>.from(cfr);
      for (var i = 5; i < 15; i++) {
        jittery[i] = SmartCutPacket(
          pts: jittery[i].pts + (i.isEven ? 0.012 : -0.012),
          dts: jittery[i].dts,
        );
      }
      expect(SmartCutPlanner.isVfrPackets(jittery, 30.0), isTrue);

      // Cumulative drift > max(60ms, 2 frames) across span
      final drifted = <SmartCutPacket>[
        for (var i = 0; i < 30; i++)
          SmartCutPacket(pts: i * (1.0 / 28.0), dts: i * (1.0 / 28.0)),
      ];
      expect(SmartCutPlanner.isVfrPackets(drifted, 30.0), isTrue);
    });

    test('rejects rotated video, non-zero start_time, and HDR transfers', () {
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(rotation: 90)),
        SmartCutFallbackReason.rotatedSource,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(rotation: 270)),
        SmartCutFallbackReason.rotatedSource,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(rotation: -90)),
        SmartCutFallbackReason.rotatedSource,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(rotation: 0)),
        isNull,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(rotation: 360)),
        isNull,
      );

      expect(
        SmartCutPlanner.checkCompatibility(_validParams(startTimeSeconds: 0.05)),
        SmartCutFallbackReason.nonZeroStartTime,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(startTimeSeconds: -0.02)),
        SmartCutFallbackReason.nonZeroStartTime,
      );
      expect(
        SmartCutPlanner.checkCompatibility(_validParams(startTimeSeconds: 0.002)),
        isNull,
      );
      expect(
        SmartCutPlanner.checkCompatibility(
          _validParams(audioStartTimeSeconds: 0.03),
        ),
        SmartCutFallbackReason.nonZeroStartTime,
      );
      expect(
        SmartCutPlanner.checkCompatibility(
          _validParams(
            startTimeSeconds: 0.004,
            audioStartTimeSeconds: -0.004,
          ),
        ),
        SmartCutFallbackReason.nonZeroStartTime,
      );

      expect(
        SmartCutPlanner.checkCompatibility(
          _validParams(colorTransfer: 'smpte2084'),
        ),
        SmartCutFallbackReason.hdrSource,
      );
      expect(
        SmartCutPlanner.checkCompatibility(
          _validParams(colorTransfer: 'arib-std-b67'),
        ),
        SmartCutFallbackReason.hdrSource,
      );
    });

    test('extractRotation reads tags rotate and side_data_list rotation', () {
      expect(
        SmartCutPlanner.extractRotation(tags: {'rotate': '90'}),
        90,
      );
      expect(
        SmartCutPlanner.extractRotation(tags: {'ROTATE': '360'}),
        0,
      );
      expect(
        SmartCutPlanner.extractRotation(
          sideDataList: [
            {'side_data_type': 'Display Matrix', 'rotation': -90},
          ],
        ),
        -90,
      );
      expect(SmartCutPlanner.extractRotation(), 0);
    });
  });

  group('buildMatchedX264Flags', () {
    test('emits matched profile, integer/dotted level, pix_fmt, closed GOP, and valid color tags', () {
      final flags = SmartCutPlanner.buildMatchedX264Flags(_validParams());

      expect(flags, contains('-c:v libx264'));
      expect(flags, contains('-profile:v high'));
      expect(flags, contains('-level:v 4.1'));
      expect(flags, contains('-pix_fmt yuv420p'));
      expect(flags, contains('-x264-params "bframes=2:open-gop=0"'));
      expect(flags, contains('-colorspace bt709'));
      expect(flags, contains('-color_primaries bt709'));
      expect(flags, contains('-color_trc bt709'));
      expect(flags, contains('-color_range tv'));
    });

    test('ignores unknown/unspecified tags and forces bframes=0 on baseline profile', () {
      final flags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(
          profile: 'Constrained Baseline',
          level: '3.1',
          hasBFrames: 2,
          colorSpace: 'unknown',
          colorPrimaries: 'unspecified',
          colorTransfer: null,
          colorRange: 'N/A',
        ),
      );

      expect(flags, contains('-profile:v baseline'));
      expect(flags, contains('-level:v 3.1'));
      expect(flags, contains('-x264-params "bframes=0:open-gop=0"'));
      expect(flags, isNot(contains('-colorspace')));
      expect(flags, isNot(contains('-color_primaries')));
      expect(flags, isNot(contains('-color_trc')));
      expect(flags, isNot(contains('-color_range')));
    });

    test('normalizes color tags and drops non-whitelisted values', () {
      final flags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(
          colorSpace: 'GBR',
          colorTransfer: 'bt470m',
          colorPrimaries: 'invalid_prim',
          colorRange: 'bogus',
        ),
      );
      expect(flags, contains('-colorspace rgb'));
      expect(flags, contains('-color_trc gamma22'));
      expect(flags, isNot(contains('-color_primaries')));
      expect(flags, isNot(contains('-color_range')));

      final bgFlags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(colorTransfer: 'bt470bg'),
      );
      expect(bgFlags, contains('-color_trc gamma28'));
    });

    test('matches ref count and b-pyramid depth from reorderFrames and B-frames', () {
      final singleBFlags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(hasBFrames: 1, refs: 4, reorderFrames: 1),
      );
      expect(
        singleBFlags,
        contains('-x264-params "bframes=1:open-gop=0:ref=4:b-pyramid=none"'),
      );

      final pyramidFlags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(hasBFrames: 2, refs: 20, reorderFrames: 2),
      );
      expect(
        pyramidFlags,
        contains('-x264-params "bframes=2:open-gop=0:ref=16:b-pyramid=normal"'),
      );

      final shallowReorderFlags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(hasBFrames: 2, refs: 3, reorderFrames: 1),
      );
      expect(
        shallowReorderFlags,
        contains('-x264-params "bframes=2:open-gop=0:ref=3:b-pyramid=none"'),
      );

      final packets = _buildCfrPackets(
        durationSeconds: 1.0,
        fps: 30.0,
        gopSize: 30,
        withClosedBFrames: true,
      );
      expect(SmartCutPlanner.computeReorderFrames(packets, 30.0), greaterThanOrEqualTo(1));
    });

    test('omits b-pyramid when bFrames is zero or forced to zero by baseline profile', () {
      final noBFrameFlags = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(hasBFrames: 0, reorderFrames: 0),
      );
      expect(noBFrameFlags, contains('-x264-params "bframes=0:open-gop=0"'));
      expect(noBFrameFlags, isNot(contains('b-pyramid=')));

      final baselineWithReorder = SmartCutPlanner.buildMatchedX264Flags(
        _validParams(
          profile: 'Baseline',
          hasBFrames: 2,
          reorderFrames: 1,
        ),
      );
      expect(
        baselineWithReorder,
        contains('-x264-params "bframes=0:open-gop=0"'),
      );
      expect(baselineWithReorder, isNot(contains('b-pyramid=')));
    });

    test('computeReorderFrames measures keyframes only and falls back to first valid packet', () {
      const noPyramidPackets = [
        SmartCutPacket(pts: 0.0, dts: -0.033333, isKeyFrame: true),
        SmartCutPacket(pts: 0.100, dts: 0.000),
        SmartCutPacket(pts: 0.033333, dts: 0.033333),
        SmartCutPacket(pts: 0.066667, dts: 0.066667),
      ];
      expect(
        SmartCutPlanner.computeReorderFrames(noPyramidPackets, 30.0),
        equals(1),
      );

      const normalPyramidPackets = [
        SmartCutPacket(pts: 0.0, dts: -0.066667, isKeyFrame: true),
        SmartCutPacket(pts: 0.133333, dts: -0.033333),
      ];
      expect(
        SmartCutPlanner.computeReorderFrames(normalPyramidPackets, 30.0),
        equals(2),
      );

      const noKeyframesFallback = [
        SmartCutPacket(pts: 0.033333, dts: 0.0),
        SmartCutPacket(pts: 0.100, dts: 0.0),
      ];
      expect(
        SmartCutPlanner.computeReorderFrames(noKeyframesFallback, 30.0),
        equals(1),
      );
    });
  });

  group('buildAudioDeclickFilter', () {
    test('single kept segment uses [1:a:0], PTS-start/TB, aresample, apad, and atrim duration without afade', () {
      final filter = SmartCutPlanner.buildAudioDeclickFilter(
        segments: const [(1.5, 5.5)],
      );

      expect(filter, contains('[1:a:0]atrim=start=1.500000:end=5.500000'));
      expect(filter, contains('asetpts=PTS-1.500000/TB'));
      expect(filter, contains('aresample=async=1:first_pts=0'));
      expect(
        filter,
        contains('apad=whole_dur=4.000000,atrim=duration=4.000000[outa]'),
      );
      expect(filter, isNot(contains('afade=')));
      expect(filter, isNot(contains('concat=')));
    });

    test('two kept segments fade only on internal splice boundary', () {
      final filter = SmartCutPlanner.buildAudioDeclickFilter(
        segments: const [(0.0, 2.0), (4.0, 7.0)],
      );

      expect(
        filter,
        contains(
          '[1:a:0]atrim=start=0.000000:end=2.000000,'
          'asetpts=PTS-0.000000/TB,aresample=async=1:first_pts=0,'
          'afade=t=out:st=1.995000:d=0.005,'
          'apad=whole_dur=2.000000,atrim=duration=2.000000[a0];',
        ),
      );
      expect(
        filter,
        contains(
          '[1:a:0]atrim=start=4.000000:end=7.000000,'
          'asetpts=PTS-4.000000/TB,aresample=async=1:first_pts=0,'
          'afade=t=in:st=0:d=0.005,'
          'apad=whole_dur=3.000000,atrim=duration=3.000000[a1];',
        ),
      );
      expect(filter, endsWith('[a0][a1]concat=n=2:v=0:a=1[outa]'));
    });

    test('three kept segments put both fade-in and fade-out on middle segment', () {
      final filter = SmartCutPlanner.buildAudioDeclickFilter(
        segments: const [(0.0, 1.0), (2.0, 4.0), (5.0, 8.0)],
        separateInputsPerSegment: true,
      );

      expect(
        filter,
        contains(
          '[2:a:0]atrim=start=2.000000:end=4.000000,'
          'asetpts=PTS-2.000000/TB,aresample=async=1:first_pts=0,'
          'afade=t=in:st=0:d=0.005,afade=t=out:st=1.995000:d=0.005,'
          'apad=whole_dur=2.000000,atrim=duration=2.000000[a1];',
        ),
      );
      expect(filter, contains('[3:a:0]atrim=start=5.000000:end=8.000000'));
      expect(filter, endsWith('[a0][a1][a2]concat=n=3:v=0:a=1[outa]'));
    });
  });

  group('validateOutputProbe', () {
    test('passes for valid video+audio within tolerance', () {
      final res = SmartCutPlanner.validateOutputProbe(
        hasVideoStream: true,
        hasAudioStream: true,
        expectAudio: true,
        actualDurationSeconds: 4.12,
        expectedDurationSeconds: 4.0,
        requestedDurationSeconds: 4.0,
        fps: 30.0,
        fileSizeBytes: 102400,
        outputCodec: 'h264',
        expectedCodec: 'h264',
        outputWidth: 1920,
        outputHeight: 1080,
        expectedWidth: 1920,
        expectedHeight: 1080,
      );
      expect(res.isValid, isTrue);
    });

    test('passes for video-only output when audio is not expected', () {
      final res = SmartCutPlanner.validateOutputProbe(
        hasVideoStream: true,
        hasAudioStream: false,
        expectAudio: false,
        actualDurationSeconds: 4.0,
        expectedDurationSeconds: 4.0,
        fps: 30.0,
        fileSizeBytes: 51200,
      );
      expect(res.isValid, isTrue);
    });

    test('fails on empty size, missing video, missing expected audio, or drift', () {
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 0,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: false,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: false,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.6,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
    });

    test('fails on mismatched codec, dimensions, or requested duration drift', () {
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 1024,
          outputCodec: 'hevc',
          expectedCodec: 'h264',
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          fps: 30.0,
          fileSizeBytes: 1024,
          outputWidth: 1280,
          outputHeight: 720,
          expectedWidth: 1920,
          expectedHeight: 1080,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          requestedDurationSeconds: 5.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
    });

    test('fails on A/V duration mismatch, A/V start_time mismatch, and detects non-monotonous DTS logs', () {
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          audioDurationSeconds: 4.15,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          audioDurationSeconds: 4.05,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isTrue,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 0.06,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: false,
          expectAudio: false,
          actualDurationSeconds: 4.0,
          expectedDurationSeconds: 4.0,
          audioDurationSeconds: 9.0,
          videoStartTimeSeconds: 0.0,
          audioStartTimeSeconds: 1.0,
          fps: 30.0,
          fileSizeBytes: 1024,
        ).isValid,
        isTrue,
      );
      expect(
        SmartCutPlanner.hasNonMonotonousDtsWarning(
          '[mp4 @ 0x1] Non-monotonous DTS in output stream 0:0',
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.hasNonMonotonousDtsWarning('muxing completed cleanly'),
        isFalse,
      );
    });

    test('uses max(0.5s, 3 frames) tolerance for low-fps streams', () {
      // At 2 fps, 3 frames = 1.5s > 0.5s, so 1.2s drift is allowed and 1.6s fails.
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 5.2,
          expectedDurationSeconds: 4.0,
          fps: 2.0,
          fileSizeBytes: 1024,
        ).isValid,
        isTrue,
      );
      expect(
        SmartCutPlanner.validateOutputProbe(
          hasVideoStream: true,
          hasAudioStream: true,
          expectAudio: true,
          actualDurationSeconds: 5.6,
          expectedDurationSeconds: 4.0,
          fps: 2.0,
          fileSizeBytes: 1024,
        ).isValid,
        isFalse,
      );
    });
  });

  group('CSV parsing, part verification, and command builders', () {
    test('parsePacketsCsv preserves decode order, handles N/A fallback, and enforces maxPackets', () {
      const csv = '''
0.000000,-0.066667,K_
0.066667,-0.033333,__
0.033333,N/A,__
packet,2.000000,1.933333,K__
''';
      final packets = SmartCutPlanner.parsePacketsCsv(csv);
      expect(packets, hasLength(4));
      expect(packets[0].isKeyFrame, isTrue);
      expect(packets[1].pts, closeTo(0.066667, 1e-6));
      expect(packets[2].pts, closeTo(0.033333, 1e-6));
      expect(packets[2].dts, closeTo(0.033333, 1e-6));
      expect(packets[3].isKeyFrame, isTrue);

      expect(SmartCutPlanner.parsePacketsCsv(csv, maxPackets: 3), isEmpty);
      expect(SmartCutPlanner.parsePacketsCsv(csv, maxPackets: 4), hasLength(4));
    });

    test('part verification, landing probe, and A/V offset helpers behave accurately', () {
      const reencodePart = SmartCutPart(
        kind: SmartCutPartKind.reencode,
        start: 2.5,
        end: 4.0,
        frameCount: 45,
      );
      const boundedCopyPart = SmartCutPart(
        kind: SmartCutPartKind.copy,
        start: 4.0,
        end: 6.0,
        frameCount: 60,
        keyDts: 4.0,
        endDts: 6.0,
      );
      const eofCopyPart = SmartCutPart(
        kind: SmartCutPartKind.copy,
        start: 4.0,
        end: 10.0,
        frameCount: 180,
        keyDts: 4.0,
        endDts: null,
      );

      expect(
        SmartCutPlanner.validateWrittenPart(
          part: reencodePart,
          writtenPacketCount: 45,
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.validateWrittenPart(
          part: reencodePart,
          writtenPacketCount: 44,
        ),
        isFalse,
      );
      expect(
        SmartCutPlanner.validateWrittenPart(
          part: boundedCopyPart,
          writtenPacketCount: 60,
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.validateWrittenPart(
          part: boundedCopyPart,
          writtenPacketCount: 59,
        ),
        isFalse,
      );
      expect(
        SmartCutPlanner.validateWrittenPart(
          part: eofCopyPart,
          writtenPacketCount: 179,
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.validateWrittenPart(
          part: eofCopyPart,
          writtenPacketCount: 175,
        ),
        isFalse,
      );

      expect(
        SmartCutPlanner.parseFirstPacketPts('3.967000,__\n4.000000,K_\n'),
        closeTo(4.0, 1e-6),
      );
      expect(
        SmartCutPlanner.countCsvPackets('0.000\n0.033\n\npacket,0.066\n'),
        3,
      );
      expect(
        SmartCutPlanner.isValidCopyLanding(
          landingPts: 4.001,
          expectedStartPts: 4.0,
          fps: 30.0,
        ),
        isTrue,
      );
      expect(
        SmartCutPlanner.isValidCopyLanding(
          landingPts: 2.0,
          expectedStartPts: 4.0,
          fps: 30.0,
        ),
        isFalse,
      );
      expect(
        SmartCutPlanner.hasExcessiveAvOffset(
          requestedStart: 2.0,
          actualStart: 2.02,
          fps: 30.0,
        ),
        isFalse,
      );
      expect(
        SmartCutPlanner.hasExcessiveAvOffset(
          requestedStart: 2.0,
          actualStart: 2.10,
          fps: 30.0,
        ),
        isTrue,
      );
    });

    test('part, concat, and merge command builders use MPEG-TS, trim, avc1, timescale, and per-segment audio', () {
      final params = _validParams();
      const reencodePart = SmartCutPart(
        kind: SmartCutPartKind.reencode,
        start: 2.5,
        end: 4.0,
        frameCount: 45,
      );
      const copyPart = SmartCutPart(
        kind: SmartCutPartKind.copy,
        start: 4.0,
        end: 6.0,
        frameCount: 60,
        keyDts: 4.0,
        endDts: 6.0,
      );

      final reCmd = SmartCutPlanner.buildReencodePartCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/tmp/part0.ts',
        part: reencodePart,
        params: params,
      );
      expect(reCmd, contains('-ss 0.500000'));
      expect(
        reCmd,
        contains(
          '-vf "trim=start=1.983333:end=3.483333,setpts=PTS-STARTPTS"',
        ),
      );
      expect(reCmd, contains('-fps_mode passthrough'));
      expect(reCmd, contains('-frames:v 45'));
      expect(reCmd, contains('-sn -dn'));
      expect(reCmd, contains('-f mpegts'));
      expect(reCmd, isNot(contains('-video_track_timescale')));

      final cpCmd = SmartCutPlanner.buildCopyPartCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/tmp/part1.ts',
        part: copyPart,
        params: params,
      );
      expect(cpCmd, contains('-ss 4.001000'));
      expect(cpCmd, contains('-c:v copy'));
      expect(cpCmd, contains('-frames:v 60'));
      expect(cpCmd, contains('-sn -dn'));
      expect(cpCmd, contains('-f mpegts'));

      final concat = SmartCutPlanner.buildConcatListContent([
        (path: 'C:/tmp/part0.ts', duration: 1.5),
        (path: 'C:/tmp/part1.ts', duration: 2.0),
      ]);
      expect(concat, startsWith('ffconcat version 1.0'));
      expect(concat, contains("file 'C:/tmp/part0.ts'"));
      expect(concat, contains('duration 1.500000'));

      final merge = SmartCutPlanner.buildMergeCommand(
        concatListPath: 'C:/tmp/concat.txt',
        sourceInputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/out.mp4',
        keptSegments: const [(2.5, 6.0), (10.0, 12.0)],
        hasAudio: true,
        videoParams: params,
      );
      expect(merge, contains('-ss 2.000000 -t 4.500000 -i "C:/clips/src.mp4"'));
      expect(merge, contains('-ss 9.500000 -t 3.000000 -i "C:/clips/src.mp4"'));
      expect(merge, contains('[1:a:0]atrim=start=0.500000:end=4.000000,asetpts=PTS-0.500000/TB'));
      expect(merge, contains('[2:a:0]atrim=start=0.500000:end=2.500000,asetpts=PTS-0.500000/TB'));
      expect(merge, contains('atrim=duration=3.500000'));
      expect(merge, contains('-c:v copy'));
      expect(merge, contains('-tag:v avc3'));
      expect(merge, contains('-video_track_timescale 90000'));
      expect(merge, contains('-sn -dn'));
      expect(merge, contains('-c:a aac -b:a 192k'));
      expect(merge, contains('-movflags +faststart'));
      expect(merge, contains('-map 0:v:0 -map "[outa]"'));

      final pureCopyMerge = SmartCutPlanner.buildMergeCommand(
        concatListPath: 'C:/tmp/concat.txt',
        sourceInputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/clips/out.mp4',
        keptSegments: const [(2.0, 6.0)],
        hasAudio: false,
        videoParams: params,
        hasMixedParts: false,
      );
      expect(pureCopyMerge, contains('-tag:v avc1'));
      expect(pureCopyMerge, isNot(contains('-tag:v avc3')));

      expect(
        SmartCutPlanner.hasMixedPartTypes([reencodePart, copyPart]),
        isTrue,
      );
      expect(
        SmartCutPlanner.hasMixedPartTypes([reencodePart, reencodePart]),
        isTrue,
      );
      expect(SmartCutPlanner.hasMixedPartTypes([copyPart]), isFalse);
      expect(SmartCutPlanner.hasMixedPartTypes([reencodePart]), isFalse);

      final kept = SmartCutPlanner.computeKeptSegments(
        const [(2.0, 4.0), (7.0, 8.0)],
        10.0,
      );
      expect(kept, [(0.0, 2.0), (4.0, 7.0), (8.0, 10.0)]);
    });

    test('buildReencodePartCommand clamps trimStart to 0.000000 when part.start == 0.0', () {
      final params = _validParams();
      final zeroStartCmd = SmartCutPlanner.buildReencodePartCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/tmp/part_zero.ts',
        part: const SmartCutPart(
          kind: SmartCutPartKind.reencode,
          start: 0.0,
          end: 1.5,
          frameCount: 45,
        ),
        params: params,
      );
      expect(zeroStartCmd, contains('-ss 0.000000'));
      expect(
        zeroStartCmd,
        contains('trim=start=0.000000:end=1.483333,setpts=PTS-STARTPTS'),
      );
    });

    test('buildReencodePartCommand preserves trimEnd > trimStart for single-frame parts', () {
      final params = _validParams();
      final singleFrameCmd = SmartCutPlanner.buildReencodePartCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/tmp/part_single.ts',
        part: const SmartCutPart(
          kind: SmartCutPartKind.reencode,
          start: 2.5,
          end: 2.5 + 1.0 / 30.0,
          frameCount: 1,
        ),
        params: params,
      );
      expect(singleFrameCmd, contains('-frames:v 1'));
      final trimMatch = RegExp(
        r'trim=start=([0-9.]+):end=([0-9.]+)',
      ).firstMatch(singleFrameCmd);
      expect(trimMatch, isNotNull);
      expect(
        double.parse(trimMatch!.group(2)!),
        greaterThan(double.parse(trimMatch.group(1)!)),
      );

      final singleZeroFrameCmd = SmartCutPlanner.buildReencodePartCommand(
        inputPath: 'C:/clips/src.mp4',
        outputPath: 'C:/tmp/part_single_zero.ts',
        part: const SmartCutPart(
          kind: SmartCutPartKind.reencode,
          start: 0.0,
          end: 1.0 / 30.0,
          frameCount: 1,
        ),
        params: params,
      );
      final zeroTrimMatch = RegExp(
        r'trim=start=([0-9.]+):end=([0-9.]+)',
      ).firstMatch(singleZeroFrameCmd);
      expect(zeroTrimMatch, isNotNull);
      expect(
        double.parse(zeroTrimMatch!.group(2)!),
        greaterThan(double.parse(zeroTrimMatch.group(1)!)),
      );
    });
  });
}
