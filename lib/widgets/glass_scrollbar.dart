import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Floating scrollbar with a frosted glass thumb. It stays hidden until the list
/// moves, follows fingers on the thumb and fades out shortly after scrolling stops.
///
/// The thumb and drag handle follow the scroll view that actually dispatched
/// the scroll notifications, so the widget never reads an ambiguous shared
/// [PrimaryScrollController].
///
/// Pass [controller] only when the scroll view is driven programmatically as
/// well; otherwise dragging still works from the position captured through
/// scroll notifications.
class GlassScrollbar extends StatefulWidget {
  const GlassScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.thickness = 7,
    this.edgeInset = 4,
  });

  final Widget child;
  final ScrollController? controller;
  final double thickness;
  final double edgeInset;

  @override
  State<GlassScrollbar> createState() => _GlassScrollbarState();
}

class _GlassScrollbarState extends State<GlassScrollbar> {
  static const double _minThumbLength = 42;
  static const Duration _fadeDuration = Duration(milliseconds: 180);
  static const Duration _hideDelay = Duration(milliseconds: 1100);

  ScrollController? _controller;
  ScrollMetrics? _metrics;
  ScrollPosition? _position;
  Timer? _hideTimer;
  bool _visible = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _bindController(widget.controller);
  }

  void _bindController(ScrollController? controller) {
    if (identical(controller, _controller)) return;
    _controller?.removeListener(_onControllerChanged);
    _controller = controller;
    _controller?.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant GlassScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) {
      _bindController(widget.controller);
      _metrics = null;
      _position = null;
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller?.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    final positions = controller.positions;
    // A shared controller can own several scroll views (for example tabs kept
    // alive by an IndexedStack); reading `.position` there throws.
    if (positions.length != 1) return;
    _position = positions.single;
    _metrics = _position;
    _show();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    _position =
        notification.context?.findAncestorStateOfType<ScrollableState>()?.position;
    _metrics = _position ?? notification.metrics;
    _show();
    return false;
  }

  void _show() {
    _hideTimer?.cancel();
    if (!_visible) {
      setState(() => _visible = true);
    }
    if (!_dragging) {
      _hideTimer = Timer(_hideDelay, () {
        if (mounted) setState(() => _visible = false);
      });
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_hideDelay, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  void _handleDragStart(DragStartDetails details) {
    _hideTimer?.cancel();
    setState(() => _dragging = true);
  }

  void _handleDragUpdate(DragUpdateDetails details, double trackLength, double thumbLength) {
    final position = _position;
    if (position == null || !position.hasPixels) return;
    final range = position.maxScrollExtent;
    if (range <= 0) return;
    final travel = (trackLength - thumbLength).clamp(1.0, double.infinity);
    final next = position.pixels + details.delta.dy / travel * range;
    position.jumpTo(next.clamp(0.0, range));
  }

  void _handleDragEnd(DragEndDetails details) {
    setState(() => _dragging = false);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = dark
        ? Colors.white.withValues(alpha: 0.22)
        : Colors.black.withValues(alpha: 0.16);
    final border = dark
        ? Colors.white.withValues(alpha: 0.38)
        : Colors.black.withValues(alpha: 0.22);

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: Stack(
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_visible,
              child: AnimatedOpacity(
                opacity: _visible ? 1 : 0,
                duration: _fadeDuration,
                curve: Curves.easeOut,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final metrics = _metrics;
                    if (metrics == null ||
                        constraints.maxHeight <= 0 ||
                        metrics.maxScrollExtent <= 0) {
                      return const SizedBox.shrink();
                    }

                    final trackLength = constraints.maxHeight - widget.edgeInset * 2;
                    final contentExtent =
                        metrics.maxScrollExtent + metrics.viewportDimension;
                    final thumbLength = (trackLength *
                            metrics.viewportDimension /
                            contentExtent)
                        .clamp(_minThumbLength, trackLength);
                    final travel = (trackLength - thumbLength).clamp(0.0, double.infinity);
                    final progress = (metrics.pixels / metrics.maxScrollExtent)
                        .clamp(0.0, 1.0);
                    final thumbTop = widget.edgeInset + travel * progress;
                    final thumbWidth = _dragging ? widget.thickness + 2 : widget.thickness;

                    return Stack(
                      children: [
                        Positioned(
                          top: thumbTop,
                          right: widget.edgeInset,
                          width: thumbWidth + 14,
                          height: thumbLength,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragStart: _handleDragStart,
                            onVerticalDragUpdate: (details) =>
                                _handleDragUpdate(details, trackLength, thumbLength),
                            onVerticalDragEnd: _handleDragEnd,
                            onVerticalDragCancel: _scheduleHide,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Container(
                                width: thumbWidth,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.28),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: BackdropFilter(
                                    filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: fill,
                                        border: Border.all(color: border, width: 0.8),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}