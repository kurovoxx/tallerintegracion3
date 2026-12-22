-- FCM: un token activo por instalación. La cola se confirma con la notificación.
CREATE TABLE IF NOT EXISTS social.push_devices (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    token text NOT NULL UNIQUE CHECK (octet_length(token) BETWEEN 20 AND 2048),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS push_devices_user ON social.push_devices(user_id);

CREATE TABLE IF NOT EXISTS social.push_jobs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    device_id uuid NOT NULL REFERENCES social.push_devices(id) ON DELETE CASCADE,
    notification_id uuid REFERENCES social.meeting_notifications(id) ON DELETE CASCADE,
    invitation_id uuid REFERENCES social.group_invitations(id) ON DELETE CASCADE,
    attempts integer NOT NULL DEFAULT 0,
    due_at timestamptz NOT NULL DEFAULT now(),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (num_nonnulls(notification_id, invitation_id) = 1)
);
CREATE INDEX IF NOT EXISTS push_jobs_due ON social.push_jobs(due_at);

CREATE OR REPLACE FUNCTION social.enqueue_push() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TABLE_NAME = 'meeting_notifications' THEN
        INSERT INTO social.push_jobs(device_id, notification_id)
        SELECT id, NEW.id FROM social.push_devices WHERE user_id = NEW.user_id;
    ELSIF NEW.status = 'pending' THEN
        INSERT INTO social.push_jobs(device_id, invitation_id)
        SELECT id, NEW.id FROM social.push_devices WHERE user_id = NEW.invited_user_id;
    END IF;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS push_meeting ON social.meeting_notifications;
CREATE TRIGGER push_meeting AFTER INSERT ON social.meeting_notifications
    FOR EACH ROW EXECUTE FUNCTION social.enqueue_push();
DROP TRIGGER IF EXISTS push_invitation ON social.group_invitations;
CREATE TRIGGER push_invitation AFTER INSERT ON social.group_invitations
    FOR EACH ROW EXECUTE FUNCTION social.enqueue_push();
