CREATE TABLE IF NOT EXISTS academic.calendar_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    title varchar(200) NOT NULL,
    event_type varchar(24) NOT NULL
        CHECK (event_type IN ('delivery', 'exam', 'reminder', 'other')),
    event_date date NOT NULL,
    description text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_calendar_events_user_date
    ON academic.calendar_events (user_id, event_date);
