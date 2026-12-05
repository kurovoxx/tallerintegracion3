import 'package:flutter/foundation.dart';

/// Señal ligera para pedir a la pantalla de apuntes una sincronización cuando
/// Drive se conecta desde otra pantalla sin desmontar la lista.
class DriveSyncSignal {
  DriveSyncSignal._();

  static final ValueNotifier<int> requests = ValueNotifier<int>(0);
  static final ValueNotifier<int> localRefreshes = ValueNotifier<int>(0);

  static void requestSync() => requests.value++;

  static void requestLocalRefresh() => localRefreshes.value++;
}
