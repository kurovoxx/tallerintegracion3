-- Rol de plataforma y estado de cuenta (5_2_1, panel de administración).
-- platform_role es independiente del rol admin de grupos (social.group_memberships.role).
-- El primer admin se promueve con PLATFORM_ADMIN_EMAILS (ver endpointDoc/Auth/Admin/ADMIN-panel.md);
-- también se puede hacer a mano:
--   UPDATE identity.users SET platform_role = 'admin' WHERE email = 'tu@correo.cl';
-- Idempotente: se aplica también sobre bases creadas con init.sql.
ALTER TABLE identity.users
    ADD COLUMN IF NOT EXISTS platform_role varchar(20) NOT NULL DEFAULT 'user';
ALTER TABLE identity.users
    ADD COLUMN IF NOT EXISTS status varchar(20) NOT NULL DEFAULT 'active';
ALTER TABLE identity.users
    ADD COLUMN IF NOT EXISTS suspended_at timestamptz;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_platform_role_check') THEN
        ALTER TABLE identity.users ADD CONSTRAINT users_platform_role_check
            CHECK (platform_role IN ('user', 'admin'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_status_check') THEN
        ALTER TABLE identity.users ADD CONSTRAINT users_status_check
            CHECK (status IN ('active', 'suspended'));
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_users_platform_role
    ON identity.users (platform_role) WHERE platform_role <> 'user';
CREATE INDEX IF NOT EXISTS idx_users_status_suspended
    ON identity.users (status) WHERE status <> 'active';
