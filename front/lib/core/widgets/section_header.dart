import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'neobrutalism.dart';

/// Dato resumido dentro de [SectionHeroHeader] (mismo formato que las
/// estadísticas de la portada de Inicio).
class SectionHeroStat extends StatelessWidget {
  const SectionHeroStat({super.key, required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceSm),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cabecera estandarizada de sección: misma estructura que el hero de Inicio
/// (franja amarilla, etiqueta, título grande y datos relevantes), sin textos
/// descriptivos adicionales.
class SectionHeroHeader extends StatelessWidget {
  const SectionHeroHeader({
    super.key,
    required this.tag,
    required this.title,
    this.stats = const <Widget>[],
    this.actions = const <Widget>[],
    this.leading,
    this.trailing,
    this.titleKey,
  });

  /// Etiqueta corta de sección (se muestra en mayúsculas).
  final String tag;

  /// Título principal de la ventana.
  final String title;

  /// Datos relevantes de la sección (conteos, progreso, término, etc.).
  final List<Widget> stats;

  /// Acciones principales de la sección.
  final List<Widget> actions;

  /// Control opcional a la izquierda de la etiqueta (p. ej. volver).
  final Widget? leading;

  /// Control opcional a la derecha de la etiqueta (p. ej. actualizar).
  final Widget? trailing;

  final Key? titleKey;

  @override
  Widget build(BuildContext context) {
    final compact = context.breakpoint == AppBreakpoint.compact;
    // En el celular los íconos caben junto a los datos, sin gastar otra fila.
    final iconActions =
        compact &&
        actions.isNotEmpty &&
        actions.every((action) => action is NeobrutalistIconButton);
    final statWrap = Wrap(
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      children: stats,
    );
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (leading != null) ...[
              leading!,
              const SizedBox(width: AppDimens.spaceMd),
            ],
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(color: AppColors.border),
                  child: Text(
                    tag.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                      color: AppColors.onPrimary,
                    ),
                  ),
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: AppDimens.spaceMd),
              trailing!,
            ],
          ],
        ),
        const SizedBox(height: 6),
        Text(
          title,
          key: titleKey,
          style: TextStyle(
            fontSize: compact ? 26 : 30,
            fontWeight: FontWeight.w900,
            height: 1.05,
            letterSpacing: -1,
            color: AppColors.onAccent,
          ),
        ),
        if (iconActions) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: statWrap),
              for (final action in actions) ...[
                const SizedBox(width: AppDimens.spaceSm),
                action,
              ],
            ],
          ),
        ] else if (stats.isNotEmpty) ...[
          const SizedBox(height: 8),
          statWrap,
        ],
      ],
    );
    final buttons = actions.whereType<NeobrutalistButton>().toList();
    final actionWrap =
        compact && buttons.isNotEmpty && buttons.length == actions.length
        // Acciones o pestañas: filas completas en vez de una escalera.
        ? NeobrutalistButtonGroup.tabs(children: buttons)
        : Wrap(
            alignment: WrapAlignment.end,
            runAlignment: WrapAlignment.end,
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: actions,
          );
    return Container(
      key: const ValueKey('section-hero-header'),
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? AppDimens.spaceMd : AppDimens.spaceLg,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.card,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final sideBySide =
              !compact && actions.isNotEmpty && constraints.maxWidth >= 720;
          if (sideBySide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: left),
                const SizedBox(width: AppDimens.spaceLg),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.55,
                  ),
                  child: actionWrap,
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              left,
              if (actions.isNotEmpty && !iconActions) ...[
                const SizedBox(height: AppDimens.spaceSm),
                actionWrap,
              ],
            ],
          );
        },
      ),
    );
  }
}
