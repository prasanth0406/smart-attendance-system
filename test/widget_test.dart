import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:smart_attendance_system/core/utils/app_utils.dart';
import 'package:smart_attendance_system/models/attendance_record.dart';
import 'package:smart_attendance_system/models/report_models.dart';
import 'package:smart_attendance_system/models/user_profile.dart';
import 'package:smart_attendance_system/core/constants/app_config.dart';
import 'package:smart_attendance_system/screens/auth/otp_verify_screen.dart';
import 'package:smart_attendance_system/services/face_auth_service.dart';
import 'package:smart_attendance_system/services/face_embedding_service.dart';
import 'package:smart_attendance_system/services/session_timeout_service.dart';
import 'package:smart_attendance_system/widgets/status_badge.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('AppUtils', () {
    test('generateClassCode returns 6 uppercase alphanumeric chars', () {
      final code = AppUtils.generateClassCode();
      expect(code.length, 6);
      expect(RegExp(r'^[A-Z0-9]{6}$').hasMatch(code), isTrue);
    });

    test('generateSessionCode returns 6 numeric digits', () {
      final code = AppUtils.generateSessionCode();
      expect(code.length, 6);
      expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);
    });

    test('parseDynamicQrPayload parses JSON {"s": ..., "t": ...} cleanly', () {
      final jsonStr = AppUtils.buildDynamicQrJson(
        sessionId: '75a33bc6-59c6-4187-998a-3a7616c2da78',
        token: '220fb6b287',
      );
      final parsed = AppUtils.parseDynamicQrPayload(jsonStr);
      expect(parsed, isNotNull);
      expect(parsed!.sessionId, '75a33bc6-59c6-4187-998a-3a7616c2da78');
      expect(parsed.token, '220fb6b287');
      expect(AppUtils.parseDynamicQrPayload('not-json'), isNull);
    });

    test('computeTimeSlot and computeSecondsRemainingInSlot align to 10s slots',
        () {
      final t1 = DateTime.fromMillisecondsSinceEpoch(1700000012000, isUtc: true);
      final t2 = DateTime.fromMillisecondsSinceEpoch(1700000019000, isUtc: true);
      final t3 = DateTime.fromMillisecondsSinceEpoch(1700000020000, isUtc: true);

      expect(AppUtils.computeTimeSlot(t1), 170000001);
      expect(AppUtils.computeSecondsRemainingInSlot(t1), 8);
      expect(AppUtils.computeTimeSlot(t2), 170000001);
      expect(AppUtils.computeSecondsRemainingInSlot(t2), 1);
      expect(AppUtils.computeTimeSlot(t3), 170000002);
      expect(AppUtils.computeSecondsRemainingInSlot(t3), 10);
    });

    test('buildBleProof generates deterministic uuid:slot:digest format', () {
      const uuid = '55F3669E-1531-4DDE-A77A-C97F465F93B5';
      final proof = AppUtils.buildBleProof(bleUuid: uuid, slot: 179647890);
      final parts = proof.split(':');
      expect(parts.length, 3);
      expect(parts[0], uuid.toLowerCase());
      expect(parts[1], '179647890');
      expect(parts[2].length, 16);
      expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(parts[2]), isTrue);

      final bytes = AppUtils.buildBleServiceDataBytes(
        bleUuid: uuid,
        slot: 179647890,
      );
      expect(bytes.length, 8);
    });

    test('formatCountdown formats mm:ss properly', () {
      expect(
        AppUtils.formatCountdown(const Duration(minutes: 4, seconds: 9)),
        '04:09',
      );
      expect(AppUtils.formatCountdown(const Duration(seconds: -3)), '00:00');
    });

    test('extractErrorMessage masks network errors and strips RPC prefixes',
        () {
      const authNetErr = AuthException(
        'ClientException with SocketException: Failed host lookup: example.supabase.co',
      );
      expect(
        AppUtils.extractErrorMessage(authNetErr),
        'Unable to reach the server. Please check your internet connection and try again.',
      );

      const rpcErr = PostgrestException(
        message: 'invalid_token: Token expired or invalid. Please scan again.',
      );
      expect(
        AppUtils.extractErrorMessage(rpcErr),
        'Token expired or invalid. Please scan again.',
      );
    });
  });

  group('StudentAttendanceSummary', () {
    final student = UserProfile(
      id: 'student-1',
      fullName: 'Test Student',
      email: 'student@example.com',
      role: UserRole.student,
      rollNumber: 'R-101',
      createdAt: DateTime(2026),
    );

    test('flags low attendance below 75%', () {
      final summary = StudentAttendanceSummary(
        student: student,
        totalSessions: 4,
        presentCount: 2,
        lateCount: 0,
        absentCount: 2,
      );
      expect(summary.percentage, 50.0);
      expect(summary.isLowAttendance, isTrue);
    });

    test('does not flag attendance at or above 75%', () {
      final summary = StudentAttendanceSummary(
        student: student,
        totalSessions: 4,
        presentCount: 2,
        lateCount: 1,
        absentCount: 1,
      );
      expect(summary.percentage, 75.0);
      expect(summary.isLowAttendance, isFalse);
    });
  });

  testWidgets('StatusBadge renders Present, Late, and Absent labels',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              StatusBadge(status: AttendanceStatus.present),
              StatusBadge(status: AttendanceStatus.late),
              StatusBadge(status: AttendanceStatus.absent),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Present'), findsOneWidget);
    expect(find.text('Late'), findsOneWidget);
    expect(find.text('Absent'), findsOneWidget);
  });

  group('FaceEmbeddingService', () {
    test('l2Normalize and cosineSimilarity compute accurate unit similarities',
        () {
      final normA = FaceEmbeddingService.l2Normalize([3.0, 4.0, 0.0]);
      expect(normA[0], closeTo(0.6, 1e-6));
      expect(normA[1], closeTo(0.8, 1e-6));
      expect(
        FaceEmbeddingService.cosineSimilarity(normA, normA),
        closeTo(1.0, 1e-6),
      );
      expect(
        FaceEmbeddingService.cosineSimilarity([1.0, 0.0], [0.0, 1.0]),
        closeTo(0.0, 1e-6),
      );
      expect(
        FaceEmbeddingService.cosineSimilarity([1.0, 0.0], [-1.0, 0.0]),
        closeTo(-1.0, 1e-6),
      );

      final consistent = [
        FaceEmbeddingService.l2Normalize([1.0, 0.1, 0.0]),
        FaceEmbeddingService.l2Normalize([1.0, 0.15, 0.0]),
        FaceEmbeddingService.l2Normalize([1.0, 0.05, 0.0]),
      ];
      expect(
        FaceEmbeddingService.meanPairwiseCosineSimilarity(consistent),
        greaterThan(0.65),
      );

      final averaged = FaceEmbeddingService.averageAndNormalizeEmbeddings([
        [1.0, 0.0, 0.0],
        [0.0, 1.0, 0.0],
      ]);
      expect(averaged[0], closeTo(0.7071067, 1e-5));
      expect(averaged[1], closeTo(0.7071067, 1e-5));
      expect(FacePoseStep.values.map((e) => e.wireName).toList(), [
        'front',
        'left',
        'right',
      ]);
      expect(FacePoseStep.front.prompt, startsWith('Step 1 of 3'));
      expect(FacePoseStep.slightLeft.prompt, startsWith('Step 2 of 3'));
      expect(FacePoseStep.slightRight.prompt, startsWith('Step 3 of 3'));
      expect(
        const FaceAuthException(
          message: 'Not registered',
          code: 'face_not_registered',
        ).isNotRegistered,
        isTrue,
      );
      expect(
        AppUtils.isFaceRequiredError(
          const PostgrestException(message: 'face_required: Expired pass'),
        ),
        isTrue,
      );
      expect(
        maskEmailAddress('prasanthpalchuri0406@gmail.com'),
        'pr***6@gmail.com',
      );
    });

    test('cropAndAlignFace + imageToFloatInput112 normalize RGB to [0, 1]', () {
      final synthetic = img.Image(width: 240, height: 240);
      synthetic.clear(img.ColorRgb8(255, 128, 0));

      final aligned = FaceEmbeddingService.cropAndAlignFace(
        synthetic,
        boundingBox: const Rect.fromLTWH(40, 40, 160, 160),
      );
      expect(aligned.width, 112);
      expect(aligned.height, 112);

      final tensor = FaceEmbeddingService.imageToFloatInput112(aligned);
      expect(tensor.length, 1);
      expect(tensor[0].length, 112);
      expect(tensor[0][0].length, 112);
      expect(tensor[0][56][56][0], closeTo(1.0, 1e-3));
      expect(tensor[0][56][56][1], closeTo(128 / 255.0, 1e-2));
      expect(tensor[0][56][56][2], closeTo(0.0, 1e-3));

      final nchw = FaceEmbeddingService.imageToFloatInputNchw112(aligned);
      expect(nchw.length, 1);
      expect(nchw[0].length, 3);
      expect(nchw[0][0].length, 112);
      expect(nchw[0][0][0].length, 112);
      expect(nchw[0][0][56][56], closeTo(1.0, 1e-3));
      expect(nchw[0][1][56][56], closeTo(128 / 255.0, 1e-2));
      expect(nchw[0][2][56][56], closeTo(0.0, 1e-3));
    });

    test('MobileFaceNet TFLite asset is bundled cleanly', () {
      final modelFile = File('assets/models/mobile_facenet.tflite');
      expect(modelFile.existsSync(), isTrue);
      expect(modelFile.lengthSync(), greaterThan(1000000));
    });

    test('computeInputImageRotation applies front/back and OS compensation',
        () {
      // Android front camera (sensor 270) across orientations
      expect(
        FaceEmbeddingService.computeInputImageRotation(
          sensorOrientation: 270,
          deviceOrientation: DeviceOrientation.portraitUp,
          isFrontCamera: true,
          isIOS: false,
        ),
        InputImageRotation.rotation270deg,
      );
      expect(
        FaceEmbeddingService.computeInputImageRotation(
          sensorOrientation: 270,
          deviceOrientation: DeviceOrientation.landscapeLeft,
          isFrontCamera: true,
          isIOS: false,
        ),
        InputImageRotation.rotation0deg,
      );
      expect(
        FaceEmbeddingService.computeInputImageRotation(
          sensorOrientation: 270,
          deviceOrientation: DeviceOrientation.portraitDown,
          isFrontCamera: true,
          isIOS: false,
        ),
        InputImageRotation.rotation90deg,
      );

      // Android back camera (sensor 90)
      expect(
        FaceEmbeddingService.computeInputImageRotation(
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.landscapeLeft,
          isFrontCamera: false,
          isIOS: false,
        ),
        InputImageRotation.rotation0deg,
      );

      // iOS passes sensorOrientation directly
      expect(
        FaceEmbeddingService.computeInputImageRotation(
          sensorOrientation: 90,
          deviceOrientation: DeviceOrientation.landscapeLeft,
          isFrontCamera: true,
          isIOS: true,
        ),
        InputImageRotation.rotation90deg,
      );
    });

    test(
        'buildInputImageFromPlanes combines NV21 planes and converts BGRA8888 / YUV420 cleanly',
        () {
      const width = 4;
      const height = 4;
      const expectedNv21Size = width * height + (width * height ~/ 2); // 24

      // Multi-plane NV21 (e.g., Y plane + VU plane) with extra trailing padding
      final yPlane = Uint8List.fromList(List.filled(width * height, 120));
      final vuPlaneWithPadding = Uint8List.fromList([
        ...List.filled(width * height ~/ 2, 128),
        0,
        0,
        0,
        0,
      ]);

      final nv21Input = FaceEmbeddingService.buildInputImageFromPlanes(
        width: width,
        height: height,
        formatGroup: ImageFormatGroup.nv21,
        planes: [
          RawCameraPlane(bytes: yPlane, bytesPerRow: width),
          RawCameraPlane(bytes: vuPlaneWithPadding, bytesPerRow: width),
        ],
        rotation: InputImageRotation.rotation270deg,
        isAndroid: true,
        isIOS: false,
      );
      expect(nv21Input, isNotNull);
      expect(nv21Input!.bytes!.length, expectedNv21Size);
      expect(nv21Input.metadata?.format, InputImageFormat.nv21);
      expect(nv21Input.metadata?.rotation, InputImageRotation.rotation270deg);
      expect(nv21Input.metadata?.size, const Size(4, 4));
      expect(nv21Input.metadata?.bytesPerRow, width);

      // 3-plane YUV420 fallback -> NV21
      final uPlane = Uint8List.fromList(List.filled(width * height ~/ 4, 110));
      final vPlane = Uint8List.fromList(List.filled(width * height ~/ 4, 140));
      final yuvInput = FaceEmbeddingService.buildInputImageFromPlanes(
        width: width,
        height: height,
        formatGroup: ImageFormatGroup.yuv420,
        planes: [
          RawCameraPlane(bytes: yPlane, bytesPerRow: width, bytesPerPixel: 1),
          RawCameraPlane(
            bytes: uPlane,
            bytesPerRow: width ~/ 2,
            bytesPerPixel: 1,
          ),
          RawCameraPlane(
            bytes: vPlane,
            bytesPerRow: width ~/ 2,
            bytesPerPixel: 1,
          ),
        ],
        rotation: InputImageRotation.rotation90deg,
        isAndroid: true,
        isIOS: false,
      );
      expect(yuvInput, isNotNull);
      expect(yuvInput!.bytes!.length, expectedNv21Size);
      expect(yuvInput.metadata?.format, InputImageFormat.nv21);
      // NV21 interleaves V then U after Y plane
      expect(yuvInput.bytes![width * height], 140);
      expect(yuvInput.bytes![width * height + 1], 110);

      // iOS BGRA8888
      final bgraBytes = Uint8List.fromList(List.filled(width * height * 4, 90));
      final bgraInput = FaceEmbeddingService.buildInputImageFromPlanes(
        width: width,
        height: height,
        formatGroup: ImageFormatGroup.bgra8888,
        planes: [RawCameraPlane(bytes: bgraBytes, bytesPerRow: width * 4)],
        rotation: InputImageRotation.rotation0deg,
        isAndroid: false,
        isIOS: true,
      );
      expect(bgraInput, isNotNull);
      expect(bgraInput!.bytes!.length, width * height * 4);
      expect(bgraInput.metadata?.format, InputImageFormat.bgra8888);
      expect(bgraInput.metadata?.bytesPerRow, width * 4);

      // Verify upright image rotation swaps non-square dimensions cleanly
      final upright = FaceEmbeddingService.rawPlanesToUprightImage(
        width: 6,
        height: 4,
        formatGroup: ImageFormatGroup.nv21,
        planes: [
          RawCameraPlane(
            bytes: Uint8List(6 * 4 + (6 * 4 ~/ 2)),
            bytesPerRow: 6,
          ),
        ],
        rotationDegrees: 270,
      );
      expect(upright, isNotNull);
      expect(upright!.width, 4);
      expect(upright.height, 6);
    });
  });

  group('SessionTimeoutService', () {
    test('tracks fixed deadline with fake clock (not expired, warning, expired)',
        () async {
      var now = DateTime.utc(2026, 12, 6, 10, 0, 0);
      final store = InMemorySessionDeadlineStore();
      var timedOutCount = 0;

      final service = SessionTimeoutService(
        clock: () => now,
        timeout: AppConfig.sessionTimeout,
        store: store,
        observeLifecycle: false,
        onTimeout: () async {
          timedOutCount++;
        },
      );

      expect(AppConfig.sessionTimeout, const Duration(minutes: 5));
      await service.startSession();
      expect(service.isRunning, isTrue);
      expect(service.remaining, const Duration(minutes: 5));
      expect(service.isWarning, isFalse);
      expect(
        await store.readDeadlineMs(),
        now.add(const Duration(minutes: 5)).millisecondsSinceEpoch,
      );

      // Advance 4m 30s (270s) -> 30s left (not expired, not warning yet)
      now = now.add(const Duration(seconds: 270));
      expect(await service.checkNow(), isFalse);
      expect(service.remaining, const Duration(seconds: 30));
      expect(service.isWarning, isFalse);
      expect(timedOutCount, 0);

      // Advance to 10s remaining -> warning threshold (<= 15s)
      now = now.add(const Duration(seconds: 20));
      expect(await service.checkNow(), isFalse);
      expect(service.remaining, const Duration(seconds: 10));
      expect(service.isWarning, isTrue);
      expect(timedOutCount, 0);

      // Advance past deadline (300s total) -> expires immediately
      now = now.add(const Duration(seconds: 10));
      expect(await service.checkNow(), isTrue);
      expect(timedOutCount, 1);
      expect(service.isRunning, isFalse);
      expect(await store.readDeadlineMs(), isNull);

      service.dispose();
    });

    test('expires immediately on app resume after background past deadline',
        () async {
      var now = DateTime.utc(2026, 12, 6, 10, 0, 0);
      final store = InMemorySessionDeadlineStore();
      var timedOutCount = 0;

      final service = SessionTimeoutService(
        clock: () => now,
        timeout: const Duration(minutes: 5),
        store: store,
        observeLifecycle: false,
        onTimeout: () async {
          timedOutCount++;
        },
      );

      await service.startSession();
      // Simulate app backgrounded for 6 minutes (past 5-minute / 300s deadline)
      now = now.add(const Duration(minutes: 6));
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);

      expect(timedOutCount, 1);
      expect(service.isRunning, isFalse);
      expect(await store.readDeadlineMs(), isNull);

      service.dispose();
    });

    test('handles restart with missing, valid, and expired stored deadlines',
        () async {
      var now = DateTime.utc(2026, 12, 6, 10, 0, 0);
      final store = InMemorySessionDeadlineStore();

      // Restart with no deadline stored -> missingDeadline
      final noDeadlineService = SessionTimeoutService(
        clock: () => now,
        timeout: const Duration(minutes: 5),
        store: store,
        observeLifecycle: false,
      );
      expect(
        await noDeadlineService.restoreSession(),
        SessionRestoreStatus.missingDeadline,
      );
      noDeadlineService.dispose();

      // Start session and save deadline
      final initialService = SessionTimeoutService(
        clock: () => now,
        timeout: const Duration(minutes: 5),
        store: store,
        observeLifecycle: false,
      );
      await initialService.startSession();
      initialService.dispose();

      // Restart 2m later -> resumes with 3m (180s) remaining
      now = now.add(const Duration(minutes: 2));
      final resumedService = SessionTimeoutService(
        clock: () => now,
        timeout: const Duration(minutes: 5),
        store: store,
        observeLifecycle: false,
      );
      expect(
        await resumedService.restoreSession(),
        SessionRestoreStatus.resumed,
      );
      expect(resumedService.isRunning, isTrue);
      expect(resumedService.remaining, const Duration(minutes: 3));
      resumedService.dispose();

      // Restart 5m later (past 5-minute / 300s deadline) -> expired and store cleared
      now = now.add(const Duration(minutes: 5));
      final expiredService = SessionTimeoutService(
        clock: () => now,
        timeout: const Duration(minutes: 5),
        store: store,
        observeLifecycle: false,
      );
      expect(
        await expiredService.restoreSession(),
        SessionRestoreStatus.expired,
      );
      expect(expiredService.isRunning, isFalse);
      expect(await store.readDeadlineMs(), isNull);
      expiredService.dispose();
    });
  });
}
