-- Integración con GitHub (GitHub App + webhooks) por grupo/proyecto.
--
-- github_install_states: estado anti-CSRF de un solo uso que liga el flujo de
--   instalación (redirect de GitHub) al grupo y al admin que lo inició.
-- github_integrations: una conexión por grupo: la instalación de la GitHub App
--   (installation_id) y el repositorio elegido. No se guardan tokens: los
--   tokens de instalación se piden a GitHub cuando se necesitan (duran 1 h).
-- github_events: eventos recibidos por webhook (push, issues, pull_request)
--   ya resumidos para el feed del grupo. (group_id, delivery_id) evita
--   duplicados cuando GitHub reintenta una entrega.
BEGIN;

CREATE TABLE IF NOT EXISTS social.github_install_states (
    state varchar(64) PRIMARY KEY,
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    user_id uuid NOT NULL,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_github_install_states_expires
    ON social.github_install_states (expires_at);

CREATE TABLE IF NOT EXISTS social.github_integrations (
    group_id uuid PRIMARY KEY REFERENCES social.groups(id) ON DELETE CASCADE,
    installation_id bigint NOT NULL,
    repo_id bigint,
    repo_full_name varchar(200),
    repo_html_url text,
    default_branch varchar(255),
    connected_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_github_integrations_installation
    ON social.github_integrations (installation_id);
CREATE INDEX IF NOT EXISTS idx_github_integrations_repo
    ON social.github_integrations (repo_id);

CREATE TABLE IF NOT EXISTS social.github_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    delivery_id varchar(100) NOT NULL,
    event_type varchar(50) NOT NULL,
    action varchar(50),
    title text NOT NULL,
    actor varchar(100),
    url text,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT github_events_group_delivery_key UNIQUE (group_id, delivery_id)
);
CREATE INDEX IF NOT EXISTS idx_github_events_group_created
    ON social.github_events (group_id, created_at DESC);

COMMIT;
