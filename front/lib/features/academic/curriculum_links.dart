/// Hilos de prerrequisitos de la malla curricular.
///
/// Cada tarjeta de ramo tiene un conector (●) en su borde derecho: al
/// arrastrarlo hasta otro ramo, ese otro ramo pasa a requerir el primero.
/// Los vínculos se dibujan como hilos (curvas con flecha) sobre la malla, del
/// ramo requisito al ramo que depende de él.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'academic_models.dart';

/// Diámetro del conector que se arrastra.
const double kLinkKnobSize = 18;

/// Margen derecho que se reserva a cada tarjeta: el conector queda montado
/// sobre su borde (mitad dentro, mitad fuera).
const double kLinkKnobGutter = kLinkKnobSize / 2;

/// Distancia (px) a la que un toque se considera "sobre" un hilo.
const double _kLineHitTolerance = 8;

// ---------------------------------------------------------------------------
// Registro de tarjetas montadas
// ---------------------------------------------------------------------------

/// Geometría de una tarjeta en coordenadas del lienzo de hilos.
class LinkAnchorGeometry {
  const LinkAnchorGeometry({required this.rect, required this.clip});

  /// Rect completo de la tarjeta (incluye el margen del conector).
  final Rect rect;

  /// Zona visible de la columna que la contiene (la lista vertical).
  final Rect clip;

  /// Parte de la tarjeta efectivamente visible (sin el margen del conector).
  Rect get visibleCard {
    final card = Rect.fromLTRB(
      rect.left,
      rect.top,
      rect.right - kLinkKnobGutter,
      rect.bottom,
    );
    return card.intersect(clip);
  }

  bool get isVisible => visibleCard.width > 0 && visibleCard.height > 0;

  double _clampY(double y) {
    if (clip.height <= 8) return y;
    return y.clamp(clip.top + 4, clip.bottom - 4);
  }

  /// Centro del conector (origen de los hilos que salen de este ramo).
  Offset get outPort =>
      Offset(rect.right - kLinkKnobGutter, _clampY(rect.center.dy));

  /// Llegada por la izquierda (hilos que vienen de otra columna).
  Offset get inPortLeft => Offset(rect.left, _clampY(rect.center.dy));

  /// Llegada por la derecha (hilos entre ramos de la misma columna).
  Offset get inPortRight =>
      Offset(rect.right - kLinkKnobGutter, _clampY(rect.center.dy));
}

/// Tarjetas montadas (id de ramo → anclaje) para ubicar los extremos de cada
/// hilo sin usar GlobalKeys (un id repetido no rompe el árbol).
class LinkAnchorRegistry {
  final Map<String, _LinkAnchorState> _anchors = {};

  Iterable<String> get ids => _anchors.keys;

  void _register(String id, _LinkAnchorState state) => _anchors[id] = state;

  void _unregister(String id, _LinkAnchorState state) {
    if (identical(_anchors[id], state)) _anchors.remove(id);
  }

  /// Geometría de la tarjeta [id] relativa a [canvas], o null si no está
  /// montada (p. ej. una columna aún no construida en la lista horizontal).
  LinkAnchorGeometry? geometryOf(String id, RenderBox canvas) {
    final state = _anchors[id];
    if (state == null || !state.mounted) return null;
    final box = state.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final rect = box.localToGlobal(Offset.zero, ancestor: canvas) & box.size;
    var clip = Offset.zero & canvas.size;
    final scrollBox = state._scrollable?.context.findRenderObject();
    if (scrollBox is RenderBox && scrollBox.attached && scrollBox.hasSize) {
      final column =
          scrollBox.localToGlobal(Offset.zero, ancestor: canvas) &
          scrollBox.size;
      clip = clip.intersect(column);
    }
    return LinkAnchorGeometry(rect: rect, clip: clip);
  }

  /// Ramo cuya tarjeta visible contiene [point] (coordenadas del lienzo).
  String? idAt(Offset point, RenderBox canvas, {String? excluding}) {
    for (final id in _anchors.keys) {
      if (id == excluding) continue;
      final g = geometryOf(id, canvas);
      if (g != null && g.isVisible && g.visibleCard.contains(point)) return id;
    }
    return null;
  }
}

/// Marca una tarjeta de ramo como extremo posible de un hilo.
class LinkAnchor extends StatefulWidget {
  const LinkAnchor({
    super.key,
    required this.id,
    required this.registry,
    required this.child,
  });

  final String id;
  final LinkAnchorRegistry registry;
  final Widget child;

  @override
  State<LinkAnchor> createState() => _LinkAnchorState();
}

class _LinkAnchorState extends State<LinkAnchor> {
  ScrollableState? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.registry._register(widget.id, this);
  }

  @override
  void didUpdateWidget(LinkAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.registry != widget.registry) {
      oldWidget.registry._unregister(oldWidget.id, this);
      widget.registry._register(widget.id, this);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
  }

  // Un elemento desactivado sigue vivo hasta el fin del frame (después del
  // paint): se saca del registro ya al desactivarse.
  @override
  void deactivate() {
    widget.registry._unregister(widget.id, this);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.registry._register(widget.id, this);
  }

  @override
  void dispose() {
    widget.registry._unregister(widget.id, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ---------------------------------------------------------------------------
// Conector arrastrable
// ---------------------------------------------------------------------------

/// Conector (●) que se arrastra hasta otro ramo. Gana el gesto apenas se
/// toca, así el arrastre no desplaza la malla.
class LinkKnob extends StatelessWidget {
  const LinkKnob({
    super.key,
    required this.active,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
  });

  /// Se está arrastrando un hilo desde este conector.
  final bool active;
  final ValueChanged<Offset> onStart;
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onEnd;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Conector de requisito: arrástralo hasta otro ramo',
      child: MouseRegion(
        cursor: active ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            _ImmediateDragRecognizer:
                GestureRecognizerFactoryWithHandlers<_ImmediateDragRecognizer>(
                  () => _ImmediateDragRecognizer(debugOwner: this),
                  (r) => r
                    ..onStart = onStart
                    ..onUpdate = onUpdate
                    ..onEnd = onEnd
                    ..onCancel = onCancel,
                ),
          },
          child: Container(
            width: kLinkKnobSize,
            height: kLinkKnobSize,
            decoration: BoxDecoration(
              color: active ? AppColors.accentYellow : AppColors.surface,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.outline, width: 2),
              boxShadow: [AppShadows.hard2],
            ),
            alignment: Alignment.center,
            child: Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: AppColors.accentBlue,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reconocedor que acepta el gesto en el pointer-down (le gana al scroll
/// horizontal y al vertical de las columnas) y reporta posiciones globales.
class _ImmediateDragRecognizer extends OneSequenceGestureRecognizer {
  _ImmediateDragRecognizer({super.debugOwner});

  ValueChanged<Offset>? onStart;
  ValueChanged<Offset>? onUpdate;
  VoidCallback? onEnd;
  VoidCallback? onCancel;

  int? _pointer;
  Offset? _downPosition;
  bool _accepted = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _pointer == null &&
      event.buttons == kPrimaryButton &&
      super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _downPosition = event.position;
    resolve(GestureDisposition.accepted);
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer || _accepted) return;
    _accepted = true;
    final down = _downPosition;
    if (down != null) invokeCallback('onStart', () => onStart?.call(down));
  }

  @override
  void rejectGesture(int pointer) {
    stopTrackingPointer(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      if (_accepted) {
        invokeCallback('onUpdate', () => onUpdate?.call(event.position));
      }
    } else if (event is PointerUpEvent) {
      if (_accepted) invokeCallback('onEnd', () => onEnd?.call());
      stopTrackingPointer(event.pointer);
    } else if (event is PointerCancelEvent) {
      if (_accepted) invokeCallback('onCancel', () => onCancel?.call());
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointer = null;
    _downPosition = null;
    _accepted = false;
  }

  @override
  String get debugDescription => 'prerequisite link drag';
}

// ---------------------------------------------------------------------------
// Estado del arrastre y pintado de hilos
// ---------------------------------------------------------------------------

/// Hilo en construcción: sale de [fromId] y sigue al puntero.
class LinkDrag {
  const LinkDrag({
    required this.fromId,
    required this.pointer,
    this.targetId,
    this.targetValid = false,
  });

  final String fromId;

  /// Posición del puntero en coordenadas del lienzo.
  final Offset pointer;

  /// Ramo bajo el puntero (destino si se suelta aquí).
  final String? targetId;

  /// Si soltar sobre [targetId] crearía un vínculo válido.
  final bool targetValid;
}

class _PaintedLink {
  _PaintedLink(this.link, this.samples);
  final AcademicPrerequisite link;
  final List<Offset> samples;
}

/// Dibuja los hilos de prerrequisitos y el hilo que se está arrastrando.
class PrerequisiteLinksPainter extends CustomPainter {
  PrerequisiteLinksPainter({
    required this.links,
    required this.approvedIds,
    required this.registry,
    required this.canvasKey,
    required this.drag,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final List<AcademicPrerequisite> links;

  /// Ramos aprobados: su hilo de salida se pinta como "cumplido".
  final Set<String> approvedIds;
  final LinkAnchorRegistry registry;
  final GlobalKey canvasKey;
  final ValueNotifier<LinkDrag?> drag;

  final List<_PaintedLink> _painted = [];
  final List<Rect> _cardRects = [];

  RenderBox? get _canvas {
    final box = canvasKey.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _painted.clear();
    _cardRects.clear();
    final canvasBox = _canvas;
    if (canvasBox == null) return;

    final geometries = <String, LinkAnchorGeometry>{};
    for (final id in registry.ids) {
      final g = registry.geometryOf(id, canvasBox);
      if (g == null) continue;
      geometries[id] = g;
      if (g.isVisible) _cardRects.add(g.visibleCard);
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final current = drag.value;
    for (final link in links) {
      final from = geometries[link.requiredSubjectId];
      final to = geometries[link.subjectId];
      if (from == null || to == null) continue;
      final path = _linkCurve(from, to);
      final fulfilled = approvedIds.contains(link.requiredSubjectId);
      final highlighted =
          current != null &&
          (current.fromId == link.requiredSubjectId ||
              current.fromId == link.subjectId);
      _drawThread(
        canvas,
        path,
        fulfilled ? AppColors.success : AppColors.accentBlue,
        emphasize: highlighted,
      );
      _painted.add(_PaintedLink(link, path.samples));
    }

    if (current != null) {
      final from = geometries[current.fromId];
      final target = current.targetId == null
          ? null
          : geometries[current.targetId!];
      if (target != null && target.isVisible) {
        _drawTargetHighlight(canvas, target.visibleCard, current.targetValid);
      }
      if (from != null) {
        final start = from.outPort;
        final end = target != null && current.targetValid
            ? _arrivalFor(from, target)
            : current.pointer;
        final curve = _Curve.between(start, end, sameColumn: false);
        _drawThread(
          canvas,
          curve,
          current.targetId != null && !current.targetValid
              ? AppColors.error
              : AppColors.accentYellow,
          emphasize: true,
          arrow: target != null && current.targetValid,
        );
      }
    }
    canvas.restore();
  }

  /// Hilo bajo [position] (fuera de las tarjetas, para no tapar sus botones).
  AcademicPrerequisite? linkAt(Offset position) {
    if (drag.value != null) return null;
    for (final r in _cardRects) {
      if (r.contains(position)) return null;
    }
    AcademicPrerequisite? best;
    var bestDistance = _kLineHitTolerance;
    for (final p in _painted) {
      for (var i = 0; i < p.samples.length - 1; i++) {
        final d = _distanceToSegment(position, p.samples[i], p.samples[i + 1]);
        if (d <= bestDistance) {
          bestDistance = d;
          best = p.link;
        }
      }
    }
    return best;
  }

  @override
  bool? hitTest(Offset position) => linkAt(position) != null;

  @override
  bool shouldRepaint(PrerequisiteLinksPainter oldDelegate) => true;

  // -- Geometría ------------------------------------------------------------

  static bool _sameColumn(LinkAnchorGeometry a, LinkAnchorGeometry b) =>
      (a.rect.left - b.rect.left).abs() < 1;

  static Offset _arrivalFor(LinkAnchorGeometry from, LinkAnchorGeometry to) {
    if (_sameColumn(from, to)) return to.inPortRight;
    // Un requisito en una columna a la derecha llega igual por la izquierda:
    // la curva da la vuelta y se lee como "dependencia hacia atrás".
    return to.inPortLeft;
  }

  static _Curve _linkCurve(LinkAnchorGeometry from, LinkAnchorGeometry to) {
    final same = _sameColumn(from, to);
    return _Curve.between(
      from.outPort,
      _arrivalFor(from, to),
      sameColumn: same,
    );
  }

  // -- Dibujo ---------------------------------------------------------------

  void _drawThread(
    Canvas canvas,
    _Curve curve,
    Color color, {
    bool emphasize = false,
    bool arrow = true,
  }) {
    final path = curve.path;
    final width = emphasize ? 3.5 : 2.5;

    // Sombra dura desplazada (sin desenfoque), como el resto de la UI.
    canvas.save();
    canvas.translate(2, 2);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width + 2.5
        ..strokeCap = StrokeCap.round
        ..color = AppColors.shadow.withValues(alpha: 0.35),
    );
    canvas.restore();

    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width + 3
        ..strokeCap = StrokeCap.round
        ..color = AppColors.outline,
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..color = color,
    );

    // Nudo de salida.
    canvas.drawCircle(curve.start, 4.5, Paint()..color = AppColors.outline);
    canvas.drawCircle(curve.start, 2.5, Paint()..color = color);

    if (arrow) _drawArrow(canvas, curve, color);
  }

  void _drawArrow(Canvas canvas, _Curve curve, Color color) {
    final tip = curve.end;
    var dir = curve.end - curve.c2;
    if (dir.distance < 0.001) dir = curve.end - curve.start;
    if (dir.distance < 0.001) return;
    final unit = dir / dir.distance;
    final normal = Offset(-unit.dy, unit.dx);
    const length = 11.0;
    const half = 6.0;
    final base = tip - unit * length;
    final head = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(base.dx + normal.dx * half, base.dy + normal.dy * half)
      ..lineTo(base.dx - normal.dx * half, base.dy - normal.dy * half)
      ..close();
    canvas.drawPath(head, Paint()..color = color);
    canvas.drawPath(
      head,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.miter
        ..color = AppColors.outline,
    );
  }

  void _drawTargetHighlight(Canvas canvas, Rect rect, bool valid) {
    final r = rect.deflate(1.5);
    canvas.drawRect(
      r,
      Paint()
        ..color = (valid ? AppColors.accentYellow : AppColors.error).withValues(
          alpha: 0.18,
        ),
    );
    canvas.drawRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = valid ? AppColors.accentYellow : AppColors.error,
    );
  }

  static double _distanceToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }
}

/// Curva cúbica de un hilo.
class _Curve {
  _Curve(this.start, this.c1, this.c2, this.end);

  /// Sale horizontal hacia la derecha y llega horizontal al destino. Entre
  /// ramos de la misma columna la curva se abre hacia la derecha.
  factory _Curve.between(Offset start, Offset end, {required bool sameColumn}) {
    if (sameColumn) {
      final bulge = math.max(42.0, (end.dy - start.dy).abs() * 0.35);
      return _Curve(
        start,
        start + Offset(bulge, 0),
        end + Offset(bulge, 0),
        end,
      );
    }
    final dx = math.max(40.0, (end.dx - start.dx).abs() * 0.45);
    return _Curve(start, start + Offset(dx, 0), end - Offset(dx, 0), end);
  }

  final Offset start;
  final Offset c1;
  final Offset c2;
  final Offset end;

  Path get path => Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);

  Offset at(double t) {
    final u = 1 - t;
    return start * (u * u * u) +
        c1 * (3 * u * u * t) +
        c2 * (3 * u * t * t) +
        end * (t * t * t);
  }

  List<Offset> get samples => [for (var i = 0; i <= 32; i++) at(i / 32)];
}
