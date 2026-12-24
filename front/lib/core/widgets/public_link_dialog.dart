import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'neobrutalism.dart';

/// Muestra el enlace público inmutable recién creado y permite copiarlo.
/// Devuelve `true` si el usuario lo copió.
Future<bool?> showPublicLinkDialog({
  required BuildContext context,
  required String url,
  required String description,
}) {
  return showNeobrutalistDialog<bool>(
    context: context,
    dialog: PublicLinkDialog(url: url, description: description),
  );
}

class PublicLinkDialog extends StatelessWidget {
  const PublicLinkDialog({
    super.key,
    required this.url,
    required this.description,
  });

  final String url;
  final String description;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Enlace público',
      cancelLabel: 'Cerrar',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            description,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          SelectableText(
            url,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          NeobrutalistButton(
            label: 'Copiar enlace',
            icon: Icons.copy_rounded,
            expand: true,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
    );
  }
}
