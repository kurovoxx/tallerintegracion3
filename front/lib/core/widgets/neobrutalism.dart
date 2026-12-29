// Ruta: lib/core/widgets/neobrutalism.dart
//
// Catálogo canónico de componentes neobrutalistas de Sigma Academy.
// Ver .skills/flutter_neobrutalism_ui.md (sección 4) para las reglas de uso:
// sombras duras con blurRadius 0, bordes de tinta, radios 0 (chips 4-6) y
// microinteracciones mecánicas de hundimiento.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

// ---------------------------------------------------------------------------
// Responsividad
// ---------------------------------------------------------------------------

enum AppBreakpoint { compact, medium, expanded }

extension AppBreakpointContext on BuildContext {
  double get _width => MediaQuery.sizeOf(this).width;

  AppBreakpoint get breakpoint {
    if (_width < AppDimens.breakpointCompact) return AppBreakpoint.compact;
    if (_width <= AppDimens.breakpointMedium) return AppBreakpoint.medium;
    return AppBreakpoint.expanded;
  }

  bool get isCompact => breakpoint == AppBreakpoint.compact;
  bool get isMedium => breakpoint == AppBreakpoint.medium;
  bool get isExpanded => breakpoint == AppBreakpoint.expanded;
  bool get isDesktop => breakpoint == AppBreakpoint.expanded;

  /// Celular acostado: ancho de tablet, pero con muy poco alto.
  bool get isShort =>
      MediaQuery.sizeOf(this).height < AppDimens.breakpointShort;

  /// En el celular, parado o acostado, se desplaza la página (o el diálogo)
  /// completa: con partes fijas o listas con scroll propio, el contenido casi
  /// no tendría lugar.
  bool get scrollsWholePage => isCompact || isShort;

  /// Celular con el teclado abierto y casi sin alto libre: las barras y
  /// pestañas se esconden para que se vea lo que se escribe.
  bool get keyboardLeavesNoRoom {
    final keyboard = MediaQuery.viewInsetsOf(this).bottom;
    return keyboard > 0 &&
        scrollsWholePage &&
        MediaQuery.sizeOf(this).height - keyboard < 400;
  }

  /// Texto ampliado desde los ajustes del sistema: lo que comparte fila en
  /// tamaño normal pasa a repartirse en varias.
  bool get hasLargeText => MediaQuery.textScalerOf(this).scale(1) > 1.3;
}

// ---------------------------------------------------------------------------
// Layout
// ---------------------------------------------------------------------------

/// Centra y limita el ancho del contenido en pantallas expandidas para evitar
/// que tablas y textos se desparramen en monitores ultra-wide (4K/1440p).
class MaxWidthContainer extends StatelessWidget {
  const MaxWidthContainer({
    super.key,
    required this.child,
    this.maxWidth = AppDimens.contentMaxWidth,
    this.padding = const EdgeInsets.all(AppDimens.spaceXl),
    this.alignment = Alignment.topCenter,
  });

  final Widget child;
  final double maxWidth;
  final EdgeInsetsGeometry padding;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Página de cabecera + lista. En el celular la cabecera se desplaza junto con
/// la lista, para que esta pueda usar toda la pantalla; en las demás queda fija
/// arriba. Los estados de carga, vacío y error se entregan como
/// `SliverFillRemaining(hasScrollBody: false)`.
class HeaderListPage extends StatelessWidget {
  const HeaderListPage({
    super.key,
    required this.header,
    required this.sliver,
    required this.padding,
    this.maxWidth = AppDimens.contentMaxWidth,
  });

  final Widget header;
  final Widget sliver;
  final EdgeInsets padding;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    // La cabecera (hero incluido) siempre se desplaza con la lista, igual que
    // en la calculadora de notas; nunca queda fija sobre el contenido. El
    // scroll ocupa todo el ancho disponible (barra al borde derecho) y cada
    // sliver centra su contenido dentro de [maxWidth].
    Widget centered(Widget content) {
      return SliverLayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.crossAxisExtent;
          final extra = available > maxWidth ? (available - maxWidth) / 2 : 0.0;
          if (extra == 0) return content;
          return SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: extra),
            sliver: content,
          );
        },
      );
    }

    return CustomScrollView(
      physics: const BouncingScrollPhysics(),
      slivers: <Widget>[
        centered(
          SliverPadding(
            padding: padding.copyWith(bottom: 0),
            sliver: SliverToBoxAdapter(child: header),
          ),
        ),
        centered(
          SliverPadding(padding: padding.copyWith(top: 0), sliver: sliver),
        ),
      ],
    );
  }
}

/// Tarjetas de datos en columnas iguales. En compacto caben todas las que
/// midan al menos [minTileWidth] y la última fila se estira, sin dejar media
/// pantalla vacía; en pantallas anchas cada tarjeta conserva su propio ancho.
class NeobrutalistTileGrid extends StatelessWidget {
  const NeobrutalistTileGrid({
    super.key,
    required this.children,
    this.minTileWidth = 124,
    this.columns,
    this.spacing = AppDimens.spaceMd,
    this.runSpacing = AppDimens.spaceMd,
  });

  final List<Widget> children;
  final double minTileWidth;

  /// Columnas fijas en compacto, para contenido que se achica por sí solo.
  final int? columns;
  final double spacing;
  final double runSpacing;

  @override
  Widget build(BuildContext context) {
    if (!context.isCompact) {
      return Wrap(spacing: spacing, runSpacing: runSpacing, children: children);
    }
    // Con texto ampliado cada tarjeta necesita más ancho.
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = AppDimens.spaceMd;
        final columns =
            this.columns ??
            math.max(
              1,
              (constraints.maxWidth + gap) ~/ (minTileWidth * scale + gap),
            );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (var i = 0; i < children.length; i += columns) ...<Widget>[
              if (i > 0) const SizedBox(height: gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (
                      var j = i;
                      j < math.min(i + columns, children.length);
                      j++
                    ) ...<Widget>[
                      if (j > i) const SizedBox(width: gap),
                      Expanded(child: children[j]),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Área interactiva de escritorio con cursor de click explícito.
class ClickCursor extends StatelessWidget {
  const ClickCursor({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      child: child,
    );
  }
}

// ---------------------------------------------------------------------------
// Botones
// ---------------------------------------------------------------------------

enum NeobrutalistButtonVariant { primary, secondary, accent, info, danger }

/// Borde de un botón: en Sigma siempre la tinta; en UCT los botones rellenos
/// usan su propio color (sin contorno visible) y el secundario un trazo suave.
Color _variantBorder(NeobrutalistButtonVariant variant, Color background) {
  if (!AppThemeController.isUct) return AppColors.border;
  return variant == NeobrutalistButtonVariant.secondary
      ? AppColors.outline
      : background;
}

class _ButtonPalette {
  const _ButtonPalette({required this.background, required this.foreground});

  final Color background;
  final Color foreground;
}

/// Botón con microinteracción mecánica: al presionar se traslada hacia su
/// sombra (`Offset(3,3) -> Offset(0,0)`) y la sombra desaparece; al soltar
/// recupera su altura. El foco por teclado invierte los colores.
class NeobrutalistButton extends StatefulWidget {
  const NeobrutalistButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.leading,
    this.trailing,
    this.variant = NeobrutalistButtonVariant.primary,
    this.expand = false,
    this.borderWidth = AppDimens.borderWidth,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppDimens.spaceLg,
      vertical: AppDimens.spaceMd,
    ),
    this.focusNode,
    this.semanticLabel,
    this.selected,
    this.labelLines = 1,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final NeobrutalistButtonVariant variant;
  final bool expand;
  final double borderWidth;
  final EdgeInsetsGeometry padding;
  final FocusNode? focusNode;
  final String? semanticLabel;

  /// Solo para pestañas: anuncia cuál está activa sin depender del color.
  final bool? selected;

  /// Líneas de la etiqueta. Con 1 (acciones) se achica si no cabe; con más
  /// (nombres de cursos, grupos o repositorios) baja de línea y se mantiene
  /// legible.
  final int labelLines;

  @override
  State<NeobrutalistButton> createState() => _NeobrutalistButtonState();
}

/// Tipografía de la etiqueta; [NeobrutalistButtonGroup] la usa para medirla.
const TextStyle _buttonLabelStyle = TextStyle(
  fontSize: 13,
  fontWeight: FontWeight.w900,
  letterSpacing: 0.5,
);

class _NeobrutalistButtonState extends State<NeobrutalistButton> {
  bool _pressed = false;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null;

  _ButtonPalette get _palette {
    switch (widget.variant) {
      case NeobrutalistButtonVariant.primary:
        return _ButtonPalette(
          background: AppColors.primary,
          foreground: AppColors.onPrimary,
        );
      case NeobrutalistButtonVariant.secondary:
        return _ButtonPalette(
          background: AppColors.surface,
          foreground: AppThemeController.isUct
              ? AppColors.border
              : AppColors.text,
        );
      case NeobrutalistButtonVariant.accent:
        return _ButtonPalette(
          background: AppColors.accentYellow,
          foreground: AppColors.onAccent,
        );
      case NeobrutalistButtonVariant.info:
        return _ButtonPalette(
          background: AppColors.accentBlueDeep,
          foreground: AppColors.onPrimary,
        );
      case NeobrutalistButtonVariant.danger:
        return _ButtonPalette(
          background: AppColors.errorDeep,
          foreground: AppColors.onPrimary,
        );
    }
  }

  void _setPressed(bool value) {
    if (!_enabled || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = _palette;
    final background = !_enabled
        ? AppColors.surfaceLow
        : (_focused ? palette.foreground : palette.background);
    final foreground = !_enabled
        ? AppColors.muted
        : (_focused ? palette.background : palette.foreground);
    final borderColor = !_enabled
        ? AppColors.muted
        : _variantBorder(widget.variant, palette.background);
    final pressed = _pressed && _enabled;

    final content = AnimatedContainer(
      duration: AppMotion.press,
      curve: AppMotion.standard,
      transform: Matrix4.translationValues(
        pressed ? AppShadows.offsetButton.dx : 0,
        pressed ? AppShadows.offsetButton.dy : 0,
        0,
      ),
      padding: widget.padding,
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: borderColor, width: widget.borderWidth),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: pressed || !_enabled
            ? const <BoxShadow>[]
            : AppShadows.button,
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (widget.leading != null) ...<Widget>[
            IconTheme(
              data: IconThemeData(size: 16, color: foreground),
              child: widget.leading!,
            ),
            const SizedBox(width: AppDimens.spaceSm),
          ] else if (widget.icon != null) ...<Widget>[
            Icon(widget.icon, size: 16, color: foreground),
            const SizedBox(width: AppDimens.spaceSm),
          ],
          Flexible(
            // Si no cabe se achica: cortada, la acción deja de entenderse.
            child: widget.labelLines > 1
                ? Text(
                    widget.label.toUpperCase(),
                    // Con texto ampliado, las líneas que hagan falta.
                    maxLines: context.hasLargeText ? null : widget.labelLines,
                    overflow: context.hasLargeText
                        ? null
                        : TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: _buttonLabelStyle.copyWith(color: foreground),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      widget.label.toUpperCase(),
                      maxLines: 1,
                      style: _buttonLabelStyle.copyWith(color: foreground),
                    ),
                  ),
          ),
          if (widget.trailing != null) ...<Widget>[
            const SizedBox(width: AppDimens.spaceSm),
            widget.trailing!,
          ],
        ],
      ),
    );

    return Semantics(
      button: true,
      enabled: _enabled,
      selected: widget.selected,
      label: widget.semanticLabel ?? widget.label,
      child: MouseRegion(
        cursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        child: Focus(
          focusNode: widget.focusNode,
          onFocusChange: (bool value) => setState(() => _focused = value),
          onKeyEvent: (_, KeyEvent event) {
            if (!_enabled) return KeyEventResult.ignored;
            final isActivation =
                event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.space);
            if (isActivation) {
              widget.onPressed?.call();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _enabled ? (_) => _setPressed(true) : null,
            onTapUp: _enabled ? (_) => _setPressed(false) : null,
            onTapCancel: _enabled ? () => _setPressed(false) : null,
            onTap: widget.onPressed,
            child: widget.expand
                ? SizedBox(width: double.infinity, child: content)
                : content,
          ),
        ),
      ),
    );
  }
}

/// Grupo de botones o pestañas. En compacto cada fila ocupa todo el ancho, sin
/// botones «en escalera» ni etiquetas cortadas: para entrar en una sola fila
/// ajusta primero el margen interno y luego quita los íconos; si aun así no
/// caben (muchos botones o texto al 200 %) usa varias filas. En pantallas
/// anchas es un [Wrap] normal, salvo que [fill] pida repartir igual.
class NeobrutalistButtonGroup extends StatelessWidget {
  const NeobrutalistButtonGroup({
    super.key,
    required this.children,
    this.fill,
    this.spacing = AppDimens.spaceSm,
    this.minHeight = 0,
  });

  /// Pestañas: respetan el área táctil mínima de la guía (48 dp).
  const NeobrutalistButtonGroup.tabs({
    super.key,
    required this.children,
    this.fill,
    this.spacing = AppDimens.spaceSm,
  }) : minHeight = kMinInteractiveDimension;

  final List<NeobrutalistButton> children;
  final bool? fill;
  final double spacing;
  final double minHeight;

  /// De la versión más cómoda a la más ajustada: (con ícono, margen lateral).
  static const List<(bool, double)> _densities = <(bool, double)>[
    (true, AppDimens.spaceLg),
    (true, AppDimens.spaceMd),
    (true, AppDimens.spaceSm),
    (false, AppDimens.spaceMd),
    (false, AppDimens.spaceSm),
  ];

  @override
  Widget build(BuildContext context) {
    if (!(fill ?? context.isCompact)) {
      return Wrap(
        spacing: spacing,
        runSpacing: AppDimens.spaceSm,
        children: children,
      );
    }
    final touchHeight = context.isCompact ? minHeight : 0.0;
    final direction = Directionality.of(context);
    final labels = <double>[
      for (final button in children)
        TextPainter.computeMaxIntrinsicWidth(
          text: TextSpan(
            text: button.label.toUpperCase(),
            style: DefaultTextStyle.of(context).style.merge(_buttonLabelStyle),
          ),
          textDirection: direction,
          textScaler: MediaQuery.textScalerOf(context),
        ).ceilToDouble(),
    ];

    // Nunca agranda el margen que el botón ya traía.
    double side(NeobrutalistButton button, double limit) =>
        math.min(limit, button.padding.resolve(direction).left);
    double naturalWidth(int i, (bool, double) density) {
      final (icons, limit) = density;
      final button = children[i];
      return labels[i] +
          2 * (side(button, limit) + button.borderWidth) +
          (icons && button.icon != null ? 16 + AppDimens.spaceSm : 0);
    }

    Widget row(List<int> indexes, (bool, double) density, double maxWidth) {
      final (icons, limit) = density;
      final natural = <double>[
        for (final i in indexes) naturalWidth(i, density),
      ];
      final available = maxWidth - spacing * (indexes.length - 1);
      final share = available / indexes.length;
      final free = available - natural.reduce((a, b) => a + b);
      // Partes iguales si caben; si no, cada una lo suyo más el sobrante.
      final equal = natural.every((width) => width <= share);
      return Row(
        children: <Widget>[
          for (var k = 0; k < indexes.length; k++) ...<Widget>[
            if (k > 0) SizedBox(width: spacing),
            Expanded(
              flex: equal
                  ? 1
                  : ((natural[k] + free / indexes.length) * 100).round(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: touchHeight),
                child: _fitted(
                  children[indexes[k]],
                  icons: icons,
                  side: side(children[indexes[k]], limit),
                  direction: direction,
                ),
              ),
            ),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final all = <int>[for (var i = 0; i < children.length; i++) i];
        double total(List<int> indexes, (bool, double) density) =>
            indexes.fold<double>(
              spacing * (indexes.length - 1),
              (sum, i) => sum + naturalWidth(i, density),
            );
        for (final density in _densities) {
          if (total(all, density) <= maxWidth) {
            return row(all, density, maxWidth);
          }
        }
        const density = (true, AppDimens.spaceMd);
        final rows = <List<int>>[];
        for (final i in all) {
          if (rows.isNotEmpty &&
              total(<int>[...rows.last, i], density) <= maxWidth) {
            rows.last.add(i);
          } else {
            rows.add(<int>[i]);
          }
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (var r = 0; r < rows.length; r++) ...<Widget>[
              if (r > 0) const SizedBox(height: AppDimens.spaceSm),
              row(rows[r], density, maxWidth),
            ],
          ],
        );
      },
    );
  }

  static Widget _fitted(
    NeobrutalistButton button, {
    required bool icons,
    required double side,
    required TextDirection direction,
  }) {
    final padding = button.padding.resolve(direction);
    return NeobrutalistButton(
      key: button.key,
      label: button.label,
      icon: icons ? button.icon : null,
      variant: button.variant,
      expand: true,
      borderWidth: button.borderWidth,
      padding: padding.copyWith(left: side, right: side),
      focusNode: button.focusNode,
      semanticLabel: button.semanticLabel,
      selected: button.selected,
      onPressed: button.onPressed,
    );
  }
}

/// Botón cuadrado de ícono (acciones de toolbar, rail y FAB compacto).
class NeobrutalistIconButton extends StatefulWidget {
  const NeobrutalistIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.size = 44,
    this.iconSize = 20,
    this.borderWidth = AppDimens.borderWidth,
    this.variant = NeobrutalistButtonVariant.secondary,
    this.focusNode,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;

  /// Tamaño del glifo. Se reduce junto con [size] en acciones compactas
  /// (p. ej. la «x» de un diálogo).
  final double iconSize;
  final double borderWidth;
  final NeobrutalistButtonVariant variant;
  final FocusNode? focusNode;

  @override
  State<NeobrutalistIconButton> createState() => _NeobrutalistIconButtonState();
}

class _NeobrutalistIconButtonState extends State<NeobrutalistIconButton> {
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null;

  Color get _background {
    if (!_enabled) return AppColors.surfaceLow;
    switch (widget.variant) {
      case NeobrutalistButtonVariant.primary:
        return AppColors.primary;
      case NeobrutalistButtonVariant.accent:
        return AppColors.accentYellow;
      case NeobrutalistButtonVariant.info:
        return AppColors.accentBlueDeep;
      case NeobrutalistButtonVariant.danger:
        return AppColors.errorDeep;
      case NeobrutalistButtonVariant.secondary:
        return AppColors.surface;
    }
  }

  Color get _foreground {
    if (!_enabled) return AppColors.muted;
    switch (widget.variant) {
      case NeobrutalistButtonVariant.primary:
      case NeobrutalistButtonVariant.info:
      case NeobrutalistButtonVariant.danger:
        return AppColors.onPrimary;
      case NeobrutalistButtonVariant.secondary:
        return AppThemeController.isUct ? AppColors.border : AppColors.text;
      case NeobrutalistButtonVariant.accent:
        return AppColors.onAccent;
    }
  }

  void _setPressed(bool value) {
    if (!_enabled || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pressed = _pressed && _enabled;
    final button = AnimatedContainer(
      duration: AppMotion.press,
      curve: AppMotion.standard,
      width: widget.size,
      height: widget.size,
      transform: Matrix4.translationValues(
        pressed ? AppShadows.offsetButton.dx : 0,
        pressed ? AppShadows.offsetButton.dy : 0,
        0,
      ),
      decoration: BoxDecoration(
        color: _background,
        border: Border.all(
          color: _enabled
              ? _variantBorder(widget.variant, _background)
              : AppColors.muted,
          width: widget.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: pressed || !_enabled
            ? const <BoxShadow>[]
            : AppShadows.button,
      ),
      child: Icon(widget.icon, size: widget.iconSize, color: _foreground),
    );

    final interactive = MouseRegion(
      cursor: _enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.forbidden,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _enabled ? (_) => _setPressed(true) : null,
        onTapUp: _enabled ? (_) => _setPressed(false) : null,
        onTapCancel: _enabled ? () => _setPressed(false) : null,
        onTap: widget.onPressed,
        child: button,
      ),
    );

    if (widget.tooltip == null) return interactive;
    return Tooltip(message: widget.tooltip!, child: interactive);
  }
}

/// FAB neobrutalista cuadrado (56x56) con hundimiento mecánico: al presionar
/// la pieza se acerca a su sombra (hueco 2,2 -> 0,0).
class NeobrutalistFab extends StatefulWidget {
  const NeobrutalistFab({
    super.key,
    this.onPressed,
    this.icon = Icons.add_rounded,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String? tooltip;

  @override
  State<NeobrutalistFab> createState() => _NeobrutalistFabState();
}

class _NeobrutalistFabState extends State<NeobrutalistFab> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (widget.onPressed == null || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final pressed = _pressed && enabled;
    final fab = AnimatedContainer(
      duration: AppMotion.press,
      curve: AppMotion.standard,
      width: 56,
      height: 56,
      transform: Matrix4.translationValues(
        pressed ? AppShadows.offsetBadge.dx : 0,
        pressed ? AppShadows.offsetBadge.dy : 0,
        0,
      ),
      decoration: BoxDecoration(
        color: enabled ? AppColors.accentYellow : AppColors.surfaceLow,
        border: Border.all(
          color: !enabled
              ? AppColors.muted
              : (AppThemeController.isUct
                    ? AppColors.accentYellow
                    : AppColors.border),
          width: AppDimens.borderWidthAction,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: pressed
            ? AppShadows.badge
            : (enabled ? AppShadows.card : const <BoxShadow>[]),
      ),
      child: Icon(
        widget.icon,
        size: 24,
        color: enabled ? AppColors.onAccent : AppColors.muted,
      ),
    );

    final interactive = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.forbidden,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _setPressed(true) : null,
        onTapUp: enabled ? (_) => _setPressed(false) : null,
        onTapCancel: enabled ? () => _setPressed(false) : null,
        onTap: widget.onPressed,
        child: fab,
      ),
    );

    if (widget.tooltip == null) return interactive;
    return Tooltip(message: widget.tooltip!, child: interactive);
  }
}

// ---------------------------------------------------------------------------
// Badges
// ---------------------------------------------------------------------------

enum NeobrutalistTone { neutral, accent, info, success, danger, pending }

extension NeobrutalistToneStyle on NeobrutalistTone {
  Color get background {
    switch (this) {
      case NeobrutalistTone.neutral:
        return AppColors.surfaceLow;
      case NeobrutalistTone.accent:
        return AppColors.accentYellow;
      case NeobrutalistTone.info:
        return AppColors.accentBlueDeep;
      case NeobrutalistTone.success:
        return AppColors.success;
      case NeobrutalistTone.danger:
        return AppColors.errorDeep;
      case NeobrutalistTone.pending:
        return AppColors.pendingLight;
    }
  }

  Color get foreground {
    switch (this) {
      case NeobrutalistTone.info:
      case NeobrutalistTone.danger:
        return AppColors.surface;
      case NeobrutalistTone.neutral:
      case NeobrutalistTone.accent:
      case NeobrutalistTone.success:
      case NeobrutalistTone.pending:
        return AppColors.text;
    }
  }
}

/// Badge tipo calcomanía: borde 1.5 px, radio 4 px, sombra dura (2,2) y
/// tipografía pesada en mayúsculas.
class NeobrutalistBadge extends StatelessWidget {
  const NeobrutalistBadge({
    super.key,
    required this.label,
    this.tone = NeobrutalistTone.neutral,
    this.icon,
    this.compact = false,
  });

  final String label;
  final NeobrutalistTone tone;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final foreground = tone.foreground;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : AppDimens.spaceSm,
        vertical: AppDimens.spaceXs,
      ),
      decoration: BoxDecoration(
        color: tone.background,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: AppDimens.spaceXs),
          ],
          // Flexible: en anchos angostos o con texto al 200 % la etiqueta
          // baja de línea en vez de desbordar la calcomanía.
          Flexible(
            child: Text(
              label.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Diálogos (portado de d0ef02c de Héctor sobre tokens actuales)
// ---------------------------------------------------------------------------

/// Diálogo neobrutalista de silueta rectangular dura: borde de tinta de 3 px,
/// radio según token, sombra rígida sin blur, header con separador y acciones.
class NeobrutalistDialog extends StatelessWidget {
  const NeobrutalistDialog({
    super.key,
    required this.title,
    required this.content,
    this.confirmLabel,
    this.cancelLabel,
    this.onConfirm,
    this.confirmVariant = NeobrutalistButtonVariant.accent,
    this.closeOnConfirm = true,
    this.maxWidth = 480,
    this.onClose,
    this.actions,
    this.expandContent = false,
  });

  final String title;
  final Widget content;
  final String? confirmLabel;
  final String? cancelLabel;
  final VoidCallback? onConfirm;
  final NeobrutalistButtonVariant confirmVariant;

  /// false = onConfirm decide cuándo cerrar (validación, async o pop con dato).
  final bool closeOnConfirm;

  /// Ancho máximo del marco (480 formularios; visor de imagen usa ~960).
  final double maxWidth;

  /// Muestra una «x» en la esquina superior derecha que ejecuta este callback
  /// (normalmente `Navigator.pop(context)`). Sustituye a «CANCELAR» cuando el
  /// diálogo solo debe ofrecer acciones reales.
  final VoidCallback? onClose;

  /// Acciones propias del pie (reemplazan a cancelar/confirmar). Sirve cuando
  /// el diálogo cambia de estado y debe bloquear o variar sus botones, p. ej.
  /// mientras procesa una acción irreversible.
  final List<Widget>? actions;

  /// true = el marco ocupa todo el alto disponible y [content] recibe ese
  /// espacio acotado (sin scroll envolvente), para que pueda usar
  /// `Expanded`/`Flexible` y gestionar su propio scroll interno.
  final bool expandContent;

  /// Pie del diálogo. En pantallas anchas va alineado a la derecha y baja de
  /// línea si no cabe; en el celular los botones se reparten la fila completa.
  Widget _buildFooter(BuildContext context, List<Widget> children) {
    final buttons = children.whereType<NeobrutalistButton>().toList();
    return Padding(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      child: context.isCompact && buttons.length == children.length
          ? NeobrutalistButtonGroup(
              spacing: AppDimens.spaceMd,
              children: buttons,
            )
          : Wrap(
              alignment: WrapAlignment.end,
              spacing: AppDimens.spaceMd,
              runSpacing: AppDimens.spaceSm,
              children: children,
            ),
    );
  }

  /// Alto (con texto normal) bajo el cual el título y los botones dejan de
  /// caber fijos junto al contenido: teclado abierto con texto ampliado o
  /// celular horizontal.
  static const double _minFixedHeight = 236;

  @override
  Widget build(BuildContext context) {
    final divider = Divider(
      color: AppColors.border,
      thickness: AppDimens.borderWidth,
      height: 1,
    );
    final header = <Widget>[
      Padding(
        padding: onClose == null
            ? const EdgeInsets.fromLTRB(20, 18, 20, 14)
            : const EdgeInsets.fromLTRB(20, 12, 12, 12),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                  color: AppColors.text,
                ),
              ),
            ),
            if (onClose != null) ...<Widget>[
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                key: const Key('dialog-close'),
                icon: Icons.close_rounded,
                tooltip: 'Cerrar',
                size: 32,
                iconSize: 18,
                onPressed: onClose,
              ),
            ],
          ],
        ),
      ),
      divider,
    ];
    final footerButtons = actions != null && actions!.isNotEmpty
        ? actions!
        : <Widget>[
            if (cancelLabel != null)
              NeobrutalistButton(
                label: cancelLabel!,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: () => Navigator.of(context).pop(),
              ),
            if (confirmLabel != null)
              NeobrutalistButton(
                label: confirmLabel!,
                variant: confirmVariant,
                onPressed: onConfirm == null
                    ? null
                    : () {
                        onConfirm!.call();
                        if (closeOnConfirm) {
                          Navigator.of(context).pop();
                        }
                      },
              ),
          ];
    final footer = <Widget>[
      if (footerButtons.isNotEmpty) ...<Widget>[
        divider,
        _buildFooter(context, footerButtons),
      ],
    ];
    final minFixedHeight =
        _minFixedHeight * MediaQuery.textScalerOf(context).scale(1);

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidthThick,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
          boxShadow: AppShadows.dialog,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Sin alto suficiente, título y botones se desplazan con el
            // contenido en vez de taparlo.
            final scrollsAll =
                !expandContent && constraints.maxHeight < minFixedHeight;
            return Column(
              mainAxisSize: expandContent ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (!scrollsAll) ...header,
                if (expandContent)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: content,
                    ),
                  )
                else
                  // Las claves conservan el foco del formulario cuando el
                  // teclado hace cambiar de una disposición a la otra.
                  Flexible(
                    key: const ValueKey<String>('dialog-scroll'),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (scrollsAll) ...header,
                          Padding(
                            key: const ValueKey<String>('dialog-content'),
                            padding: const EdgeInsets.all(20),
                            child: content,
                          ),
                          if (scrollsAll) ...footer,
                        ],
                      ),
                    ),
                  ),
                if (!scrollsAll) ...footer,
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Muestra un [NeobrutalistDialog] con `barrierColor: AppColors.scrim`.
Future<T?> showNeobrutalistDialog<T>({
  required BuildContext context,
  required Widget dialog,
  bool barrierDismissible = true,
  EdgeInsets? insetPadding,
  List<ChangeNotifier> controllers = const <ChangeNotifier>[],
}) {
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: AppColors.scrim,
    builder: (context) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding:
          insetPadding ??
          EdgeInsets.symmetric(
            horizontal: AppDimens.spaceXl,
            // Con el celular acostado, todo el alto es para el contenido.
            vertical: context.isShort ? AppDimens.spaceSm : AppDimens.spaceXl,
          ),
      // El teclado ya sube animado. Con la demora propia del diálogo, el campo
      // se acomodaba antes de que este se achicara y quedaba oculto.
      insetAnimationDuration: Duration.zero,
      child: DialogControllers(controllers: controllers, child: dialog),
    ),
  );
}

/// [AlertDialog] para formularios cortos. Con el celular acostado o con texto
/// ampliado, el título y los botones se desplazan junto a los campos: fijos, el
/// teclado no dejaba lugar para lo que se escribe.
class NeobrutalistFormDialog extends StatefulWidget {
  const NeobrutalistFormDialog({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
  });

  final Widget title;
  final Widget content;
  final List<NeobrutalistButton> actions;

  @override
  State<NeobrutalistFormDialog> createState() => _NeobrutalistFormDialogState();
}

class _NeobrutalistFormDialogState extends State<NeobrutalistFormDialog> {
  /// Al girar el celular cambia la disposición: el formulario se conserva.
  final GlobalKey _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final buttons = neobrutalistDialogActions(context, widget.actions);
    final content = KeyedSubtree(key: _contentKey, child: widget.content);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppDimens.radius),
      side: BorderSide(color: AppColors.outline, width: 3),
    );
    final scrollsAll =
        context.isShort || (context.isCompact && context.hasLargeText);
    if (!scrollsAll) {
      return AlertDialog(
        insetPadding: const EdgeInsets.all(AppDimens.spaceXl),
        backgroundColor: AppColors.surface,
        shape: shape,
        title: widget.title,
        content: content,
        actions: buttons,
      );
    }
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: AppDimens.spaceXl,
        vertical: context.isShort ? AppDimens.spaceSm : AppDimens.spaceXl,
      ),
      insetAnimationDuration: Duration.zero,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
      backgroundColor: AppColors.surface,
      shape: shape,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppDimens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Semantics(namesRoute: true, child: widget.title),
            const SizedBox(height: AppDimens.spaceLg),
            content,
            const SizedBox(height: AppDimens.spaceXl),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: buttons,
            ),
          ],
        ),
      ),
    );
  }
}

/// Libera [controllers] cuando el diálogo ya no está en pantalla. Al cerrarlo
/// es muy pronto: la animación de salida todavía usa sus campos de texto.
class DialogControllers extends StatefulWidget {
  const DialogControllers({
    super.key,
    required this.controllers,
    required this.child,
  });

  final List<ChangeNotifier> controllers;
  final Widget child;

  @override
  State<DialogControllers> createState() => _DialogControllersState();
}

class _DialogControllersState extends State<DialogControllers> {
  @override
  void dispose() {
    for (final controller in widget.controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Acciones de un [AlertDialog]: en el celular los botones se reparten la fila
/// completa (uno por fila con texto ampliado), porque apilados quedaban pegados
/// entre sí. No usa [NeobrutalistButtonGroup]: [AlertDialog] mide tamaños
/// intrínsecos y un [LayoutBuilder] no los admite.
List<Widget> neobrutalistDialogActions(
  BuildContext context,
  List<NeobrutalistButton> buttons,
) {
  if (!context.isCompact) return buttons;
  final stacked = context.hasLargeText;
  Widget fitted(NeobrutalistButton button) => NeobrutalistButtonGroup._fitted(
    button,
    icons: stacked,
    side: AppDimens.spaceSm,
    direction: Directionality.of(context),
  );
  return <Widget>[
    SizedBox(
      width: double.maxFinite,
      child: Flex(
        direction: stacked ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        spacing: AppDimens.spaceMd,
        children: <Widget>[
          for (final button in buttons)
            if (stacked)
              fitted(button)
            else
              // Más ancho para la etiqueta más larga.
              Expanded(flex: button.label.length + 4, child: fitted(button)),
        ],
      ),
    ),
  ];
}

/// Título con un distintivo o una acción a la derecha. Con texto ampliado lo
/// de la derecha baja de línea, para no partir el título a mitad de palabra.
class NeobrutalistTitleRow extends StatelessWidget {
  const NeobrutalistTitleRow({
    super.key,
    required this.title,
    this.trailing,
    this.gap = AppDimens.spaceSm,
    this.crossAxisAlignment = CrossAxisAlignment.center,
  });

  final Widget title;
  final Widget? trailing;
  final double gap;

  /// Alineación vertical entre ambos cuando comparten línea.
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    if (trailing != null && context.hasLargeText) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          title,
          const SizedBox(height: AppDimens.spaceSm),
          trailing!,
        ],
      );
    }
    return Row(
      crossAxisAlignment: crossAxisAlignment,
      children: <Widget>[
        Expanded(child: title),
        if (trailing != null) ...<Widget>[SizedBox(width: gap), trailing!],
      ],
    );
  }
}

/// Tarjeta rígida neobrutalista: borde de tinta de 2 px, radio 0, sombra dura
/// `Offset(4,4)` sin desenfoque, con header/footer opcionales separados por
/// `Divider` de tinta. Interactiva (onTap) añade cursor y semántica.
class NeobrutalistCard extends StatelessWidget {
  const NeobrutalistCard({
    super.key,
    required this.child,
    this.title,
    this.trailing,
    this.footer,
    this.backgroundColor,
    this.padding = const EdgeInsets.all(AppDimens.spaceLg),
    this.shadow,
    this.borderWidth = AppDimens.borderWidth,
    this.onTap,
    this.semanticLabel,
  });

  final Widget child;
  final String? title;
  final Widget? trailing;
  final Widget? footer;
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;
  final BoxShadow? shadow;
  final double borderWidth;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      decoration: BoxDecoration(
        color: (backgroundColor ?? AppColors.surface),
        border: Border.all(color: AppColors.outline, width: borderWidth),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: <BoxShadow>[(shadow ?? AppShadows.hard4)],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (title != null) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: NeobrutalistTitleRow(
                title: Text(
                  title!.toUpperCase(),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                    color: AppColors.text,
                  ),
                ),
                trailing: trailing,
              ),
            ),
            Divider(
              color: AppColors.border,
              thickness: AppDimens.borderWidth,
              height: 1,
            ),
          ],
          Padding(padding: padding, child: child),
          if (footer != null) ...<Widget>[
            Divider(
              color: AppColors.border,
              thickness: AppDimens.borderWidth,
              height: 1,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: footer!,
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return card;
    return Semantics(
      button: true,
      label: semanticLabel,
      child: ClickCursor(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: card,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Campos seleccionables (reemplazo de DropdownButton / TextButton de fecha)
// ---------------------------------------------------------------------------

/// Caja de campo pulsable con la misma silueta que los inputs
/// (`appInputDecoration`): fondo pergamino (o [backgroundColor]), borde de
/// tinta de 2 px, radio 0 y sombra dura `Offset(2,2)` que se hunde al
/// presionar. Sirve para selectores y fechas: muestra el valor actual y abre
/// un diálogo propio al tocarla.
class NeobrutalistFieldBox extends StatefulWidget {
  const NeobrutalistFieldBox({
    super.key,
    required this.text,
    this.onTap,
    this.icon,
    this.trailingIcon = Icons.expand_more_rounded,
    this.isPlaceholder = false,
    this.semanticLabel,
    this.expand = true,
    this.backgroundColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
  });

  /// Valor visible (o el texto de ayuda si [isPlaceholder]).
  final String text;
  final VoidCallback? onTap;
  final IconData? icon;
  final IconData trailingIcon;

  /// true = se pinta como hint (`mutedStrong`) en lugar de valor (`text`).
  final bool isPlaceholder;
  final String? semanticLabel;

  /// false = se ajusta al contenido (útil dentro de un `Row`/`Wrap`).
  final bool expand;

  /// Relleno cuando está habilitado; por defecto [AppColors.bg].
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;

  @override
  State<NeobrutalistFieldBox> createState() => _NeobrutalistFieldBoxState();
}

class _NeobrutalistFieldBoxState extends State<NeobrutalistFieldBox> {
  bool _pressed = false;
  bool _focused = false;
  bool _hovered = false;

  bool get _enabled => widget.onTap != null;

  void _setPressed(bool value) {
    if (!_enabled || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pressed = _pressed && _enabled;
    final foreground = widget.isPlaceholder
        ? AppColors.mutedStrong
        : AppColors.text;
    final baseFill = widget.backgroundColor ?? AppColors.bg;
    final fill = !_enabled
        ? AppColors.surfaceLow
        : (_hovered ? AppColors.surfaceLow : baseFill);
    final borderColor = !_enabled
        ? AppColors.muted
        : (_focused ? AppColors.border : AppColors.outline);
    final label = Text(
      widget.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14,
        fontWeight: widget.isPlaceholder ? FontWeight.w600 : FontWeight.w800,
        color: foreground,
      ),
    );
    final box = AnimatedContainer(
      duration: AppMotion.press,
      curve: AppMotion.standard,
      transform: Matrix4.translationValues(
        pressed ? AppShadows.offsetBadge.dx : 0,
        pressed ? AppShadows.offsetBadge.dy : 0,
        0,
      ),
      padding: widget.padding,
      decoration: BoxDecoration(
        color: fill,
        border: Border.all(
          color: borderColor,
          // Foco por teclado: borde grueso en vez del halo Material.
          width: _focused ? AppDimens.borderWidthThick : AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: pressed || !_enabled
            ? const <BoxShadow>[]
            : AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        children: <Widget>[
          if (widget.icon != null) ...<Widget>[
            Icon(widget.icon, size: 18, color: AppColors.text),
            const SizedBox(width: AppDimens.spaceSm),
          ],
          if (widget.expand) Expanded(child: label) else Flexible(child: label),
          const SizedBox(width: AppDimens.spaceSm),
          Icon(widget.trailingIcon, size: 20, color: AppColors.text),
        ],
      ),
    );

    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.semanticLabel ?? widget.text,
      child: MouseRegion(
        cursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onEnter: _enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: _enabled ? (_) => setState(() => _hovered = false) : null,
        child: Focus(
          onFocusChange: (bool value) => setState(() => _focused = value),
          onKeyEvent: (_, KeyEvent event) {
            if (!_enabled) return KeyEventResult.ignored;
            final isActivation =
                event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.space);
            if (isActivation) {
              widget.onTap?.call();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _enabled ? (_) => _setPressed(true) : null,
            onTapUp: _enabled ? (_) => _setPressed(false) : null,
            onTapCancel: _enabled ? () => _setPressed(false) : null,
            onTap: widget.onTap,
            child: box,
          ),
        ),
      ),
    );
  }
}

/// Opción de [NeobrutalistSelectField]. `value` puede ser null (p. ej.
/// "Sin asignar") porque el diálogo devuelve la opción completa, no el valor.
class NeobrutalistSelectOption<T> {
  const NeobrutalistSelectOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
  });

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
}

/// Selector neobrutalista: una [NeobrutalistFieldBox] que abre un
/// [NeobrutalistDialog] con las opciones como filas de tinta (la elegida en
/// amarillo resaltador). Sustituye al menú flotante de `DropdownButton`.
class NeobrutalistSelectField<T> extends StatelessWidget {
  const NeobrutalistSelectField({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.hint = 'Seleccionar',
    this.dialogTitle,
    this.icon,
    this.expand = true,
    this.backgroundColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
  });

  final T value;
  final List<NeobrutalistSelectOption<T>> options;

  /// null = deshabilitado.
  final ValueChanged<T>? onChanged;

  /// Texto cuando [value] no coincide con ninguna opción.
  final String hint;

  /// Título del diálogo; por defecto, [hint].
  final String? dialogTitle;
  final IconData? icon;
  final bool expand;
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;

  NeobrutalistSelectOption<T>? get _current {
    for (final option in options) {
      if (option.value == value) return option;
    }
    return null;
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showNeobrutalistDialog<NeobrutalistSelectOption<T>>(
      context: context,
      dialog: NeobrutalistDialog(
        title: dialogTitle ?? hint,
        cancelLabel: 'Cancelar',
        maxWidth: 420,
        content: Builder(
          // Builder: el pop debe usar la ruta del diálogo de opciones, no la
          // del formulario que lo abrió.
          builder: (dialogContext) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (var i = 0; i < options.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                  child: _SelectOptionTile(
                    key: Key('select-option-$i'),
                    label: options[i].label,
                    subtitle: options[i].subtitle,
                    icon: options[i].icon,
                    selected: options[i].value == value,
                    onTap: () => Navigator.of(dialogContext).pop(options[i]),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) onChanged?.call(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    return NeobrutalistFieldBox(
      text: current?.label ?? hint,
      isPlaceholder: current == null,
      icon: current?.icon ?? icon,
      expand: expand,
      backgroundColor: backgroundColor,
      padding: padding,
      onTap: onChanged == null ? null : () => _open(context),
    );
  }
}

/// Fila de opción: sticker rectangular con sombra dura; la seleccionada va
/// en amarillo resaltador con check (estado no solo por color).
class _SelectOptionTile extends StatefulWidget {
  const _SelectOptionTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.icon,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  State<_SelectOptionTile> createState() => _SelectOptionTileState();
}

class _SelectOptionTileState extends State<_SelectOptionTile> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final sunk = _pressed || widget.selected;
    final foreground = widget.selected ? AppColors.onAccent : AppColors.text;
    final fill = widget.selected
        ? AppColors.accentYellow
        : (_hovered ? AppColors.surfaceLow : AppColors.surface);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              sunk ? AppShadows.offsetBadge.dx : 0,
              sunk ? AppShadows.offsetBadge.dy : 0,
              0,
            ),
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            decoration: BoxDecoration(
              color: fill,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
              boxShadow: sunk ? const <BoxShadow>[] : AppShadows.badge,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  widget.icon ??
                      (widget.selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded),
                  size: 18,
                  color: foreground,
                ),
                const SizedBox(width: AppDimens.spaceSm),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        widget.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: foreground,
                        ),
                      ),
                      if (widget.subtitle != null &&
                          widget.subtitle!.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          widget.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: widget.selected
                                ? AppColors.onAccent
                                : AppColors.mutedStrong,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.selected)
                  Icon(Icons.check_rounded, size: 18, color: foreground),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Forma estándar de menús desplegables anclados (sin desenfoque ni bordes
/// redondeados, respetando el trazo del tema activo).
RoundedRectangleBorder neobrutalistPopupMenuShape() {
  return RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppDimens.radius),
    side: BorderSide(color: AppColors.outline, width: AppDimens.borderWidth),
  );
}

/// Fila consistente para opciones dentro de un `PopupMenuButton` tematizado.
/// Respeta ambos modos de color: en UCT resalta la opción activa con
/// [AppColors.navSelectedBg]/[AppColors.navSelectedFg] y en neobrutalista con
/// amarillo resaltador/[AppColors.onAccent].
class NeobrutalistPopupRow extends StatelessWidget {
  const NeobrutalistPopupRow({
    super.key,
    required this.label,
    this.subtitle,
    this.leading,
    this.icon,
    this.selected = false,
    this.color,
    this.showDivider = false,
    this.uppercase = true,
  });

  final String label;
  final String? subtitle;
  final Widget? leading;
  final IconData? icon;
  final bool selected;
  final Color? color;
  final bool showDivider;
  final bool uppercase;

  @override
  Widget build(BuildContext context) {
    final foreground =
        color ?? (selected ? AppColors.navSelectedFg : AppColors.text);
    final secondaryColor = selected
        ? AppColors.navSelectedFg.withValues(alpha: 0.85)
        : AppColors.mutedStrong;
    final name = Text(
      uppercase ? label.toUpperCase() : label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: selected ? FontWeight.w900 : FontWeight.w800,
        letterSpacing: uppercase ? 0.3 : 0,
        color: foreground,
      ),
    );
    final detail = subtitle == null || subtitle!.trim().isEmpty
        ? null
        : Text(
            subtitle!,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: secondaryColor,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          );
    // En el celular el detalle va debajo: al lado dejaba el nombre cortado.
    final stacked = detail != null && context.isCompact;

    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd + 2,
        vertical: AppDimens.spaceSm + 2,
      ),
      decoration: BoxDecoration(
        color: selected ? AppColors.navSelectedBg : Colors.transparent,
        border: showDivider
            ? Border(bottom: BorderSide(color: AppColors.outline, width: 1))
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.max,
        children: <Widget>[
          if (leading != null) ...<Widget>[
            leading!,
            const SizedBox(width: AppDimens.spaceSm + 2),
          ] else if (icon != null) ...<Widget>[
            Icon(icon, size: 18, color: foreground),
            const SizedBox(width: AppDimens.spaceSm + 2),
          ],
          Expanded(
            child: stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[name, const SizedBox(height: 2), detail],
                  )
                : name,
          ),
          if (detail != null && !stacked) ...<Widget>[
            const SizedBox(width: AppDimens.spaceSm),
            detail,
          ],
          if (selected) ...<Widget>[
            const SizedBox(width: AppDimens.spaceSm),
            Icon(Icons.check_rounded, size: 16, color: foreground),
          ],
        ],
      ),
    );
  }
}

/// `showDatePicker` con la paleta oficial (tinta/amarillo, radio 0) en vez
/// del esquema Material morado por defecto (el tema global no fija
/// `colorScheme`, así que Material cae en su semilla violeta).
Future<DateTime?> showNeobrutalistDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String? helpText,
  String? confirmText,
  String? cancelText,
}) {
  return showDatePicker(
    context: context,
    initialDate: initialDate,
    firstDate: firstDate,
    lastDate: lastDate,
    helpText: helpText,
    confirmText: confirmText,
    cancelText: cancelText,
    barrierColor: AppColors.scrim,
    builder: (context, child) {
      final base = Theme.of(context);
      return Theme(
        data: base.copyWith(
          colorScheme: base.colorScheme.copyWith(
            primary: AppColors.border,
            onPrimary: AppColors.surface,
            secondary: AppColors.accentYellow,
            onSecondary: AppColors.text,
            surface: AppColors.surface,
            onSurface: AppColors.text,
            surfaceTint: Colors.transparent,
          ),
          datePickerTheme: DatePickerThemeData(
            backgroundColor: AppColors.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(
                color: AppColors.outline,
                width: AppDimens.borderWidthThick,
              ),
            ),
            headerBackgroundColor: AppColors.accentYellow,
            headerForegroundColor: AppColors.text,
            dayShape: WidgetStatePropertyAll<OutlinedBorder>(
              RoundedRectangleBorder(),
            ),
            todayBorder: BorderSide(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
          ),
          textButtonTheme: TextButtonThemeData(
            style: TextButton.styleFrom(
              foregroundColor: AppColors.text,
              textStyle: const TextStyle(
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
              ),
              shape: const RoundedRectangleBorder(),
            ),
          ),
        ),
        child: child!,
      );
    },
  );
}
