import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common_widgets.dart';
import '../data/chile_universities.dart';
import '../theme/app_theme.dart';

/// Combobox con búsqueda de universidades chilenas + opción "Otra".
///
/// [controller] guarda el valor efectivo que se envía al backend
/// (`identity.profiles.institution`): el nombre oficial de la universidad
/// elegida o el texto libre escrito tras elegir "Otra". Quien lo usa sigue
/// leyendo `controller.text` igual que con el TextFormField anterior.
///
/// Si el dueño cambia `controller.text` desde fuera (p. ej. al cargar el
/// perfil), el combobox se re-sincroniza: un valor reconocido preselecciona
/// la universidad; uno desconocido marca "Otra" con ese texto.
class UniversityCombobox extends StatefulWidget {
  const UniversityCombobox({
    super.key,
    required this.controller,
    this.isRequired = false,
    this.elevated = false,
    this.hint = 'Busca por nombre o sigla (ej. UCT)',
  });

  final TextEditingController controller;

  /// Registro: obligatorio. Editar perfil: opcional (puede quedar vacío).
  final bool isRequired;

  /// Sombra dura bajo los campos (estilo de las tarjetas del perfil).
  final bool elevated;

  final String hint;

  @override
  State<UniversityCombobox> createState() => _UniversityComboboxState();
}

/// Opción del desplegable: una universidad o la entrada "Otra" (null).
class _ComboOption {
  const _ComboOption(this.university);
  final ChileUniversity? university;

  String get label => university?.name ?? kOtherUniversityLabel;
}

const _otherOption = _ComboOption(null);

/// Teclas con que RawAutocomplete mueve la opción destacada.
final _navigationKeys = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.pageDown,
};

class _UniversityComboboxState extends State<UniversityCombobox> {
  final _searchController = TextEditingController();
  final _otherController = TextEditingController();
  final _searchFocus = FocusNode();
  final _otherFocus = FocusNode();

  ChileUniversity? _selected;
  bool _isOther = false;

  /// Se movió por la lista con el teclado desde que entró al campo o desde lo
  /// último que escribió.
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _applyExternal(widget.controller.text);
    widget.controller.addListener(_onExternalChange);
    _searchFocus.onKeyEvent = _onSearchKey;
    _searchFocus.addListener(_onSearchFocusChange);
  }

  @override
  void didUpdateWidget(covariant UniversityCombobox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onExternalChange);
      widget.controller.addListener(_onExternalChange);
      _applyExternal(widget.controller.text);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onExternalChange);
    _searchController.dispose();
    _otherController.dispose();
    _searchFocus.dispose();
    _otherFocus.dispose();
    super.dispose();
  }

  String get _effectiveValue =>
      _selected?.name ?? (_isOther ? _otherController.text.trim() : '');

  /// Texto que muestra el buscador cuando hay una opción confirmada.
  String get _confirmedLabel =>
      _selected?.name ?? (_isOther ? kOtherUniversityLabel : '');

  void _applyExternal(String raw) {
    final value = raw.trim();
    final match = matchChileUniversity(value);
    if (match != null) {
      _selected = match;
      _isOther = false;
      _searchController.text = match.name;
    } else if (value.isNotEmpty) {
      _selected = null;
      _isOther = true;
      _searchController.text = kOtherUniversityLabel;
      _otherController.text = value;
    } else {
      _selected = null;
      _isOther = false;
      _searchController.clear();
      _otherController.clear();
    }
  }

  void _onExternalChange() {
    // Ignora el eco de nuestras propias escrituras.
    if (widget.controller.text.trim() == _effectiveValue) return;
    setState(() => _applyExternal(widget.controller.text));
  }

  void _publish() {
    final value = _effectiveValue;
    if (widget.controller.text != value) widget.controller.text = value;
  }

  void _onSelected(_ComboOption option) {
    setState(() {
      _selected = option.university;
      _isOther = option.university == null;
    });
    _publish();
    if (_isOther) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _otherFocus.requestFocus();
      });
    }
  }

  /// Escribir en el buscador invalida la opción confirmada hasta que se
  /// elija otra de la lista (evita guardar un texto a medio escribir).
  void _onSearchTyped(String text) {
    _navigated = false;
    if (text == _confirmedLabel) return;
    // Escribir el nombre oficial completo (o pegarlo/autocompletarlo)
    // equivale a elegirlo. Las siglas no: ahí se debe tocar la opción.
    final match = matchChileUniversity(text);
    final exactName =
        match != null &&
        normalizeUniversityText(match.name) == normalizeUniversityText(text);
    if (!exactName && _selected == null && !_isOther) return;
    setState(() {
      _selected = exactName ? match : null;
      _isOther = false;
    });
    _publish();
  }

  void _onSearchFocusChange() => _navigated = false;

  KeyEventResult _onSearchKey(FocusNode node, KeyEvent event) {
    if (event is! KeyUpEvent && _navigationKeys.contains(event.logicalKey)) {
      _navigated = true;
    }
    return KeyEventResult.ignored; // La destacada la mueve RawAutocomplete.
  }

  /// RawAutocomplete siempre tiene una opción destacada y la elige al enviar
  /// el campo. Sin haber escrito ni navegado, eso cambiaría la institución sin
  /// querer: se conserva lo que había, sea una universidad, "Otra" o nada.
  void _onSearchSubmitted(VoidCallback selectHighlighted) {
    if (_navigated || _searchController.text != _confirmedLabel) {
      selectHighlighted();
    }
  }

  Iterable<_ComboOption> _buildOptions(TextEditingValue value) {
    // Con la opción ya elegida se muestra la lista completa para poder
    // cambiarla sin borrar el texto a mano. La elegida va primero porque al
    // abrir se destaca la primera.
    final query = value.text == _confirmedLabel ? '' : value.text;
    final options = [
      for (final u in searchChileUniversities(query)) _ComboOption(u),
      _otherOption,
    ];
    final chosen = options.indexWhere((o) => o.label == value.text);
    if (chosen > 0) options.insert(0, options.removeAt(chosen));
    return options;
  }

  String? _validateSearch(String? text) {
    if (_selected != null || _isOther) return null;
    if ((text ?? '').trim().isNotEmpty) {
      return 'Elige una opción de la lista o "Otra"';
    }
    if (widget.isRequired) return 'Selecciona tu universidad o elige "Otra"';
    return null;
  }

  String? _validateOther(String? text) {
    final value = text?.trim() ?? '';
    if (value.isEmpty) {
      return widget.isRequired ? 'Escribe el nombre de tu institución' : null;
    }
    if (value.length < 3) return 'Ingresa una institución válida';
    return null;
  }

  Widget _wrapElevated(Widget child) {
    if (!widget.elevated) return child;
    return Container(
      decoration: BoxDecoration(boxShadow: AppShadows.badge),
      child: child,
    );
  }

  TextStyle get _fieldStyle => TextStyle(
    fontWeight: FontWeight.w700,
    fontSize: 14,
    color: AppColors.text,
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, constraints) => RawAutocomplete<_ComboOption>(
            textEditingController: _searchController,
            focusNode: _searchFocus,
            displayStringForOption: (o) => o.label,
            // El teclado en pantalla deja el campo pegado a él: la lista se
            // abre hacia donde haya lugar, para no taparlo.
            optionsViewOpenDirection: switch (Theme.of(context).platform) {
              TargetPlatform.android ||
              TargetPlatform.iOS => OptionsViewOpenDirection.mostSpace,
              _ => OptionsViewOpenDirection.down,
            },
            optionsBuilder: _buildOptions,
            onSelected: _onSelected,
            fieldViewBuilder: (context, controller, focusNode, onSubmit) {
              return _wrapElevated(
                TextFormField(
                  key: const ValueKey('university-combobox-search'),
                  controller: controller,
                  focusNode: focusNode,
                  textInputAction: TextInputAction.next,
                  inputFormatters: [LengthLimitingTextInputFormatter(200)],
                  style: _fieldStyle,
                  cursorColor: AppColors.text,
                  onChanged: _onSearchTyped,
                  onFieldSubmitted: (_) => _onSearchSubmitted(onSubmit),
                  validator: _validateSearch,
                  decoration: appInputDecoration(widget.hint).copyWith(
                    prefixIcon: Icon(
                      Icons.apartment_rounded,
                      size: 18,
                      color: AppColors.text,
                    ),
                    suffixIcon: Icon(
                      Icons.unfold_more_rounded,
                      color: AppColors.text,
                    ),
                  ),
                ),
              );
            },
            optionsViewBuilder: (context, onSelected, options) => _OptionsPanel(
              width: constraints.maxWidth,
              options: options.toList(),
              onSelected: onSelected,
            ),
          ),
        ),
        if (_isOther) ...[
          const SizedBox(height: AppDimens.spaceMd),
          const AppFieldLabel('NOMBRE DE TU INSTITUCIÓN'),
          const SizedBox(height: 6),
          _wrapElevated(
            TextFormField(
              key: const ValueKey('university-combobox-other'),
              controller: _otherController,
              focusNode: _otherFocus,
              textInputAction: TextInputAction.next,
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
              style: _fieldStyle,
              cursorColor: AppColors.text,
              onChanged: (_) => _publish(),
              validator: _validateOther,
              decoration: appInputDecoration('Ej. Instituto Profesional AIEP'),
            ),
          ),
        ],
      ],
    );
  }
}

class _OptionsPanel extends StatelessWidget {
  const _OptionsPanel({
    required this.width,
    required this.options,
    required this.onSelected,
  });

  final double width;
  final List<_ComboOption> options;
  final ValueChanged<_ComboOption> onSelected;

  @override
  Widget build(BuildContext context) {
    final highlighted = AutocompleteHighlightedOption.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: AppColors.surface,
        child: Container(
          width: width,
          constraints: const BoxConstraints(maxHeight: 280),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: [AppShadows.hard4],
          ),
          child: ListView.builder(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            itemCount: options.length,
            itemBuilder: (context, index) {
              final option = options[index];
              final u = option.university;
              return InkWell(
                key: ValueKey('university-option-${u?.acronym ?? 'other'}'),
                onTap: () => onSelected(option),
                child: Container(
                  color: index == highlighted
                      ? AppColors.accentYellow
                      : Colors.transparent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        u == null
                            ? Icons.edit_note_rounded
                            : Icons.school_rounded,
                        size: 18,
                        color: index == highlighted
                            ? AppColors.onAccent
                            : AppColors.text,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          u == null ? 'Otra (escribir mi institución)' : u.name,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: index == highlighted
                                ? AppColors.onAccent
                                : AppColors.text,
                          ),
                        ),
                      ),
                      if (u != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            border: Border.all(
                              color: AppColors.outline,
                              width: 1.5,
                            ),
                          ),
                          child: Text(
                            u.acronym,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: AppColors.text,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
