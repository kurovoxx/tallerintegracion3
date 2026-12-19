import 'package:flutter/material.dart';

import '../../core/models/profile_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/user_avatar.dart';
import '../academic/public_profile_screen.dart';

/// Identidad pública del autor de un apunte compartido en un grupo.
///
/// Reutiliza el patrón de las tarjetas públicas: muestra foto/iniciales y
/// nombre visible (nunca UUID, correo ni datos privados) como metadata de
/// autoría, sin borde, fondo ni sombra de botón. Cuando el backend resolvió un
/// `author_public_id` válido, avatar y nombre comparten un objetivo sutil que
/// abre el perfil público mediante [openPublicProfile]; sin código muestra un
/// fallback estático «Autor»/nombre.
class GroupNoteAuthor extends StatefulWidget {
  const GroupNoteAuthor({
    super.key,
    required this.publicId,
    required this.displayName,
    this.photoUrl,
    this.onOpenProfile,
  });

  /// Código público de 12 caracteres; se valida antes de navegar.
  final String? publicId;

  /// Nombre visible del autor, ya libre de datos privados.
  final String? displayName;

  /// Foto o miniatura pública (el DTO solo conserva data URL de imagen).
  final String? photoUrl;

  /// Inyectable en pruebas; nil usa [openPublicProfile].
  final ValueChanged<String>? onOpenProfile;

  @override
  State<GroupNoteAuthor> createState() => _GroupNoteAuthorState();
}

class _GroupNoteAuthorState extends State<GroupNoteAuthor> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final code = normalizePublicId(widget.publicId ?? '');
    final name = widget.displayName?.trim() ?? '';
    final label = name.isNotEmpty
        ? name
        : (code != null ? 'Autor $code' : 'Autor');
    final avatarName = name.isNotEmpty ? name : '?';

    // Metadata de autoría: sin fondo, borde ni sombra en reposo. El hover es
    // sutil (tinte bajo + subrayado) para no competir con los botones de acción.
    final content = AnimatedContainer(
      key: code != null ? ValueKey('group-note-author-hover-$code') : null,
      duration: AppMotion.fast,
      curve: AppMotion.standard,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      decoration: BoxDecoration(
        color: _hovered ? AppColors.surfaceLow : null,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          UserAvatar(
            name: avatarName,
            size: 22,
            photoUrl: widget.photoUrl,
            fontSize: 9,
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            border: Border.all(color: AppColors.outline, width: 1.5),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: _hovered ? AppColors.accentBlueDeep : AppColors.text,
                decoration: _hovered
                    ? TextDecoration.underline
                    : TextDecoration.none,
                decorationColor: AppColors.accentBlueDeep,
                decorationThickness: 1.5,
              ),
            ),
          ),
        ],
      ),
    );

    if (code == null) {
      return Semantics(
        label: name.isNotEmpty ? 'Autor: $name' : 'Autor',
        child: content,
      );
    }

    return Semantics(
      button: true,
      label: name.isNotEmpty
          ? 'Ver perfil de $name'
          : 'Ver perfil del autor $code',
      excludeSemantics: true,
      child: Tooltip(
        message: 'Ver perfil y apuntes del autor',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            key: ValueKey('group-note-author-link-$code'),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            hoverColor: AppColors.surfaceLow,
            splashColor: AppColors.surfaceLow,
            highlightColor: AppColors.surfaceLow,
            onTap: () {
              if (widget.onOpenProfile != null) {
                widget.onOpenProfile!(code);
                return;
              }
              openPublicProfile(context, code);
            },
            child: content,
          ),
        ),
      ),
    );
  }
}
