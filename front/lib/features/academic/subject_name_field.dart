import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/theme/app_theme.dart';
import 'academic_api.dart';
import 'subject_name_suggestions.dart';

/// Firma del proveedor de sugerencias (inyectable en tests).
typedef SubjectNameSuggester =
    Future<SubjectNameSuggestions> Function(String query, {bool ai});

/// Campo "Nombre del ramo" con recomendación en vivo (5_2_3).
///
/// Mientras el estudiante escribe (con debounce) consulta
/// GET /subject-names/suggest y muestra:
/// - el nombre recomendado (catálogo o nombres frecuentes) para aplicarlo
///   con un toque;
/// - nombres similares como chips, para evitar duplicados y errores;
/// - "Sugerir con IA" solo si no hubo coincidencia local y el backend tiene
///   IA disponible (último recurso, nunca automático).
///
/// Cualquier error se ignora: el campo sigue funcionando como texto libre.
class SubjectNameField extends StatefulWidget {
  const SubjectNameField({
    super.key,
    required this.controller,
    this.suggest,
    this.hint = 'Ej. Cálculo II',
    this.validator,
    this.fontSize = 14,
    this.debounce = const Duration(milliseconds: 350),
  });

  final TextEditingController controller;

  /// Por defecto usa [AcademicApi.suggestSubjectNames].
  final SubjectNameSuggester? suggest;
  final String hint;
  final FormFieldValidator<String>? validator;
  final double fontSize;
  final Duration debounce;

  @override
  State<SubjectNameField> createState() => _SubjectNameFieldState();
}

class _SubjectNameFieldState extends State<SubjectNameField> {
  AcademicApi? _ownApi;
  Timer? _debounce;
  int _seq = 0;
  bool _loading = false;
  bool _aiLoading = false;
  bool _aiFailed = false;
  SubjectNameSuggestions _suggestions = SubjectNameSuggestions.empty;

  @override
  void dispose() {
    _debounce?.cancel();
    _ownApi?.dispose();
    super.dispose();
  }

  Future<SubjectNameSuggestions> _callSuggest(String q, {bool ai = false}) {
    final custom = widget.suggest;
    if (custom != null) return custom(q, ai: ai);
    final api = _ownApi ??= AcademicApi();
    return api.suggestSubjectNames(q, ai: ai);
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _seq++; // invalida respuestas en vuelo de un texto anterior
    final q = text.trim();
    if (q.length < 2) {
      setState(() {
        _suggestions = SubjectNameSuggestions.empty;
        _loading = false;
        _aiLoading = false;
        _aiFailed = false;
      });
      return;
    }
    _debounce = Timer(widget.debounce, () => _fetch(q));
  }

  Future<void> _fetch(String q, {bool ai = false}) async {
    final seq = ++_seq;
    setState(() {
      if (ai) {
        _aiLoading = true;
        _aiFailed = false;
      } else {
        _loading = true;
      }
    });
    SubjectNameSuggestions? result;
    try {
      result = await _callSuggest(q, ai: ai);
    } catch (_) {
      result = null;
    }
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      _aiLoading = false;
      if (result != null) {
        _suggestions = result;
        _aiFailed = ai && !result.aiUsed;
      } else if (ai) {
        _aiFailed = true;
      } else {
        _suggestions = SubjectNameSuggestions.empty;
      }
    });
  }

  void _apply(String name) {
    _debounce?.cancel();
    _seq++;
    widget.controller.value = TextEditingValue(
      text: name,
      selection: TextSelection.collapsed(offset: name.length),
    );
    setState(() {
      _suggestions = SubjectNameSuggestions.empty;
      _loading = false;
      _aiLoading = false;
      _aiFailed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final typed = widget.controller.text.trim();
    final rec = _suggestions.recommended;
    final recognized = rec != null && rec.name == typed;
    final similar = _suggestions.similar
        .where((o) => o.name != typed && o.name != rec?.name)
        .toList();
    final showAi = _suggestions.aiAvailable && rec == null && typed.length >= 3;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextFormField(
          key: const ValueKey('subject-name-field'),
          controller: widget.controller,
          onChanged: _onChanged,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: widget.fontSize,
            color: AppColors.text,
          ),
          decoration: appInputDecoration(widget.hint).copyWith(
            suffixIcon: _loading
                ? Padding(
                    padding: const EdgeInsets.all(14),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.text,
                      ),
                    ),
                  )
                : null,
          ),
          validator: widget.validator,
        ),
        if (recognized)
          _Hint(
            key: const ValueKey('subject-name-recognized'),
            icon: Icons.verified_rounded,
            text: 'Nombre reconocido',
          )
        else if (rec != null) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceXs,
            children: [
              Text(
                rec.isAi ? 'Sugerencia IA:' : 'Recomendado:',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11.5,
                  color: AppColors.mutedStrong,
                ),
              ),
              _SuggestionChip(
                key: const ValueKey('subject-name-recommended'),
                label: rec.name,
                icon: rec.isAi
                    ? Icons.auto_awesome_rounded
                    : Icons.check_circle_rounded,
                highlighted: true,
                onTap: () => _apply(rec.name),
              ),
            ],
          ),
        ],
        if (similar.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            '¿Quisiste decir?',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 11.5,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceXs,
            children: [
              for (var i = 0; i < similar.length; i++)
                _SuggestionChip(
                  key: ValueKey('subject-name-similar-$i'),
                  label: similar[i].name,
                  onTap: () => _apply(similar[i].name),
                ),
            ],
          ),
        ],
        if (showAi) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Align(
            alignment: Alignment.centerLeft,
            child: _SuggestionChip(
              key: const ValueKey('subject-name-ai'),
              label: _aiLoading ? 'Consultando IA...' : 'Sugerir con IA',
              icon: Icons.auto_awesome_rounded,
              onTap: _aiLoading ? null : () => _fetch(typed, ai: true),
            ),
          ),
          if (_aiFailed)
            _Hint(
              key: const ValueKey('subject-name-ai-failed'),
              icon: Icons.info_outline_rounded,
              text:
                  'La IA no tiene una sugerencia ahora. Puedes dejar tu nombre.',
            ),
        ],
      ],
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.highlighted = false,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final fg = highlighted ? AppColors.onAccent : AppColors.text;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted ? AppColors.accentYellow : AppColors.surfaceLow,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          boxShadow: highlighted ? AppShadows.badge : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppDimens.spaceXs),
      child: Row(
        children: [
          Icon(icon, size: 14, color: AppColors.mutedStrong),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 11.5,
                color: AppColors.mutedStrong,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
