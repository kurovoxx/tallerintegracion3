package config

import (
	"testing"
	"time"
)

// reminderEnv son todas las variables del worker de recordatorios; los tests
// las vacían para no depender del entorno de quien los corre.
var reminderEnv = []string{
	"EVALUATION_REMINDERS_ENABLED", "EVALUATION_REMINDER_SEND_HOUR", "EVALUATION_REMINDER_SECOND_HOUR",
	"EVALUATION_REMINDER_CUTOFF_HOUR", "EVALUATION_REMINDER_INTERVAL", "EVALUATION_REMINDER_LEASE",
	"EVALUATION_REMINDER_RETRY_DELAY", "EVALUATION_REMINDER_SHUTDOWN_TIMEOUT",
	"IDENTITY_GRPC_ADDR", "INTERNAL_API_KEY", "SMTP_HOST", "SMTP_PORT", "SMTP_USERNAME",
	"SMTP_PASSWORD", "SMTP_FROM", "SMTP_FROM_NAME", "SMTP_TLS_MODE",
}

func clearReminderEnv(t *testing.T) {
	t.Helper()
	for _, k := range reminderEnv {
		t.Setenv(k, "")
	}
}

func TestLoad_HorarioYTiemposDelWorkerPorDefecto(t *testing.T) {
	clearReminderEnv(t)
	cfg := Load()
	if cfg.EvaluationReminderSendHour != 9 || cfg.EvaluationReminderSecond != 20 || cfg.EvaluationReminderCutoff != 22 {
		t.Fatalf("horario por defecto 9/20/22: %d/%d/%d", cfg.EvaluationReminderSendHour, cfg.EvaluationReminderSecond, cfg.EvaluationReminderCutoff)
	}
	if cfg.EvaluationReminderInterval != 5*time.Minute || cfg.EvaluationReminderLease != 5*time.Minute ||
		cfg.EvaluationReminderRetry != 5*time.Minute || cfg.EvaluationReminderShutdown != 20*time.Second {
		t.Fatalf("tiempos por defecto: %+v", cfg)
	}
	if cfg.SMTPHost != "smtp.gmail.com" || cfg.SMTPPort != "587" {
		t.Fatalf("SMTP por defecto: %s:%s", cfg.SMTPHost, cfg.SMTPPort)
	}
}

func TestLoad_HorarioYTiemposExplicitos(t *testing.T) {
	clearReminderEnv(t)
	t.Setenv("EVALUATION_REMINDER_SEND_HOUR", "8")
	t.Setenv("EVALUATION_REMINDER_SECOND_HOUR", "19")
	t.Setenv("EVALUATION_REMINDER_CUTOFF_HOUR", "21")
	t.Setenv("EVALUATION_REMINDER_INTERVAL", "1m")
	t.Setenv("EVALUATION_REMINDER_LEASE", "2m")
	t.Setenv("EVALUATION_REMINDER_RETRY_DELAY", "1m")
	t.Setenv("EVALUATION_REMINDER_SHUTDOWN_TIMEOUT", "45s")
	cfg := Load()
	if cfg.EvaluationReminderSendHour != 8 || cfg.EvaluationReminderSecond != 19 || cfg.EvaluationReminderCutoff != 21 ||
		cfg.EvaluationReminderInterval != time.Minute || cfg.EvaluationReminderLease != 2*time.Minute ||
		cfg.EvaluationReminderRetry != time.Minute || cfg.EvaluationReminderShutdown != 45*time.Second {
		t.Fatalf("valores explícitos: %+v", cfg)
	}
}

func TestLoad_ValoresInvalidosUsanElPorDefecto(t *testing.T) {
	clearReminderEnv(t)
	for k, v := range map[string]string{
		"EVALUATION_REMINDER_SEND_HOUR":        "0",
		"EVALUATION_REMINDER_SECOND_HOUR":      "veinte",
		"EVALUATION_REMINDER_CUTOFF_HOUR":      "25",
		"EVALUATION_REMINDER_INTERVAL":         "10s", // mínimo 1m
		"EVALUATION_REMINDER_LEASE":            "2h",  // máximo 1h
		"EVALUATION_REMINDER_RETRY_DELAY":      "-5m",
		"EVALUATION_REMINDER_SHUTDOWN_TIMEOUT": "10m", // máximo 5m
	} {
		t.Setenv(k, v)
	}
	cfg := Load()
	if cfg.EvaluationReminderSendHour != 9 || cfg.EvaluationReminderSecond != 20 || cfg.EvaluationReminderCutoff != 22 ||
		cfg.EvaluationReminderInterval != 5*time.Minute || cfg.EvaluationReminderLease != 5*time.Minute ||
		cfg.EvaluationReminderRetry != 5*time.Minute || cfg.EvaluationReminderShutdown != 20*time.Second {
		t.Fatalf("inválidos deben volver a los valores por defecto: %+v", cfg)
	}
}
