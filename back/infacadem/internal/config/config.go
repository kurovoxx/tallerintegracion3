package config

import (
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/joho/godotenv"
)

// Config concentra las variables de entorno del servicio Academic.
// Sin secretos hardcodeados: todo llega por entorno (o .env local).
type Config struct {
	DatabaseURL string
	Port        string
	// JWTSecret es el secreto HS256 compartido con auth para validar
	// access tokens localmente. Nunca hardcodeado: solo entorno.
	JWTSecret string
	// GRPCPort es el puerto del servidor gRPC (GetSubject para Notes).
	GRPCPort string
	// AIServiceURL (opcional) apunta a back/ai, p. ej. http://ai:8084. Vacío
	// = sin fallback de IA en las sugerencias de nombres de ramo.
	AIServiceURL string

	// Recordatorios de evaluaciones por correo (5_4_4). El worker solo
	// arranca con SMTP completo e IDENTITY_GRPC_ADDR; si falta algo se
	// registra el motivo y el resto del servicio sigue igual.
	EvaluationRemindersEnabled bool          // EVALUATION_REMINDERS_ENABLED (true)
	EvaluationReminderSendHour int           // EVALUATION_REMINDER_SEND_HOUR (9, hora de Chile)
	EvaluationReminderSecond   int           // EVALUATION_REMINDER_SECOND_HOUR (20): resumen adicional
	EvaluationReminderCutoff   int           // EVALUATION_REMINDER_CUTOFF_HOUR (22): nada desde esta hora
	EvaluationReminderInterval time.Duration // EVALUATION_REMINDER_INTERVAL (5m, mínimo 1m)
	EvaluationReminderLease    time.Duration // EVALUATION_REMINDER_LEASE (5m, mínimo 1m)
	EvaluationReminderRetry    time.Duration // EVALUATION_REMINDER_RETRY_DELAY (5m, mínimo 1m): 1.er reintento, luego x2
	EvaluationReminderShutdown time.Duration // EVALUATION_REMINDER_SHUTDOWN_TIMEOUT (20s, 1s a 5m)
	IdentityGRPCAddr           string        // IDENTITY_GRPC_ADDR, p. ej. auth:9080
	InternalAPIKey             string        // INTERNAL_API_KEY (x-internal-key hacia Auth)
	SMTPHost                   string        // SMTP_HOST (smtp.gmail.com)
	SMTPPort                   string        // SMTP_PORT (587)
	SMTPUsername               string        // SMTP_USERNAME
	SMTPPassword               string        // SMTP_PASSWORD; vacío = sin envío
	SMTPFrom                   string        // SMTP_FROM; vacío = SMTP_USERNAME
	SMTPFromName               string        // SMTP_FROM_NAME; vacío = "Sigma Academy"
	SMTPTLSMode                string        // SMTP_TLS_MODE: starttls (587) o tls (465)
}

// Load lee .env (si existe) y el entorno, aplicando defaults.
// Nunca falla: sin .env ni vars, devuelve defaults sanos.
func Load() *Config {
	candidates := []string{
		".env",
		"../../.env",
		"../../../.env",
		filepath.Join("..", "..", "..", ".env"),
	}
	for _, p := range candidates {
		if _, err := os.Stat(p); err == nil {
			if err := godotenv.Load(p); err == nil {
				log.Printf("config: cargado .env desde %s", p)
				break
			}
		}
	}
	_ = godotenv.Load()

	cfg := &Config{
		DatabaseURL:  os.Getenv("DATABASE_URL"),
		Port:         os.Getenv("PORT"),
		JWTSecret:    os.Getenv("JWT_SECRET"),
		GRPCPort:     os.Getenv("GRPC_PORT"),
		AIServiceURL: os.Getenv("AI_SERVICE_URL"),
	}
	if cfg.Port == "" {
		cfg.Port = "8081"
	}
	if cfg.GRPCPort == "" {
		cfg.GRPCPort = "9081"
	}
	cfg.EvaluationRemindersEnabled = envBool("EVALUATION_REMINDERS_ENABLED", true)
	cfg.EvaluationReminderSendHour = envInt("EVALUATION_REMINDER_SEND_HOUR", 9, 1, 23)
	cfg.EvaluationReminderSecond = envInt("EVALUATION_REMINDER_SECOND_HOUR", 20, 1, 23)
	cfg.EvaluationReminderCutoff = envInt("EVALUATION_REMINDER_CUTOFF_HOUR", 22, 1, 24)
	cfg.EvaluationReminderInterval = envDuration("EVALUATION_REMINDER_INTERVAL", 5*time.Minute, time.Minute, 24*time.Hour)
	cfg.EvaluationReminderLease = envDuration("EVALUATION_REMINDER_LEASE", 5*time.Minute, time.Minute, time.Hour)
	cfg.EvaluationReminderRetry = envDuration("EVALUATION_REMINDER_RETRY_DELAY", 5*time.Minute, time.Minute, 6*time.Hour)
	cfg.EvaluationReminderShutdown = envDuration("EVALUATION_REMINDER_SHUTDOWN_TIMEOUT", 20*time.Second, time.Second, 5*time.Minute)
	cfg.IdentityGRPCAddr = strings.TrimSpace(os.Getenv("IDENTITY_GRPC_ADDR"))
	cfg.InternalAPIKey = strings.TrimSpace(os.Getenv("INTERNAL_API_KEY"))
	cfg.SMTPHost = envDefault("SMTP_HOST", "smtp.gmail.com")
	cfg.SMTPPort = envDefault("SMTP_PORT", "587")
	cfg.SMTPUsername = strings.TrimSpace(os.Getenv("SMTP_USERNAME"))
	cfg.SMTPPassword = os.Getenv("SMTP_PASSWORD")
	cfg.SMTPFrom = strings.TrimSpace(os.Getenv("SMTP_FROM"))
	cfg.SMTPFromName = strings.TrimSpace(os.Getenv("SMTP_FROM_NAME"))
	cfg.SMTPTLSMode = strings.TrimSpace(os.Getenv("SMTP_TLS_MODE"))
	if cfg.JWTSecret == "" {
		cfg.JWTSecret = "dev-jwt-secret-change-me"
		log.Print("config: JWT_SECRET no seteado, usando fallback (no usar en prod)")
	}
	return cfg
}

func envDefault(name, def string) string {
	if v := strings.TrimSpace(os.Getenv(name)); v != "" {
		return v
	}
	return def
}

// envBool: "true/1/yes" o "false/0/no"; vacío o inválido = def (inválido se
// registra para no fallar en silencio).
func envBool(name string, def bool) bool {
	raw := strings.ToLower(strings.TrimSpace(os.Getenv(name)))
	switch raw {
	case "":
		return def
	case "true", "1", "yes":
		return true
	case "false", "0", "no":
		return false
	}
	log.Printf("config: %s inválido, usando %v", name, def)
	return def
}

func envInt(name string, def, lo, hi int) int {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return def
	}
	v, err := strconv.Atoi(raw)
	if err != nil || v < lo || v > hi {
		log.Printf("config: %s inválido, usando %d", name, def)
		return def
	}
	return v
}

func envDuration(name string, def, lo, hi time.Duration) time.Duration {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return def
	}
	v, err := time.ParseDuration(raw)
	if err != nil || v < lo || v > hi {
		log.Printf("config: %s inválido (entre %s y %s), usando %s", name, lo, hi, def)
		return def
	}
	return v
}
