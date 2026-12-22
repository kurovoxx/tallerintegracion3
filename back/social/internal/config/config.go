package config

import (
	"log"
	"os"
	"path/filepath"

	"github.com/joho/godotenv"
)

type Config struct {
	FCMProjectID     string
	FCMCredentials   string // JSON de la cuenta de servicio; vacío = credenciales por defecto
	DatabaseURL      string
	DirectURL        string
	SupabaseURL      string
	SupabaseKey      string
	JWTSecret        string
	Port             string
	GRPCPort         string // servidor gRPC servicio-a-servicio (SocialService)
	AuthBaseURL      string // base del servicio Auth para el gateway interno de Calendar
	InternalKey      string // secreto X-Internal-Key compartido con Auth
	CalendarMode     string // "mock" (default, sin Google) o "real"
	StreamAPIKey     string // API key de Stream (solo backend, jamás al front)
	SMTPHost         string // SMTP para avisos por mail (tarea 3_5_15)
	SMTPPort         string
	SMTPUsername     string // remitente noreply
	SMTPPassword     string
	IdentityGRPCAddr string // dirección gRPC de Identity (tarea 3_4_3), ej. "auth:9080"
	NotesGRPCAddr    string // limpieza durable de shares durante borrado de cuenta
	StreamSecret     string // API secret de Stream para firmar tokens server-side
	StreamMode       string // "mock" (default, sin Stream) o "real"

	// GitHub App + webhooks (todo opcional: sin esto la integración responde
	// 503 github_not_configured y el resto del servicio sigue igual).
	GitHubAppID          string
	GitHubAppSlug        string
	GitHubClientID       string
	GitHubClientSecret   string
	GitHubPrivateKey     string // PEM (admite \n literales)
	GitHubPrivateKeyPath string // alternativa: ruta a un .pem montado
	GitHubWebhookSecret  string
	GitHubAPIBaseURL     string // default https://api.github.com
	GitHubReturnURL      string // front al que vuelve el callback de instalación
}

func Load() *Config {
	// Mismo patrón de notes/auth: intenta cargar .env desde varias ubicaciones
	// relativas para que `go run ./cmd/server` funcione parado en back/social/.
	candidates := []string{
		".env",
		"../../.env",
		"../../../.env",
		filepath.Join("..", "..", "..", ".env"),
		"../auth/.env",
		"../../auth/.env",
		filepath.Join("..", "auth", ".env"),
	}
	for _, p := range candidates {
		if _, err := os.Stat(p); err == nil {
			if err := godotenv.Load(p); err == nil {
				log.Printf("config social: cargado .env desde %s", p)
				break
			}
		}
	}
	_ = godotenv.Load()

	cfg := &Config{
		DatabaseURL:      os.Getenv("DATABASE_URL"),
		FCMProjectID:     os.Getenv("FCM_PROJECT_ID"),
		FCMCredentials:   os.Getenv("FCM_CREDENTIALS_JSON"),
		DirectURL:        os.Getenv("DIRECT_URL"),
		SupabaseURL:      os.Getenv("SUPABASE_URL"),
		SupabaseKey:      os.Getenv("SQL_API_KEY"),
		JWTSecret:        os.Getenv("JWT_SECRET"),
		Port:             os.Getenv("SOCIAL_PORT"),
		AuthBaseURL:      os.Getenv("AUTH_BASE_URL"),
		IdentityGRPCAddr: os.Getenv("IDENTITY_GRPC_ADDR"),
		NotesGRPCAddr:    os.Getenv("NOTES_GRPC_ADDR"),
		InternalKey:      os.Getenv("INTERNAL_API_KEY"),
		CalendarMode:     os.Getenv("CALENDAR_MODE"),
		StreamAPIKey:     os.Getenv("STREAM_API_KEY"),
		StreamSecret:     os.Getenv("STREAM_API_SECRET"),
		StreamMode:       os.Getenv("STREAM_MODE"),
	}
	if cfg.Port == "" {
		cfg.Port = os.Getenv("PORT")
	}
	if cfg.Port == "" {
		cfg.Port = "8083"
	}
	cfg.GRPCPort = os.Getenv("SOCIAL_GRPC_PORT")
	if cfg.GRPCPort == "" {
		cfg.GRPCPort = os.Getenv("GRPC_PORT")
	}
	if cfg.GRPCPort == "" {
		cfg.GRPCPort = "9083"
	}
	if cfg.JWTSecret == "" {
		cfg.JWTSecret = os.Getenv("JWT")
		if cfg.JWTSecret == "" {
			cfg.JWTSecret = "dev-jwt-secret-change-me"
		}
		log.Printf("config social: JWT_SECRET fallback usado (no prod)")
	}
	if cfg.AuthBaseURL == "" {
		cfg.AuthBaseURL = "http://localhost:8080"
	}
	if cfg.IdentityGRPCAddr == "" {
		cfg.IdentityGRPCAddr = "auth:9080"
	}
	if cfg.NotesGRPCAddr == "" {
		cfg.NotesGRPCAddr = "notes:9082"
	}
	if cfg.CalendarMode == "" {
		cfg.CalendarMode = "mock"
	}
	if cfg.StreamMode == "" {
		cfg.StreamMode = "mock"
	}
	cfg.GitHubAppID = os.Getenv("GITHUB_APP_ID")
	cfg.GitHubAppSlug = os.Getenv("GITHUB_APP_SLUG")
	cfg.GitHubClientID = os.Getenv("GITHUB_APP_CLIENT_ID")
	cfg.GitHubClientSecret = os.Getenv("GITHUB_APP_CLIENT_SECRET")
	cfg.GitHubPrivateKey = os.Getenv("GITHUB_APP_PRIVATE_KEY")
	cfg.GitHubPrivateKeyPath = os.Getenv("GITHUB_APP_PRIVATE_KEY_PATH")
	cfg.GitHubWebhookSecret = os.Getenv("GITHUB_WEBHOOK_SECRET")
	cfg.GitHubAPIBaseURL = os.Getenv("GITHUB_API_BASE_URL")
	cfg.GitHubReturnURL = os.Getenv("GITHUB_APP_RETURN_URL")
	cfg.SMTPHost = os.Getenv("SMTP_HOST")
	cfg.SMTPPort = os.Getenv("SMTP_PORT")
	cfg.SMTPUsername = os.Getenv("SMTP_USERNAME")
	cfg.SMTPPassword = os.Getenv("SMTP_PASSWORD")
	return cfg
}
