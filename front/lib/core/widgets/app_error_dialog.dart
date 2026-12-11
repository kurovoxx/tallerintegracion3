import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'neobrutalism.dart';

const String kAppErrorDialogTitle = 'No se pudo completar';

/// Muestra un error de la app en un diálogo neobrutalista con botón «Ok».
///
/// Centraliza el patrón para que cualquier fallo de una acción se explique en
/// lenguaje para el usuario, en vez de mostrar códigos HTTP en un SnackBar.
Future<void> showAppErrorDialog(
  BuildContext context, {
  required String message,
  String title = kAppErrorDialogTitle,
}) {
  return showNeobrutalistDialog<void>(
    context: context,
    dialog: NeobrutalistDialog(
      title: title,
      confirmLabel: 'Ok',
      content: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline_rounded, color: AppColors.error, size: 28),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                height: 1.4,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
      onConfirm: () {},
    ),
  );
}
