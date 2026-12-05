# GET /subject-names/suggest

## Req
- Método: `GET`, ruta: `/subject-names/suggest` (protegida, `back/infacadem/cmd/server/main.go`).
- Headers: `Authorization: Bearer <access_token>`. Sin body.
- Query: `q` (texto que escribe el estudiante, se recorta a 120 caracteres) y `ai` opcional (`true`/`1`) para pedir el fallback de IA.

## Res
- `200`:
  ```json
  {
    "query": "calc 2",
    "normalized": "calc 2",
    "recommended": {"name": "Cálculo II", "score": 0.95, "source": "catalog"},
    "similar": [{"name": "Cálculo Diferencial", "score": 0.52, "source": "catalog"}],
    "ai_available": false,
    "ai_used": false
  }
  ```
  - `recommended` es `null` si ningún candidato llega a 0.75 de confianza; `similar` siempre es lista (máx. 6, puntaje ≥ 0.45).
  - `source`: `catalog` (`academic.subject_name_catalog`), `frequent` (nombre usado por ≥ 3 usuarios distintos) o `ai`.
  - `ai_available`: hay `AI_SERVICE_URL` y la mejor coincidencia local es < 0.6. `ai_used`: se consultó la IA (solo con `ai=true`).
  - Consultas de menos de 2 caracteres útiles devuelven listas vacías sin tocar la BD.
- `401`: `{"error":{"code":"unauthorized|invalid_token|token_expired","message":"..."}}`.
- `500`: `{"error":{"code":"internal_error",...}}` solo si el catálogo no se puede leer y no hay copia en caché.

## Invocación (Front / Otros Servicios)
- **Frontend Flutter:** `front/lib/features/academic/academic_api.dart` (`suggestSubjectNames`), usado por `front/lib/features/academic/subject_name_field.dart` en el diálogo de crear curso.
- **Otros Microservicios:** infacadem llama a `POST {AI_SERVICE_URL}/ai/generate` de `back/ai` reenviando el JWT del usuario, con timeout de 4 s. Si falla, la respuesta sale sin recomendación de IA.

## Flujo
- `subject_names_handler.go` (`Suggest`) → `subject_name_service.go` (`SubjectNameService.Suggest`): normaliza (minúsculas, sin tildes, romanos→arábigos, abreviaturas como `calc`, `prog`, `poo`, `bd`), puntúa por exacto/prefijo/prefijo por palabra/similitud difusa (bigramas y Levenshtein), castiga números distintos y cachea los candidatos 10 min (`subject_name_repository.go`). La respuesta de IA se limpia y se cachea por consulta normalizada.

## Tests
- `back/infacadem/internal/service/subject_name_service_test.go`, `ai_name_client_test.go`.
- `back/infacadem/internal/handler/http/subject_names_handler_test.go`.
