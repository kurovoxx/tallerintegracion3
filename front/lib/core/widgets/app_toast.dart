import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Key del aviso de éxito para pruebas y localización en el overlay raíz.
const Key kAppSuccessToastKey = Key('app-toast-success');

/// Muestra una confirmación breve de éxito por encima de diálogos y bottom
/// sheets, sin bloquear la interacción con la pantalla que queda debajo.
///
/// Se inserta en el overlay raíz para no quedar oculta detrás de rutas modales
/// (el `ScaffoldMessenger` vive en la ruta de la pantalla base). Se cierra
/// sola tras [duration].
void showAppSuccessToast(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 3),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  late final OverlayEntry entry;
  var removed = false;
  void remove() {
    if (removed) return;
    removed = true;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (_) => _AppSuccessToast(
      message: message,
      duration: duration,
      onDismiss: remove,
    ),
  );
  overlay.insert(entry);
}

class _AppSuccessToast extends StatefulWidget {
  const _AppSuccessToast({
    required this.message,
    required this.duration,
    required this.onDismiss,
  });

  final String message;
  final Duration duration;
  final VoidCallback onDismiss;

  @override
  State<_AppSuccessToast> createState() => _AppSuccessToastState();
}

class _AppSuccessToastState extends State<_AppSuccessToast> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, () {
      if (mounted) widget.onDismiss();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(
            AppDimens.spaceLg,
            0,
            AppDimens.spaceLg,
            AppDimens.spaceLg,
          ),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Semantics(
              liveRegion: true,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  key: kAppSuccessToastKey,
                  constraints: const BoxConstraints(maxWidth: 520),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.success,
                    border: Border.all(
                      color: AppColors.outline,
                      width: AppDimens.borderWidthThick,
                    ),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                    boxShadow: AppShadows.card,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: AppColors.text,
                      ),
                      const SizedBox(width: AppDimens.spaceSm),
                      Flexible(
                        child: Text(
                          widget.message,
                          style: TextStyle(
                            color: AppColors.text,
                            fontWeight: FontWeight.w900,
                            fontSize: 13,
                            height: 1.25,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
