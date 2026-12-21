-- Carrera del usuario (identity.profiles.career). Campo opcional, texto
-- libre con sugerencias desde la app (misma lista de carreras que las
-- etiquetas de apuntes). Se usa en registro, perfil y filtros académicos.
ALTER TABLE identity.profiles
    ADD COLUMN IF NOT EXISTS career varchar(200);
