# `PATCH /profile/me`


Actualiza parcialmente los campos del perfil personal del usuario autenticado.

## 1. Req (Petición)
- **Método y Ruta:** `PATCH /profile/me` (Protegida con JWT; `back/auth/cmd/server/main.go:108`).
- **Headers Requeridos:** `Authorization: Bearer <access_token>`, `Content-Type: application/json`.
- **Cuerpo (Body - campos opcionales):**
  ```json
  {
    "display_name": "Juan P.",
    "photo_url": "data:image/png;base64,iVBORw0KGgo...",
    "photo_thumb_url": "data:image/png;base64,iVBORw0KGgo...",
    "phone": "+56987654321",
    "institution": "Universidad Católica de Temuco",
    "career": "Ingeniería Civil Informática",
    "description": "Nueva descripción de perfil",
    "visibility": "public"
  }
  ```
- **Validaciones:** `display_name` 1-100 caracteres si está presente; `visibility` debe ser `public` o `private`; `institution` y `career` admiten 0-200 caracteres (`""` o espacios los borran a `NULL`); `photo_url` acepta una URL remota de hasta 500 caracteres o una data URL `data:image/...;base64,...` de hasta 2.000.000 caracteres; `photo_thumb_url` acepta una URL remota corta o una data URL de hasta 120.000 caracteres. `""` borra la foto/miniatura (`NULL`). Si se actualiza `photo_url` sin enviar `photo_thumb_url`, la miniatura anterior se borra para evitar un recorte viejo.

## 2. Res (Respuestas y Códigos HTTP)
- **`200 OK`:** Perfil completo actualizado.
- **`400 Bad Request`:** `invalid_body`, visibilidad no permitida, `invalid_photo_url`, `invalid_photo_thumb_url`, `invalid_institution` o `invalid_career`.
- **`401 Unauthorized`:** Token ausente o expirado.

## 3. Invocación (Front / Otros Servicios)
- **Frontend Flutter:**
  - Cliente API: `front/lib/core/services/profile_service.dart:111` (`updateProfile(patch)`).
  - Pantalla: `front/lib/features/academic/profile_screen.dart:222` (`_saveProfileChanges`).

## 4. Flujo Técnico (Paso a Paso)
1. `ProfileHandler.PatchProfile` (`profile_handler.go:80`) valida payload JSON.
2. `ProfileService.UpdateProfile` sanitiza strings y valida rangos.
3. `ProfileRepository.Update`: ejecuta `UPDATE identity.profiles SET ... WHERE user_id = $1 RETURNING ...`.

## 5. Dependencias y Datos Afectados
- **Tablas PostgreSQL:** `identity.profiles` (`photo_url`, `photo_thumb_url`).

## 6. Tests Asociados
- **Unitarios:** `back/auth/internal/handler/http/profile_handler_test.go` (`TestPatchProfile_Success`).
