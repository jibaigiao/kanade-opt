import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../src/renderer/glass_snapshot_render_root.dart';

/// A page snapshot that keeps premium glass aligned with its shape and content.
///
/// SnapshotWidget rasterizes in local coordinates. Premium glass must use that
/// same origin instead of including an ancestor route's screen translation.
class GlassSnapshot extends StatelessWidget {
  /// Creates a glass-aware snapshot, controlled like Flutter's SnapshotWidget.
  const GlassSnapshot({
    super.key,
    required this.controller,
    this.mode = SnapshotMode.permissive,
    this.autoresize = true,
    required this.child,
  });

  /// Controls snapshot capture and release.
  final SnapshotController controller;

  /// How unsupported platform views are handled.
  final SnapshotMode mode;

  /// Whether resizing the page refreshes its snapshot.
  final bool autoresize;

  /// The complete page, including the backdrop behind its glass surfaces.
  final Widget child;

  @override
  Widget build(BuildContext context) => _SnapshotRoot(
        controller: controller,
        child: SnapshotWidget(
          controller: controller,
          mode: mode,
          autoresize: autoresize,
          painter: const _UnscaledSnapshotPainter(),
          child: child,
        ),
      );
}

/// Draws 1:1 page snapshots with [FilterQuality.low] instead of Flutter's
/// default [FilterQuality.medium], avoiding a 6-pass mipmap generation blit on
/// Impeller when capturing full-screen surfaces.
class _UnscaledSnapshotPainter implements SnapshotPainter {
  const _UnscaledSnapshotPainter();

  @override
  void addListener(ui.VoidCallback listener) {}

  @override
  void removeListener(ui.VoidCallback listener) {}

  @override
  void dispose() {}

  @override
  bool get hasListeners => false;

  @override
  void notifyListeners() {}

  @override
  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    PaintingContextCallback painter,
  ) {
    painter(context, offset);
  }

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double pixelRatio,
  ) {
    final src = Rect.fromLTWH(0, 0, sourceSize.width, sourceSize.height);
    final dst = offset & size;
    context.canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(covariant _UnscaledSnapshotPainter oldPainter) => false;
}

class _SnapshotRoot extends SingleChildRenderObjectWidget {
  const _SnapshotRoot({required this.controller, required super.child});

  final SnapshotController controller;

  @override
  RenderGlassSnapshotRoot createRenderObject(BuildContext context) =>
      RenderGlassSnapshotRoot(controller: controller);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderGlassSnapshotRoot renderObject,
  ) {
    renderObject.controller = controller;
  }
}
