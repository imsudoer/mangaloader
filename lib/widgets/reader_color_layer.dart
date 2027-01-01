import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mangaloader/services/coloring_service.dart';
import 'package:mangaloader/src/rust/api/coloring.dart' as rust_coloring;

/// Draws a cached colorized page on top of the unchanged original page. The
/// intensity slider blends the two layers, so changing intensity never requires
/// recoloring cached pages.
class ReaderColorLayer extends ConsumerStatefulWidget {
  const ReaderColorLayer({
    super.key,
    required this.sourceKey,
    required this.enabled,
    required this.intensity,
    required this.palette,
    required this.fit,
    required this.child,
    this.pageBytes,
    this.loadBytes,
    this.alignment = Alignment.center,
    this.cacheWidth,
    this.cacheHeightCap,
  });

  final String sourceKey;
  final bool enabled;
  final double intensity;
  final List<rust_coloring.PaletteColor>? palette;
  final BoxFit fit;
  final Widget child;
  final Uint8List? pageBytes;
  final Future<Uint8List?> Function()? loadBytes;
  final Alignment alignment;
  final int? cacheWidth;
  final int? cacheHeightCap;

  @override
  ConsumerState<ReaderColorLayer> createState() => _ReaderColorLayerState();
}

class _ReaderColorLayerState extends ConsumerState<ReaderColorLayer> {
  Uint8List? _colored;
  String? _coloredKey;
  String? _requestKey;
  int _revision = -1;
  int _token = 0;

  Future<void> _load(
    int token,
    String key,
    List<rust_coloring.PaletteColor> palette,
  ) async {
    try {
      Uint8List? source = widget.pageBytes;
      if (source == null || source.isEmpty) {
        source = await widget.loadBytes?.call();
      }
      if (!mounted || token != _token) return;
      if (source == null || source.isEmpty) {
        if (_colored != null || _coloredKey != null) {
          setState(() {
            _colored = null;
            _coloredKey = null;
          });
        }
        return;
      }
      final colored = await ref
          .read(coloringServiceProvider)
          .readCached(pageBytes: source, palette: palette);
      if (!mounted || token != _token) return;
      if (_coloredKey != key || _colored != colored) {
        setState(() {
          _colored = colored;
          _coloredKey = key;
        });
      }
    } catch (_) {
      if (!mounted || token != _token) return;
      if (_colored != null || _coloredKey != null) {
        setState(() {
          _colored = null;
          _coloredKey = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    if (!widget.enabled || palette == null || widget.intensity <= 0.001) {
      _requestKey = null;
      _revision = -1;
      return widget.child;
    }
    final revision = ref.watch(
      coloringServiceProvider.select((service) => service.revision),
    );
    final paletteKey = palette
        .map((color) => '${color.r},${color.g},${color.b}')
        .join(';');
    final requestKey = '${widget.sourceKey}|$paletteKey';
    if (_requestKey != requestKey || _revision != revision) {
      _requestKey = requestKey;
      _revision = revision;
      final token = ++_token;
      unawaited(_load(token, requestKey, palette));
    }

    final colored = _coloredKey == requestKey ? _colored : null;
    if (colored == null) return widget.child;
    ImageProvider provider = MemoryImage(colored);
    if (widget.cacheWidth != null) {
      provider = ResizeImage(
        provider,
        width: widget.cacheWidth,
        height: widget.cacheHeightCap,
        policy: ResizeImagePolicy.fit,
      );
    }
    return Stack(
      fit: StackFit.passthrough,
      alignment: widget.alignment,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: widget.intensity.clamp(0.0, 1.0),
              child: Image(
                image: provider,
                fit: widget.fit,
                alignment: widget.alignment,
                filterQuality: FilterQuality.high,
                gaplessPlayback: true,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
