// Ruta: lib/core/widgets/task_title.dart
//
// Título de tarea con límite de runas (igual que el backend Go) y widget
// desplegable al pasar el cursor, compartido por Sprint y Kanban.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// Límite de caracteres (runas Unicode) para títulos de tareas. Debe coincidir
/// con `validateTitle` del backend Social (`len([]rune(title)) <= 300`).
const int kTaskTitleMaxLength = 300;

/// Limita el texto a [maxRunes] runas, igual que `len([]rune(...))` en Go.
///
/// A diferencia de `LengthLimitingTextInputFormatter`, cuenta puntos de código
/// Unicode y no clústeres de grafemas, para no aceptar en el cliente títulos
/// que el servidor rechazaría.
class RuneLengthLimitingTextInputFormatter extends TextInputFormatter {
  const RuneLengthLimitingTextInputFormatter(this.maxRunes)
    : assert(maxRunes > 0);

  final int maxRunes;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.runes.length <= maxRunes) return newValue;

    final truncated = String.fromCharCodes(newValue.text.runes.take(maxRunes));
    return TextEditingValue(
      text: truncated,
      selection: newValue.selection.copyWith(
        baseOffset: math.min(newValue.selection.start, truncated.length),
        extentOffset: math.min(newValue.selection.end, truncated.length),
      ),
      composing: !newValue.composing.isCollapsed &&
              truncated.length > newValue.composing.start
          ? TextRange(
              start: newValue.composing.start,
              end: math.min(newValue.composing.end, truncated.length),
            )
          : TextRange.empty,
    );
  }
}

/// Título de tarea que se trunca con ellipsis y, al pasar el cursor, muestra
/// el texto completo en un recuadro rectangular flotante si no cabe.
///
/// Sprint lo usa en una línea (predeterminado) y Kanban en dos líneas.
class ExpandableTaskTitle extends StatefulWidget {
  const ExpandableTaskTitle({
    super.key,
    required this.text,
    this.maxLines = 1,
    this.style,
  }) : assert(maxLines > 0);

  final String text;
  final int maxLines;
  final TextStyle? style;

  @override
  State<ExpandableTaskTitle> createState() => _ExpandableTaskTitleState();
}

class _ExpandableTaskTitleState extends State<ExpandableTaskTitle> {
  final _portalController = OverlayPortalController();
  final _layerLink = LayerLink();
  bool _hovered = false;

  void _setHovered(bool value, bool shouldExpand) {
    if (_hovered == value &&
        (value && shouldExpand) == _portalController.isShowing) {
      return;
    }
    setState(() => _hovered = value);
    if (value && shouldExpand) {
      if (!_portalController.isShowing) _portalController.show();
    } else {
      if (_portalController.isShowing) _portalController.hide();
    }
  }

  @override
  void dispose() {
    if (_portalController.isShowing) _portalController.hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style =
        widget.style ??
        TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: AppColors.text,
          height: 1.25,
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 240.0;
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: widget.maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: maxWidth);
        final isTruncated = painter.didExceedMaxLines;
        painter.dispose();

        return OverlayPortal(
          controller: _portalController,
          overlayChildBuilder: (overlayContext) => Positioned(
            width: math.max(maxWidth + 48, 280),
            child: CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.centerLeft,
              followerAnchor: Alignment.centerLeft,
              offset: const Offset(-6, 0),
              child: IgnorePointer(
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                      boxShadow: AppShadows.card,
                    ),
                    child: Text(widget.text, style: style),
                  ),
                ),
              ),
            ),
          ),
          child: CompositedTransformTarget(
            link: _layerLink,
            child: MouseRegion(
              onEnter: (_) => _setHovered(true, isTruncated),
              onExit: (_) => _setHovered(false, false),
              child: Text(
                widget.text,
                maxLines: widget.maxLines,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ),
        );
      },
    );
  }
}
