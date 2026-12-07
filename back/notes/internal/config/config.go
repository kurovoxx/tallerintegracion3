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

type Config struct {
	DatabaseURL string
	DirectURL   string
	SupabaseURL string
	SupabaseKey string
	JWTSecret   string
	Port        string
	// GRPCPort es el puerto del servidor gRPC dual-serve (NotesService para
	// Social y futuros consumidores). Default 9082 (convención 90xx: 9081
	// Academic, 9082 Notes).
	GRPCPort    string
	AccessTTL   int
	RefreshTTL  int
	StorageMode string // "mock" | "drive"
	// GoogleClientID/Secret: legado del store SQL (PGOAuthTokenStore). En modo
	// drive productivo la renovación la hace Identity vía gRPC y no se usan.
	GoogleClientID     string
	GoogleClientSecret string
	ReconcileInterval  time.Duration
	// SocialServiceURL es la base HTTP del servicio Social (membership, admin,
	// seguidores y correos de miembros). Por defecto http://social:8083.
	SocialServiceURL string
	// SocialGRPCAddr (host:puerto de social.v1.SocialService). Si está, Notes
	// usa gRPC para membresía/admin/correos; vacío = HTTP vía SocialServiceURL.
	SocialGRPCAddr string
	// IdentityGRPCAddr (host:puerto de identity.v1.IdentityService, tarea
	// 3_4_6). Notes obtiene y renueva tokens Drive vía gRPC; por defecto
	// auth:9080.
	IdentityGRPCAddr string
	// SocialTimeout acota cada llamada HTTP a Social para no bloquear el request
	// ante un cuelgue del upstream (degradación controlada).
	SocialTimeout time.Duration
	// InternalAPIKey autentica llamadas servicio-a-servicio (header X-Internal-Key).
	InternalAPIKey string
	// AIServiceURL: base del microservicio de IA para el tutor de apuntes
	// (5_4_3), p. ej. http://ai:8084. Vacío = tutor desactivado (503).
	AIServiceURL string
	// AITutorTimeout: espera máxima de Notes por la respuesta de la IA.
	AITutorTimeout time.Duration
	// AITutorMaxContextChars: caracteres del apunte que se envían a la IA.
	AITutorMaxContextChars int
}

func Load() *Config {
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
				log.Printf("config notes: cargado .env desde %s", p)
				break
			}
		}
	}
	_ = godotenv.Load()

	cfg := &Config{
		DatabaseURL:            os.Getenv("DATABASE_URL"),
		DirectURL:              os.Getenv("DIRECT_URL"),
		SupabaseURL:            os.Getenv("SUPABASE_URL"),
		SupabaseKey:            os.Getenv("SQL_API_KEY"),
		JWTSecret:              os.Getenv("JWT_SECRET"),
		Port:                   os.Getenv("NOTES_PORT"),
		GRPCPort:               firstNonEmpty(os.Getenv("NOTES_GRPC_PORT"), os.Getenv("GRPC_PORT")),
		StorageMode:            os.Getenv("STORAGE_MODE"),
		GoogleClientID:         os.Getenv("GOOGLE_CLIENT_ID"),
		GoogleClientSecret:     os.Getenv("GOOGLE_CLIENT_SECRET"),
		ReconcileInterval:      30 * time.Second,
		SocialServiceURL:       strings.TrimSpace(os.Getenv("SOCIAL_SERVICE_URL")),
		SocialGRPCAddr:         strings.TrimSpace(os.Getenv("SOCIAL_GRPC_ADDR")),
		IdentityGRPCAddr:       strings.TrimSpace(os.Getenv("IDENTITY_GRPC_ADDR")),
		SocialTimeout:          5 * time.Second,
		InternalAPIKey:         strings.TrimSpace(os.Getenv("INTERNAL_API_KEY")),
		AIServiceURL:           strings.TrimSpace(os.Getenv("AI_SERVICE_URL")),
		AITutorTimeout:         42 * time.Second, // IA: ≤41 s (20 s + 1 s + 20 s); Drive ≤15 s; ingress 60 s
		AITutorMaxContextChars: 40000,
	}
	if cfg.SocialServiceURL == "" {
		cfg.SocialServiceURL = "http://social:8083"
	}
	if cfg.IdentityGRPCAddr == "" {
		cfg.IdentityGRPCAddr = "auth:9080"
	}
	if value := strings.TrimSpace(os.Getenv("SOCIAL_TIMEOUT")); value != "" {
		if timeout, err := time.ParseDuration(value); err == nil && timeout > 0 {
			cfg.SocialTimeout = timeout
		} else {
			log.Printf("config notes: SOCIAL_TIMEOUT inválido; usando 5s")
		}
	}
	if value := strings.TrimSpace(os.Getenv("AI_TUTOR_TIMEOUT")); value != "" {
		if timeout, err := time.ParseDuration(value); err == nil && timeout > 0 {
			cfg.AITutorTimeout = timeout
		}
	}
	if value := strings.TrimSpace(os.Getenv("AI_NOTE_TUTOR_MAX_CONTEXT_CHARS")); value != "" {
		if n, err := strconv.Atoi(value); err == nil && n > 0 {
			cfg.AITutorMaxContextChars = n
		}
	}
	if value := strings.TrimSpace(os.Getenv("NOTES_RECONCILE_INTERVAL")); value != "" {
		if interval, err := time.ParseDuration(value); err == nil && interval > 0 {
			cfg.ReconcileInterval = interval
		} else {
			log.Printf("config notes: NOTES_RECONCILE_INTERVAL inválido; usando 30s")
		}
	}
	if cfg.Port == "" {
		cfg.Port = os.Getenv("PORT")
	}
	if cfg.Port == "" {
		cfg.Port = "8082"
	}
	if cfg.GRPCPort == "" {
		cfg.GRPCPort = "9082"
	}
	if cfg.JWTSecret == "" {
		cfg.JWTSecret = os.Getenv("JWT")
		if cfg.JWTSecret == "" {
			cfg.JWTSecret = "dev-jwt-secret-change-me"
		}
		log.Printf("config notes: JWT_SECRET fallback usado (no prod)")
	}
	if cfg.StorageMode == "" {
		cfg.StorageMode = "mock"
	}
	cfg.AccessTTL = 900
	if v := os.Getenv("ACCESS_TOKEN_EXPIRES_IN"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			cfg.AccessTTL = n
		}
	}
	cfg.RefreshTTL = 604800
	if v := os.Getenv("REFRESH_TOKEN_EXPIRES_IN"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			cfg.RefreshTTL = n
		}
	}
	return cfg
}

// firstNonEmpty devuelve el primer valor no vacío (tras TrimSpace). Permite
// aceptar NOTES_GRPC_PORT o GRPC_PORT indistintamente.
func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if s := strings.TrimSpace(v); s != "" {
			return s
		}
	}
	return ""
}
