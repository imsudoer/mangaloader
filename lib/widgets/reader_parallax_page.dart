import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:mangaloader/src/rust/api/page_effects.dart' as rust_effects;

enum ReaderParallaxAxis { horizontal, vertical }

/// Experimental 2.5D page renderer. While a page is turned or scrolled, pixels
/// shift by a few logical pixels according to a low-resolution depth map
/// computed in Rust (trained model when installed, heuristic fallback).
/// The original page image is only sampled; it is never rewritten or stored.
class ReaderParallaxPage extends StatefulWidget {
  const ReaderParallaxPage({
    super.key,
    required this.cacheKey,
    required this.fallback,
    required this.fit,
    required this.pagePosition,
    required this.pageIndex,
    this.pageBytes,
    this.pageUrl,
    this.decodeWidth,
    this.strength = 9.0,
    this.axis = ReaderParallaxAxis.horizontal,
    this.alignment = Alignment.center,
    this.modelsDir,
  });

  final String cacheKey;
  final Widget fallback;
  final BoxFit fit;
  final ValueListenable<double> pagePosition;
  final int pageIndex;
  final Uint8List? pageBytes;
  final String? pageUrl;
  final int? decodeWidth;
  final double strength;
  final ReaderParallaxAxis axis;
  final Alignment alignment;
  final String? modelsDir;

  @override
  State<ReaderParallaxPage> createState() => _ReaderParallaxPageState();
}

class _ReaderParallaxPageState extends State<ReaderParallaxPage> {
  static final Map<String, ui.Image> _depthCache = {};
  static final List<String> _depthCacheOrder = [];
  static const int _depthCacheLimit = 12;
  static Future<ui.FragmentProgram>? _programFuture;

  ui.Image? _pageImage;
  ui.Image? _depthImage;
  ui.FragmentShader? _shader;
  bool _ready = false;
  int _loadToken = 0;
  String? _requestedKey;
  int? _requestedWidth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeLoad();
  }

  @override
  void didUpdateWidget(covariant ReaderParallaxPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey ||
        oldWidget.decodeWidth != widget.decodeWidth ||
        oldWidget.pageUrl != widget.pageUrl ||
        oldWidget.modelsDir != widget.modelsDir ||
        !identical(oldWidget.pageBytes, widget.pageBytes)) {
      _maybeLoad();
    }
  }

  @override
  void dispose() {
    _loadToken++;
    _shader?.dispose();
    _shader = null;
    _pageImage?.dispose();
    _pageImage = null;
    super.dispose();
  }

  void _maybeLoad() {
    final width = widget.decodeWidth;
    if (_requestedKey == widget.cacheKey && _requestedWidth == width) return;
    if (_ready && _pageImage != null && _requestedKey == widget.cacheKey) return;
    _requestedKey = widget.cacheKey;
    _requestedWidth = width;
    final token = ++_loadToken;
    _load(token);
  }

  Future<void> _load(int token) async {
    try {
      final bytes = widget.pageBytes ?? await _loadUrlBytes(widget.pageUrl);
      if (bytes == null || bytes.isEmpty) {
        _resetRequest(token);
        return;
      }
      final programFuture =
          _programFuture ??= ui.FragmentProgram.fromAsset('shaders/parallax.frag');
      final pageImage = await _decodePage(bytes, widget.decodeWidth);
      final depthImage = await _depthFor(widget.cacheKey, bytes, widget.modelsDir);
      final program = await programFuture;
      if (!mounted || token != _loadToken) {
        pageImage.dispose();
        return;
      }
      final shader = program.fragmentShader();
      setState(() {
        _shader?.dispose();
        _shader = shader;
        _pageImage?.dispose();
        _pageImage = pageImage;
        _depthImage = depthImage;
        _ready = true;
      });
    } catch (error) {
      debugPrint('Parallax page unavailable: $error');
      _resetRequest(token);
    }
  }

  void _resetRequest(int token) {
    if (!mounted || token != _loadToken) return;
    setState(() {
      _requestedKey = null;
      _requestedWidth = null;
      _ready = false;
    });
  }

  static Future<Uint8List?> _loadUrlBytes(String? url) async {
    if (url == null || url.isEmpty) return null;
    final file = await DefaultCacheManager().getSingleFile(
      url,
      headers: const {'Referer': 'https://mangalib.org/'},
    );
    return file.readAsBytes();
  }

  static Future<ui.Image> _decodePage(Uint8List bytes, int? targetWidth) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth != null && targetWidth > 0 ? targetWidth : null,
    );
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  static Future<ui.Image> _depthFor(
    String key,
    Uint8List bytes,
    String? modelsDir,
  ) async {
    final cacheKey = '$key|${modelsDir ?? 'heuristic'}';
    final cached = _depthCache[cacheKey];
    if (cached != null) {
      _depthCacheOrder.remove(cacheKey);
      _depthCacheOrder.add(cacheKey);
      return cached;
    }
    final depth = await rust_effects.buildParallaxDepth(
      imageBytes: bytes,
      modelsDir: modelsDir,
    );
    final width = depth.width.toInt();
    final height = depth.height.toInt();
    final pixels = depth.pixels;
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    _depthCache[cacheKey] = image;
    _depthCacheOrder.add(cacheKey);
    while (_depthCacheOrder.length > _depthCacheLimit) {
      final evictedKey = _depthCacheOrder.removeAt(0);
      final evicted = _depthCache.remove(evictedKey);
      if (evicted != null) {
        SchedulerBinding.instance.addPostFrameCallback((_) => evicted.dispose());
      }
    }
    return image;
  }

  @override
  Widget build(BuildContext context) {
    final pageImage = _pageImage;
    final depthImage = _depthImage;
    final shader = _shader;
    if (!_ready || pageImage == null || depthImage == null || shader == null) {
      return widget.fallback;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final natural = Size(
          pageImage.width.toDouble(),
          pageImage.height.toDouble(),
        );
        final size = constraints.constrainSizeAndAttemptToPreserveAspectRatio(natural);
        if (size.isEmpty) return const SizedBox.shrink();
        return SizedBox(
          width: size.width,
          height: size.height,
          child: CustomPaint(
            key: const ValueKey('reader-parallax-canvas'),
            painter: _ParallaxPainter(
              shader: shader,
              image: pageImage,
              depth: depthImage,
              fit: widget.fit,
              alignment: widget.alignment,
              axis: widget.axis,
              pagePosition: widget.pagePosition,
              pageIndex: widget.pageIndex,
              strength: widget.strength,
            ),
            child: const SizedBox.expand(),
          ),
        );
      },
    );
  }
}

class _ParallaxPainter extends CustomPainter {
  _ParallaxPainter({
    required this.shader,
    required this.image,
    required this.depth,
    required this.fit,
    required this.alignment,
    required this.axis,
    required this.pagePosition,
    required this.pageIndex,
    required this.strength,
  }) : super(repaint: pagePosition);

  final ui.FragmentShader shader;
  final ui.Image image;
  final ui.Image depth;
  final BoxFit fit;
  final Alignment alignment;
  final ReaderParallaxAxis axis;
  final ValueListenable<double> pagePosition;
  final int pageIndex;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(fit, imageSize, size);
    final destRect = alignment.inscribe(fitted.destination, Offset.zero & size);
    final progress = (pagePosition.value - pageIndex).clamp(-1.0, 1.0);

    shader.setFloat(0, destRect.left);
    shader.setFloat(1, destRect.top);
    shader.setFloat(2, destRect.width);
    shader.setFloat(3, destRect.height);
    shader.setFloat(4, progress);
    shader.setFloat(5, strength);
    shader.setFloat(6, axis == ReaderParallaxAxis.horizontal ? 1.0 : 0.0);
    shader.setFloat(7, axis == ReaderParallaxAxis.vertical ? 1.0 : 0.0);
    shader.setImageSampler(0, image, filterQuality: FilterQuality.medium);
    shader.setImageSampler(1, depth, filterQuality: FilterQuality.low);

    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = shader,
    );
  }

  @override
  bool shouldRepaint(covariant _ParallaxPainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.depth != depth ||
        oldDelegate.shader != shader ||
        oldDelegate.fit != fit ||
        oldDelegate.alignment != alignment ||
        oldDelegate.axis != axis ||
        oldDelegate.pagePosition != pagePosition ||
        oldDelegate.pageIndex != pageIndex ||
        oldDelegate.strength != strength;
  }
}
