import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show WriteBuffer;
import 'package:flutter/services.dart' show DeviceOrientation, rootBundle;
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

import '../core/constants/app_constants.dart';

/// Enrollment capture steps matching the backend 3-pose schema.
enum FacePoseStep {
  front('front', 'Step 1 of 3: Look straight at the camera'),
  slightLeft('left', 'Step 2 of 3: Turn head slightly left'),
  slightRight('right', 'Step 3 of 3: Turn head slightly right');

  const FacePoseStep(this.wireName, this.prompt);

  final String wireName;
  final String prompt;

  bool matchesYaw(double yawDegrees) {
    switch (this) {
      case FacePoseStep.front:
        return yawDegrees.abs() <= 13.0;
      case FacePoseStep.slightLeft:
        return yawDegrees >= 8.0 && yawDegrees <= 28.0;
      case FacePoseStep.slightRight:
        return yawDegrees <= -8.0 && yawDegrees >= -28.0;
    }
  }

  String guidanceForYaw(double yawDegrees) {
    switch (this) {
      case FacePoseStep.front:
        return 'Look straight';
      case FacePoseStep.slightLeft:
        return yawDegrees < 8.0
            ? 'Turn slightly more left'
            : 'Hold slight left pose...';
      case FacePoseStep.slightRight:
        return yawDegrees > -8.0
            ? 'Turn slightly more right'
            : 'Hold slight right pose...';
    }
  }
}

/// Isolate-safe plane descriptor extracted from a [CameraImage].
class RawCameraPlane {
  const RawCameraPlane({
    required this.bytes,
    required this.bytesPerRow,
    this.bytesPerPixel,
  });

  final Uint8List bytes;
  final int bytesPerRow;
  final int? bytesPerPixel;
}

/// Result of inspecting a live camera frame with ML Kit + luminance checks.
class FaceFrameAssessment {
  const FaceFrameAssessment({
    required this.isAcceptable,
    required this.guidance,
    this.face,
    this.rotationDegrees = 0,
    this.noFaceDetected = false,
  });

  final bool isAcceptable;
  final String guidance;
  final Face? face;
  final int rotationDegrees;
  final bool noFaceDetected;
}

/// Single-step active liveness tracker: detects one complete blink
/// (`eyes open -> closed -> open`) before allowing verification capture.
class BlinkLivenessTracker {
  BlinkLivenessTracker();

  bool _sawEyesOpen = false;
  bool _sawEyesClosed = false;
  bool _completed = false;

  bool get isCompleted => _completed;

  void reset() {
    _sawEyesOpen = false;
    _sawEyesClosed = false;
    _completed = false;
  }

  /// Evaluates [face] eye-open probabilities (`open -> closed -> open`) and
  /// returns live guidance text.
  String evaluate(Face face) {
    if (_completed) {
      return 'Blink verified! Hold steady...';
    }

    final left = face.leftEyeOpenProbability;
    final right = face.rightEyeOpenProbability;
    if (left == null || right == null) {
      return 'Look straight so both eyes are visible, then blink once';
    }

    final eyesOpen = left >= 0.55 && right >= 0.55;
    final eyesClosed = left < 0.35 && right < 0.35;

    if (!_sawEyesOpen) {
      if (eyesOpen) {
        _sawEyesOpen = true;
      }
      return 'Look straight and blink once naturally';
    }

    if (!_sawEyesClosed) {
      if (eyesClosed) {
        _sawEyesClosed = true;
        return 'Now open both eyes';
      }
      return 'Blink once naturally';
    }

    if (eyesOpen) {
      _completed = true;
      return 'Blink verified! Capturing...';
    }
    return 'Open both eyes to finish blink';
  }
}

/// On-device face detection, alignment, liveness verification, and
/// MobileFaceNet TFLite embedding extraction (112x112 RGB -> 128-d vector)
/// running TFLite inference and image preprocessing off the UI thread.
class FaceEmbeddingService {
  FaceEmbeddingService();

  static const int inputSize = AppConstants.faceInputSize;
  static const int embeddingDimension = AppConstants.faceEmbeddingDimensions;
  static const double minBrightnessLuma = 28.0;
  static const double minFaceWidthRatio = 0.14;
  static const double maxCenterOffsetRatio = 0.34;

  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;
  FaceDetector? _detector;
  InputImageRotation? _lockedRotation;
  bool _disposed = false;
  bool _isChannelsFirst = true;
  int _inputTensorCount = 2;
  int _outputBatchSize = 2;

  bool get isInitialized =>
      !_disposed &&
      _interpreter != null &&
      _isolateInterpreter != null &&
      _detector != null;

  /// Loads MobileFaceNet, verifies tensor dimensions, creates an off-UI-thread
  /// [IsolateInterpreter], and creates the live ML Kit [FaceDetector].
  Future<void> initialize() async {
    if (_disposed) {
      throw StateError('FaceEmbeddingService has already been disposed.');
    }

    if (_interpreter == null) {
      final data = await rootBundle.load(AppConstants.faceModelAssetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final options = InterpreterOptions()..threads = 2;
      final interpreter = Interpreter.fromBuffer(bytes, options: options);

      final inputTensors = interpreter.getInputTensors();
      final inShape = inputTensors.first.shape;
      final outShape = interpreter.getOutputTensor(0).shape;

      final isNchw = inShape.length == 4 &&
          inShape[1] == 3 &&
          inShape[2] == inputSize &&
          inShape[3] == inputSize;
      final isNhwc = inShape.length == 4 &&
          inShape[1] == inputSize &&
          inShape[2] == inputSize &&
          inShape[3] == 3;

      if ((!isNchw && !isNhwc) ||
          outShape.length != 2 ||
          outShape[0] < 1 ||
          outShape[1] != embeddingDimension) {
        interpreter.close();
        throw StateError(
          'Unexpected MobileFaceNet tensor shapes: input=$inShape, output=$outShape',
        );
      }

      _isChannelsFirst = isNchw;
      _inputTensorCount = inputTensors.length;
      _outputBatchSize = outShape[0];
      _interpreter = interpreter;
      _isolateInterpreter = await IsolateInterpreter.create(
        address: interpreter.address,
      );
    }

    _detector ??= FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true,
        enableLandmarks: true,
        enableTracking: true,
        minFaceSize: 0.15,
        performanceMode: FaceDetectorMode.fast,
      ),
    );
  }

  /// Releases native ML Kit, background isolate, and TFLite resources.
  Future<void> dispose() async {
    _disposed = true;
    await _detector?.close();
    _detector = null;
    await _isolateInterpreter?.close();
    _isolateInterpreter = null;
    _interpreter?.close();
    _interpreter = null;
    _lockedRotation = null;
  }

  /// Detects faces in [cameraImage] and validates brightness, count, and framing.
  Future<FaceFrameAssessment> assessCameraFrame(
    CameraImage cameraImage,
    CameraDescription camera, {
    DeviceOrientation deviceOrientation = DeviceOrientation.portraitUp,
  }) async {
    if (_disposed) {
      return const FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'Camera session closed',
      );
    }

    await initialize();

    final luma = estimateAverageLuma(cameraImage);
    if (luma < minBrightnessLuma) {
      return const FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'More light needed',
      );
    }

    final planes = _extractRawPlanes(cameraImage);
    final primary = _lockedRotation ??
        computeInputImageRotation(
          sensorOrientation: camera.sensorOrientation,
          deviceOrientation: deviceOrientation,
          isFrontCamera: camera.lensDirection == CameraLensDirection.front,
          isIOS: Platform.isIOS,
        );

    final candidates = <InputImageRotation>[
      primary,
      if (_lockedRotation == null)
        ...const [
          InputImageRotation.rotation270deg,
          InputImageRotation.rotation90deg,
          InputImageRotation.rotation0deg,
          InputImageRotation.rotation180deg,
        ].where((r) => r != primary),
    ];

    List<Face> faces = const [];
    InputImageRotation usedRotation = primary;

    for (final rotation in candidates) {
      final inputImage = buildInputImageFromPlanes(
        width: cameraImage.width,
        height: cameraImage.height,
        formatGroup: cameraImage.format.group,
        planes: planes,
        rotation: rotation,
        isAndroid: Platform.isAndroid,
        isIOS: Platform.isIOS,
      );
      if (inputImage == null) {
        return const FaceFrameAssessment(
          isAcceptable: false,
          guidance: 'Unsupported camera format',
        );
      }

      if (_disposed || _detector == null) {
        return const FaceFrameAssessment(
          isAcceptable: false,
          guidance: 'Camera session closed',
        );
      }

      faces = await _detector!.processImage(inputImage);
      usedRotation = rotation;
      if (faces.isNotEmpty) {
        _lockedRotation = rotation;
        break;
      }
    }

    if (faces.isEmpty) {
      _lockedRotation = null;
      return const FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'No face detected',
        noFaceDetected: true,
      );
    }
    if (faces.length > 1) {
      return const FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'Only one face allowed',
      );
    }

    final face = faces.first;
    final rotatedWidth = (usedRotation == InputImageRotation.rotation90deg ||
            usedRotation == InputImageRotation.rotation270deg)
        ? cameraImage.height.toDouble()
        : cameraImage.width.toDouble();
    final rotatedHeight = (usedRotation == InputImageRotation.rotation90deg ||
            usedRotation == InputImageRotation.rotation270deg)
        ? cameraImage.width.toDouble()
        : cameraImage.height.toDouble();

    final widthRatio = face.boundingBox.width / rotatedWidth;
    if (widthRatio < minFaceWidthRatio) {
      return FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'Move closer',
        face: face,
        rotationDegrees: usedRotation.rawValue,
      );
    }

    final dxRatio =
        (face.boundingBox.center.dx - rotatedWidth / 2).abs() / rotatedWidth;
    final dyRatio =
        (face.boundingBox.center.dy - rotatedHeight / 2).abs() / rotatedHeight;
    if (dxRatio > maxCenterOffsetRatio || dyRatio > maxCenterOffsetRatio) {
      return FaceFrameAssessment(
        isAcceptable: false,
        guidance: 'Center your face',
        face: face,
        rotationDegrees: usedRotation.rawValue,
      );
    }

    return FaceFrameAssessment(
      isAcceptable: true,
      guidance: 'Face detected',
      face: face,
      rotationDegrees: usedRotation.rawValue,
    );
  }

  /// Runs image preprocessing (`Isolate.run`) and MobileFaceNet inference
  /// (`IsolateInterpreter`) completely off the UI thread, returning an
  /// L2-normalized 128-d embedding.
  Future<List<double>> extractEmbeddingFromCameraImage(
    CameraImage cameraImage,
    CameraDescription camera,
    Face face, {
    int? rotationDegrees,
  }) async {
    await initialize();
    if (_disposed || _isolateInterpreter == null) {
      throw StateError('FaceEmbeddingService is not initialized.');
    }

    final effectiveRotation =
        rotationDegrees ?? _lockedRotation?.rawValue ?? camera.sensorOrientation;

    final planes = _extractRawPlanes(cameraImage);
    final width = cameraImage.width;
    final height = cameraImage.height;
    final formatGroup = cameraImage.format.group;
    final boxLeft = face.boundingBox.left;
    final boxTop = face.boundingBox.top;
    final boxWidth = face.boundingBox.width;
    final boxHeight = face.boundingBox.height;
    final leftEye = face.landmarks[FaceLandmarkType.leftEye]?.position;
    final rightEye = face.landmarks[FaceLandmarkType.rightEye]?.position;

    final useNchw = _isChannelsFirst;
    final tensorInput = await Isolate.run(() {
      final upright = rawPlanesToUprightImage(
        width: width,
        height: height,
        formatGroup: formatGroup,
        planes: planes,
        rotationDegrees: effectiveRotation,
      );
      if (upright == null) {
        throw StateError('Unsupported camera image format for face extraction.');
      }

      final aligned112 = cropAndAlignFace(
        upright,
        boundingBox: Rect.fromLTWH(boxLeft, boxTop, boxWidth, boxHeight),
        leftEye: leftEye,
        rightEye: rightEye,
      );
      return useNchw
          ? imageToFloatInputNchw112(aligned112)
          : imageToFloatInput112(aligned112);
    });

    if (_disposed || _isolateInterpreter == null) {
      throw StateError('FaceEmbeddingService disposed during inference.');
    }

    final output = List.generate(
      _outputBatchSize,
      (_) => List<double>.filled(embeddingDimension, 0.0),
    );
    if (_inputTensorCount > 1) {
      await _isolateInterpreter!.runForMultipleInputs(
        List<Object>.filled(_inputTensorCount, tensorInput),
        <int, Object>{0: output},
      );
    } else {
      await _isolateInterpreter!.run(tensorInput, output);
    }

    return l2Normalize(output.first);
  }

  /// Computes ML Kit [InputImageRotation] from sensor orientation, device
  /// orientation, platform, and front-camera compensation.
  static InputImageRotation computeInputImageRotation({
    required int sensorOrientation,
    required DeviceOrientation deviceOrientation,
    required bool isFrontCamera,
    required bool isIOS,
  }) {
    if (isIOS) {
      return InputImageRotationValue.fromRawValue(sensorOrientation) ??
          InputImageRotation.rotation0deg;
    }

    final orientationDeg = switch (deviceOrientation) {
      DeviceOrientation.portraitUp => 0,
      DeviceOrientation.landscapeLeft => 90,
      DeviceOrientation.portraitDown => 180,
      DeviceOrientation.landscapeRight => 270,
    };

    final compensated = isFrontCamera
        ? (sensorOrientation + orientationDeg) % 360
        : (sensorOrientation - orientationDeg + 360) % 360;

    return InputImageRotationValue.fromRawValue(compensated) ??
        InputImageRotation.rotation0deg;
  }

  /// Converts camera plane descriptors into a single ML Kit [InputImage],
  /// combining multi-plane NV21/YUV420 buffers properly on Android and using
  /// BGRA8888 on iOS.
  static InputImage? buildInputImageFromPlanes({
    required int width,
    required int height,
    required ImageFormatGroup formatGroup,
    required List<RawCameraPlane> planes,
    required InputImageRotation rotation,
    required bool isAndroid,
    required bool isIOS,
  }) {
    if (planes.isEmpty || width <= 0 || height <= 0) return null;

    if (isAndroid && formatGroup == ImageFormatGroup.nv21) {
      final combined = combineNv21Planes(planes, width: width, height: height);
      final bytesPerRow =
          planes.length == 1 && planes.first.bytesPerRow > 0
              ? planes.first.bytesPerRow
              : width;
      return InputImage.fromBytes(
        bytes: combined,
        metadata: InputImageMetadata(
          size: Size(width.toDouble(), height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: bytesPerRow,
        ),
      );
    }

    if (isAndroid &&
        formatGroup == ImageFormatGroup.yuv420 &&
        planes.length >= 3) {
      final nv21Bytes = _yuv420PlanesToNv21Bytes(planes, width, height);
      return InputImage.fromBytes(
        bytes: nv21Bytes,
        metadata: InputImageMetadata(
          size: Size(width.toDouble(), height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: width,
        ),
      );
    }

    if (isIOS && formatGroup == ImageFormatGroup.bgra8888) {
      final plane = planes.first;
      return InputImage.fromBytes(
        bytes: plane.bytes,
        metadata: InputImageMetadata(
          size: Size(width.toDouble(), height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: plane.bytesPerRow,
        ),
      );
    }

    return null;
  }

  /// Combines one or more NV21 planes into a single NV21 byte buffer and trims
  /// any CameraX trailing padding beyond exact `width * height * 3 / 2`.
  static Uint8List combineNv21Planes(
    List<RawCameraPlane> planes, {
    required int width,
    required int height,
  }) {
    final Uint8List combined;
    if (planes.length == 1) {
      combined = planes.first.bytes;
    } else {
      final allBytes = WriteBuffer();
      for (final plane in planes) {
        allBytes.putUint8List(plane.bytes);
      }
      combined = allBytes.done().buffer.asUint8List();
    }

    final expectedLen = width * height + (width * height ~/ 2);
    if (expectedLen > 0 && combined.length > expectedLen) {
      return Uint8List.sublistView(combined, 0, expectedLen);
    }
    return combined;
  }

  /// Crops [upright] around [boundingBox] with margin, optionally levels the face
  /// using eye landmarks (handling unmirrored or mirrored coordinates), and
  /// resizes to 112x112 RGB.
  static img.Image cropAndAlignFace(
    img.Image upright, {
    required Rect boundingBox,
    math.Point<int>? leftEye,
    math.Point<int>? rightEye,
    int outputSize = inputSize,
  }) {
    final clampedLeft = boundingBox.left.clamp(0.0, upright.width - 1.0);
    final clampedTop = boundingBox.top.clamp(0.0, upright.height - 1.0);
    final clampedRight = boundingBox.right.clamp(1.0, upright.width.toDouble());
    final clampedBottom =
        boundingBox.bottom.clamp(1.0, upright.height.toDouble());

    final centerX = (clampedLeft + clampedRight) / 2.0;
    final centerY = (clampedTop + clampedBottom) / 2.0;
    final baseSide = math.max(
      clampedRight - clampedLeft,
      clampedBottom - clampedTop,
    );
    final cropSide = (baseSide * 1.25).clamp(24.0, upright.width.toDouble());

    double eyeAngleDeg = 0.0;
    if (leftEye != null && rightEye != null) {
      var dx = (leftEye.x - rightEye.x).toDouble();
      var dy = (leftEye.y - rightEye.y).toDouble();
      if (dx < 0) {
        dx = -dx;
        dy = -dy;
      }
      if (dx > 4.0) {
        final angle = math.atan2(dy, dx) * 180.0 / math.pi;
        if (angle.abs() <= 35.0) {
          eyeAngleDeg = angle;
        }
      }
    }

    final preSide = eyeAngleDeg.abs() > 1.5 ? cropSide * 1.45 : cropSide;
    final halfPre = preSide / 2.0;
    final preX = (centerX - halfPre).round().clamp(0, upright.width - 1);
    final preY = (centerY - halfPre).round().clamp(0, upright.height - 1);
    final maxW = upright.width - preX;
    final maxH = upright.height - preY;
    final actualPreW = preSide.round().clamp(1, maxW);
    final actualPreH = preSide.round().clamp(1, maxH);

    var patch = img.copyCrop(
      upright,
      x: preX,
      y: preY,
      width: actualPreW,
      height: actualPreH,
    );

    if (eyeAngleDeg.abs() > 1.5) {
      patch = img.copyRotate(
        patch,
        angle: -eyeAngleDeg,
        interpolation: img.Interpolation.linear,
      );
      final int targetSide = cropSide
          .round()
          .clamp(1, math.min(patch.width, patch.height))
          .toInt();
      final cx = ((patch.width - targetSide) / 2).round();
      final cy = ((patch.height - targetSide) / 2).round();
      patch = img.copyCrop(
        patch,
        x: cx,
        y: cy,
        width: targetSide,
        height: targetSide,
      );
    }

    return img.copyResize(
      patch,
      width: outputSize,
      height: outputSize,
      interpolation: img.Interpolation.linear,
    );
  }

  /// Normalizes a 112x112 RGB image to NHWC `[1, 112, 112, 3]` floats in `[0.0, 1.0]`.
  static List<List<List<List<double>>>> imageToFloatInput112(img.Image face) {
    final rows = List<List<List<double>>>.generate(
      inputSize,
      (y) => List<List<double>>.generate(inputSize, (x) {
        final pixel = face.getPixel(x, y);
        return <double>[
          pixel.r / 255.0,
          pixel.g / 255.0,
          pixel.b / 255.0,
        ];
      }),
    );
    return <List<List<List<double>>>>[rows];
  }

  /// Normalizes a 112x112 RGB image to NCHW `[1, 3, 112, 112]` floats in `[0.0, 1.0]`
  /// as required by the Qualcomm MobileFaceNet TFLite model.
  static List<List<List<List<double>>>> imageToFloatInputNchw112(
    img.Image face,
  ) {
    final rPlane = List<List<double>>.generate(
      inputSize,
      (y) => List<double>.generate(
        inputSize,
        (x) => face.getPixel(x, y).r / 255.0,
      ),
    );
    final gPlane = List<List<double>>.generate(
      inputSize,
      (y) => List<double>.generate(
        inputSize,
        (x) => face.getPixel(x, y).g / 255.0,
      ),
    );
    final bPlane = List<List<double>>.generate(
      inputSize,
      (y) => List<double>.generate(
        inputSize,
        (x) => face.getPixel(x, y).b / 255.0,
      ),
    );
    return <List<List<List<double>>>>[
      <List<List<double>>>[rPlane, gPlane, bPlane],
    ];
  }

  /// Returns an L2-normalized copy of [vector] with unit Euclidean length.
  static List<double> l2Normalize(List<double> vector) {
    double sumSq = 0.0;
    for (final v in vector) {
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    if (norm <= 1e-12) {
      throw ArgumentError('Cannot L2-normalize a zero-norm embedding vector.');
    }
    return vector.map((v) => v / norm).toList(growable: false);
  }

  /// Averages multiple embeddings elementwise and returns the L2-normalized vector.
  static List<double> averageAndNormalizeEmbeddings(List<List<double>> vectors) {
    if (vectors.isEmpty) {
      throw ArgumentError('At least one embedding vector is required.');
    }
    final dim = vectors.first.length;
    if (dim == 0) {
      throw ArgumentError('Embedding dimension must be non-zero.');
    }
    final sum = List<double>.filled(dim, 0.0);
    for (final vec in vectors) {
      if (vec.length != dim) {
        throw ArgumentError('All embeddings must share the same dimension.');
      }
      for (var i = 0; i < dim; i++) {
        sum[i] += vec[i];
      }
    }
    final count = vectors.length.toDouble();
    final avg = sum.map((v) => v / count).toList(growable: false);
    return l2Normalize(avg);
  }

  /// Computes cosine similarity between [a] and [b] in `[-1.0, 1.0]`.
  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.length != b.length || a.isEmpty) {
      throw ArgumentError(
        'Vectors must share the same non-zero dimension (${a.length} vs ${b.length}).',
      );
    }
    double dot = 0.0;
    double normA = 0.0;
    double normB = 0.0;
    for (var i = 0; i < a.length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }
    final denom = math.sqrt(normA) * math.sqrt(normB);
    if (denom <= 1e-12) return 0.0;
    return dot / denom;
  }

  /// Computes mean pairwise cosine similarity across all `(i < j)` pairs.
  static double meanPairwiseCosineSimilarity(List<List<double>> vectors) {
    if (vectors.length < 2) return 1.0;
    double sum = 0.0;
    int pairs = 0;
    for (var i = 0; i < vectors.length; i++) {
      for (var j = i + 1; j < vectors.length; j++) {
        sum += cosineSimilarity(vectors[i], vectors[j]);
        pairs++;
      }
    }
    return pairs == 0 ? 0.0 : sum / pairs;
  }

  /// Estimates average luminance (0..255) by sampling across the frame.
  static double estimateAverageLuma(CameraImage image) {
    if (image.planes.isEmpty) return 0.0;
    if (image.format.group == ImageFormatGroup.bgra8888) {
      final bytes = image.planes.first.bytes;
      double total = 0.0;
      int count = 0;
      for (var i = 0; i + 3 < bytes.length; i += 64) {
        final b = bytes[i];
        final g = bytes[i + 1];
        final r = bytes[i + 2];
        total += 0.299 * r + 0.587 * g + 0.114 * b;
        count++;
      }
      return count == 0 ? 0.0 : total / count;
    }

    final yPlane = image.planes.first;
    final yBytes = yPlane.bytes;
    final rowStride = yPlane.bytesPerRow > 0 ? yPlane.bytesPerRow : image.width;
    double total = 0.0;
    int count = 0;
    for (var y = 0; y < image.height; y += 8) {
      final rowStart = y * rowStride;
      for (var x = 0; x < image.width; x += 8) {
        final idx = rowStart + x;
        if (idx < yBytes.length) {
          total += yBytes[idx];
          count++;
        }
      }
    }
    return count == 0 ? 0.0 : total / count;
  }

  /// Converts a [CameraImage] (`nv21`, `yuv420`, or `bgra8888`) into an upright
  /// RGB [img.Image] rotated clockwise by [rotationDegrees].
  static img.Image? cameraImageToUprightImage(
    CameraImage image, {
    required int rotationDegrees,
  }) {
    return rawPlanesToUprightImage(
      width: image.width,
      height: image.height,
      formatGroup: image.format.group,
      planes: _extractRawPlanes(image),
      rotationDegrees: rotationDegrees,
    );
  }

  /// Isolate-friendly conversion from raw camera plane bytes to upright RGB [img.Image].
  static img.Image? rawPlanesToUprightImage({
    required int width,
    required int height,
    required ImageFormatGroup formatGroup,
    required List<RawCameraPlane> planes,
    required int rotationDegrees,
  }) {
    if (planes.isEmpty) return null;

    final img.Image decoded;
    switch (formatGroup) {
      case ImageFormatGroup.nv21:
        decoded = _nv21PlanesToImage(planes, width, height);
        break;
      case ImageFormatGroup.yuv420:
        decoded = _yuv420PlanesToImage(planes, width, height);
        break;
      case ImageFormatGroup.bgra8888:
        decoded = _bgra8888PlanesToImage(planes.first, width, height);
        break;
      case ImageFormatGroup.jpeg:
      case ImageFormatGroup.unknown:
        return null;
    }

    final normalizedDeg = ((rotationDegrees % 360) + 360) % 360;
    if (normalizedDeg == 0) return decoded;
    return img.copyRotate(decoded, angle: normalizedDeg);
  }

  static List<RawCameraPlane> _extractRawPlanes(CameraImage image) {
    return image.planes
        .map(
          (p) => RawCameraPlane(
            bytes: Uint8List.fromList(p.bytes),
            bytesPerRow: p.bytesPerRow,
            bytesPerPixel: p.bytesPerPixel,
          ),
        )
        .toList(growable: false);
  }

  static Uint8List _yuv420PlanesToNv21Bytes(
    List<RawCameraPlane> planes,
    int width,
    int height,
  ) {
    final out = Uint8List(width * height + (width * height ~/ 2));
    final yPlane = planes[0];
    final uPlane = planes[1];
    final vPlane = planes[2];
    final yRowStride = yPlane.bytesPerRow;
    final uRowStride = uPlane.bytesPerRow;
    final vRowStride = vPlane.bytesPerRow;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    var dstIndex = 0;
    for (var y = 0; y < height; y++) {
      final rowOffset = y * yRowStride;
      for (var x = 0; x < width; x++) {
        out[dstIndex++] = yPlane.bytes[rowOffset + x];
      }
    }

    final uvHeight = height ~/ 2;
    final uvWidth = width ~/ 2;
    for (var y = 0; y < uvHeight; y++) {
      for (var x = 0; x < uvWidth; x++) {
        final vIdx = y * vRowStride + x * vPixelStride;
        final uIdx = y * uRowStride + x * uPixelStride;
        out[dstIndex++] =
            vIdx < vPlane.bytes.length ? vPlane.bytes[vIdx] : 128;
        out[dstIndex++] =
            uIdx < uPlane.bytes.length ? uPlane.bytes[uIdx] : 128;
      }
    }
    return out;
  }

  static img.Image _nv21PlanesToImage(
    List<RawCameraPlane> planes,
    int width,
    int height,
  ) {
    final bytes = combineNv21Planes(planes, width: width, height: height);
    final out = img.Image(width: width, height: height);
    final frameSize = width * height;

    for (var y = 0; y < height; y++) {
      final yRow = y * width;
      final uvRow = frameSize + (y >> 1) * width;
      for (var x = 0; x < width; x++) {
        final yp = bytes[yRow + x];
        final uvIdx = uvRow + (x & ~1);
        final v = (uvIdx < bytes.length ? bytes[uvIdx] : 128) - 128;
        final u = (uvIdx + 1 < bytes.length ? bytes[uvIdx + 1] : 128) - 128;
        _setYuvPixel(out, x, y, yp, u, v);
      }
    }
    return out;
  }

  static img.Image _yuv420PlanesToImage(
    List<RawCameraPlane> planes,
    int width,
    int height,
  ) {
    final yPlane = planes[0];
    final uPlane = planes[1];
    final vPlane = planes[2];
    final out = img.Image(width: width, height: height);

    final yStride = yPlane.bytesPerRow;
    final uStride = uPlane.bytesPerRow;
    final vStride = vPlane.bytesPerRow;
    final uPixel = uPlane.bytesPerPixel ?? 1;
    final vPixel = vPlane.bytesPerPixel ?? 1;

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final yp = yPlane.bytes[y * yStride + x];
        final u = uPlane.bytes[(y >> 1) * uStride + (x >> 1) * uPixel] - 128;
        final v = vPlane.bytes[(y >> 1) * vStride + (x >> 1) * vPixel] - 128;
        _setYuvPixel(out, x, y, yp, u, v);
      }
    }
    return out;
  }

  static img.Image _bgra8888PlanesToImage(
    RawCameraPlane plane,
    int width,
    int height,
  ) {
    final stride = plane.bytesPerRow;
    final bytes = plane.bytes;
    final out = img.Image(width: width, height: height);

    for (var y = 0; y < height; y++) {
      final row = y * stride;
      for (var x = 0; x < width; x++) {
        final idx = row + x * 4;
        final b = bytes[idx];
        final g = bytes[idx + 1];
        final r = bytes[idx + 2];
        out.setPixelRgb(x, y, r, g, b);
      }
    }
    return out;
  }

  static void _setYuvPixel(
    img.Image target,
    int x,
    int y,
    int yp,
    int u,
    int v,
  ) {
    final r = (yp + (1.370705 * v)).round().clamp(0, 255);
    final g = (yp - (0.337633 * u) - (0.698001 * v)).round().clamp(0, 255);
    final b = (yp + (1.732446 * u)).round().clamp(0, 255);
    target.setPixelRgb(x, y, r, g, b);
  }
}
