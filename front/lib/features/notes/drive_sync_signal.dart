import 'package:flutter/foundation.dart';

/// Señal ligera para pedir a la pantalla de apuntes una sincronización cuando
/// Drive se conecta desde otra pantalla sin desmontar la lista.
class DriveSyncSignal {
  DriveSyncSignal._();

  static final ValueNotifier<int> requests = ValueNotifier<int>(0);
  static final ValueNotifier<int> localRefreshes = ValueNotifier<int>(0);

  /// Sincronizaciones de apuntes en vuelo por dueño. «Guardar copia local»
  /// espera aquí para no fotografiar la DB antes de que terminen de subirse
  /// los adjuntos recién creados.
  static final Map<String, Set<Future<void>>> _pendingByOwner =
      <String, Set<Future<void>>>{};

  static void requestSync() => requests.value++;

  static void requestLocalRefresh() => localRefreshes.value++;

  static void trackPending(String? ownerId, Future<void> future) {
    final key = ownerId ?? '';
    final pending = _pendingByOwner.putIfAbsent(key, () => <Future<void>>{});
    pending.add(future);
    future
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          pending.remove(future);
          if (pending.isEmpty) _pendingByOwner.remove(key);
        });
  }

  static Future<void> waitForPending(
    String? ownerId, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final pending = _pendingByOwner[ownerId ?? ''];
    if (pending == null || pending.isEmpty) return;
    final futures = pending.toList(growable: false);
    try {
      await Future.wait(
        futures.map(
          (future) =>
              future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        ),
      ).timeout(timeout, onTimeout: () => <void>[]);
    } catch (_) {
      // El backup sigue: si una sincronización falla, la copia local existente
      // (incluidos los pending) sigue siendo la fuente de verdad.
    }
  }
}
