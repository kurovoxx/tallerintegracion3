// Preferencia de recordatorios de evaluaciones por correo (5_4_4).
//
// Lee y guarda la preferencia real del backend Academic
// (GET/PATCH /notification-settings/me); no guarda nada localmente. Al volver
// a entrar a la pantalla se consulta de nuevo, así que siempre muestra lo que
// quedó persistido.

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'academic_api.dart';
import 'academic_models.dart';

/// Interruptor para activar o desactivar los recordatorios por correo.
class EvaluationReminderSettings extends StatefulWidget {
  const EvaluationReminderSettings({super.key, AcademicApi? api})
    : _apiOverride = api;

  final AcademicApi? _apiOverride;

  @override
  State<EvaluationReminderSettings> createState() =>
      _EvaluationReminderSettingsState();
}

class _EvaluationReminderSettingsState
    extends State<EvaluationReminderSettings> {
  late final AcademicApi _api;
  bool _loading = true;
  bool _saving = false;
  // null = todavía no se conoce el valor guardado (cargando o error).
  bool? _enabled;
  String? _error;

  @override
  void initState() {
    super.initState();
    _api = widget._apiOverride ?? AcademicApi();
    _load();
  }

  @override
  void dispose() {
    if (widget._apiOverride == null) _api.dispose();
    super.dispose();
  }

  String _messageFor(Object error, String fallback) =>
      error is AcademicApiException ? error.message : fallback;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final enabled = await _api.getEvaluationEmailReminders();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _messageFor(
          e,
          'No se pudo cargar tu preferencia. Revisa tu conexión.',
        );
      });
    }
  }

  Future<void> _toggle(bool next) async {
    final previous = _enabled;
    if (previous == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
      _enabled = next;
    });
    try {
      // El valor mostrado es el que confirmó el backend.
      final saved = await _api.setEvaluationEmailReminders(next);
      if (!mounted) return;
      setState(() => _enabled = saved);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enabled = previous;
        _error = _messageFor(
          e,
          'No se pudo guardar el cambio. Revisa tu conexión e inténtalo de nuevo.',
        );
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          // Mismas reglas que el worker (ventana de tres días, Fase 10).
          'Te enviamos un resumen de tus evaluaciones por correo: a las 09:00 '
          'las de hoy, mañana y pasado mañana y, si agregas más durante el '
          'día, un segundo resumen a las 20:00. Cada evaluación aparece como '
          'máximo una vez al día. Nunca después de las 22:00. Solo se envía a '
          'correos confirmados.',
          style: TextStyle(
            color: AppColors.mutedStrong,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        if (_loading)
          Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.border,
                ),
              ),
              const SizedBox(width: AppDimens.spaceSm),
              Flexible(
                child: Text(
                  'Cargando preferencia...',
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          )
        else if (enabled != null)
          Semantics(
            container: true,
            toggled: enabled,
            label: 'Recordatorios de evaluaciones por correo',
            child: Container(
              key: const ValueKey('evaluation-reminders-switch-row'),
              padding: const EdgeInsets.only(
                left: AppDimens.spaceMd,
                right: AppDimens.spaceXs,
              ),
              decoration: BoxDecoration(
                color: enabled ? AppColors.accentYellow : AppColors.surface,
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                boxShadow: AppShadows.badge,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppDimens.spaceSm,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'RECORDATORIOS POR CORREO',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 11,
                              letterSpacing: 0.5,
                              color: AppColors.text,
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceXs),
                          Text(
                            _saving
                                ? 'GUARDANDO...'
                                : (enabled ? 'ACTIVADOS' : 'DESACTIVADOS'),
                            key: const ValueKey('evaluation-reminders-state'),
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 11,
                              letterSpacing: 0.5,
                              color: enabled
                                  ? AppColors.text
                                  : AppColors.mutedStrong,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: AppDimens.spaceXs),
                  Switch(
                    key: const ValueKey('evaluation-reminders-switch'),
                    value: enabled,
                    activeThumbColor: AppColors.text,
                    activeTrackColor: AppColors.surface,
                    inactiveThumbColor: AppColors.text,
                    inactiveTrackColor: AppColors.surfaceLow,
                    trackOutlineColor: WidgetStatePropertyAll(AppColors.border),
                    onChanged: _saving ? null : _toggle,
                  ),
                ],
              ),
            ),
          ),
        if (_error != null) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Container(
            key: const ValueKey('evaluation-reminders-error'),
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            decoration: BoxDecoration(
              color: AppColors.errorTint,
              border: Border.all(
                color: AppColors.error,
                width: AppDimens.borderWidth,
              ),
            ),
            child: Text(
              _error!,
              style: TextStyle(
                color: AppColors.errorInk,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (enabled == null) ...[
            const SizedBox(height: AppDimens.spaceSm),
            NeobrutalistButton(
              label: 'Reintentar',
              icon: Icons.refresh_rounded,
              expand: true,
              onPressed: _loading ? null : _load,
            ),
          ],
        ],
      ],
    );
  }
}
