import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common_widgets.dart';
import '../data/chile_careers.dart';
import '../theme/app_theme.dart';
import 'neobrutalism.dart';

/// Campo de carrera con sugerencias basadas en la lista compartida de
/// carreras (`core/data/chile_careers.dart`, la misma que usan las etiquetas
/// de apuntes). El texto es libre: se puede escribir una carrera que no esté
/// en la lista sin elegir sugerencia.
class CareerCombobox extends StatefulWidget {
  const CareerCombobox({
    super.key,
    required this.controller,
    this.elevated = false,
    this.inputKey,
    this.suggestionsKey,
    this.hint = 'Busca o escribe tu carrera (ej. Ingeniería Civil Informática)',
  });

  /// Guarda el valor efectivo que se envía al backend
  /// (`identity.profiles.career`).
  final TextEditingController controller;

  /// Sombra dura bajo el campo (estilo de las tarjetas del perfil).
  final bool elevated;

  /// Key del `TextFormField` interno, útil en pruebas.
  final Key? inputKey;

  /// Key del panel de sugerencias, útil en pruebas.
  final Key? suggestionsKey;

  final String hint;

  @override
  State<CareerCombobox> createState() => _CareerComboboxState();
}

class _CareerComboboxState extends State<CareerCombobox> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant CareerCombobox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  static String _fold(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('ñ', 'n');

  List<String> get _suggestions {
    final query = _fold(widget.controller.text);
    if (query.isEmpty) return const <String>[];
    // Si ya coincide con una carrera completa, no hace falta sugerir.
    if (careerSuggestions.any((career) => _fold(career) == query)) {
      return const <String>[];
    }
    final matches = careerSuggestions
        .where((career) => _fold(career).contains(query))
        .toList();
    matches.sort((a, b) {
      final aStarts = _fold(a).startsWith(query);
      final bStarts = _fold(b).startsWith(query);
      if (aStarts != bStarts) return aStarts ? -1 : 1;
      return a.compareTo(b);
    });
    return matches.take(6).toList(growable: false);
  }

  void _select(String suggestion) {
    widget.controller.value = TextEditingValue(
      text: suggestion,
      selection: TextSelection.collapsed(offset: suggestion.length),
    );
    FocusScope.of(context).unfocus();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = _suggestions;
    // En el celular el campo sube lo justo para que el teclado no deje ocultas
    // las sugerencias.
    final below =
        suggestions.isNotEmpty && context.isCompact && !context.isShort
        ? 160.0
        : 20.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: widget.elevated
              ? BoxDecoration(boxShadow: AppShadows.badge)
              : null,
          child: TextFormField(
            key: widget.inputKey,
            controller: widget.controller,
            textInputAction: TextInputAction.next,
            inputFormatters: [LengthLimitingTextInputFormatter(200)],
            scrollPadding: EdgeInsets.fromLTRB(20, 20, 20, below),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 14,
              color: AppColors.text,
            ),
            cursorColor: AppColors.text,
            decoration: appInputDecoration(widget.hint).copyWith(
              prefixIcon: Icon(
                Icons.school_rounded,
                size: 18,
                color: AppColors.text,
              ),
            ),
          ),
        ),
        if (suggestions.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Container(
            key: widget.suggestionsKey,
            padding: const EdgeInsets.all(AppDimens.spaceSm),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              boxShadow: AppShadows.badge,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < suggestions.length; i++) ...[
                  if (i > 0) const SizedBox(height: AppDimens.spaceSm),
                  NeobrutalistButton(
                    key: ValueKey('career-suggestion-${suggestions[i]}'),
                    label: suggestions[i],
                    labelLines: 3,
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceSm,
                      vertical: AppDimens.spaceSm,
                    ),
                    expand: true,
                    onPressed: () => _select(suggestions[i]),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
