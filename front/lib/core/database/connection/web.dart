import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';

/// Conexión para Web usando WasmDatabase (IndexedDB / OPFS cuando esté disponible).
///
/// Requiere tener `sqlite3.wasm` y `drift_worker.js` en `web/` (ver https://drift.simonbinder.eu/web/).
/// Estos archivos ya están en `web/` (copiados desde drift 2.34.4) y
/// `flutter build web` los copia automáticamente a `build/web/`.
QueryExecutor openConnection() {
  return LazyDatabase(() async {
    final result = await WasmDatabase.open(
      databaseName: 'sigma_academy',
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
    );
    return result.resolvedExecutor;
  });
}
