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

// Config concentra las variables de entorno del microservicio IA.
// Sin secretos hardcodeados: todo llega por entorno (o .env local).
type Config struct {
	// Puerto HTTP del servidor Gin.
	Port string
	// Puerto alternativo (compatibilidad con otros servicios).
	AIPort string
	// Clave de API de Gemini (se usa en la tarea 4_5_6 para PDF→Markdown).
	GeminiAPIKey string
	// Modelo de Gemini a usar (ej: gemini-1.5-flash).
	GeminiModel string
	// Tamaño máximo de archivo PDF en MB.
	GeminiMaxFileSizeMB int
	// Límite de conversiones por usuario por hora.
	GeminiRateLimit int
	// Clave secreta HS256 para validar JWT de usuario en endpoints de IA.
	JWTSecret string
	// Clave secreta compartida para endpoints internos servicio-a-servicio.
	InternalAPIKey string
	// DATABASE_URL opcional: si se provee, el servicio puede persistir
	// conversaciones/resultados en Postgres. Sin ella, funciona en modo
	// solo-memoria (scaffold).
	DatabaseURL string

	// Tutor de IA sobre apuntes (5_4_3). Todos configurables por entorno.
	// NoteTutorRateLimit: preguntas por usuario por hora (cupo propio, aislado
	// del de PDF→Markdown y del de /ai/generate).
	NoteTutorRateLimit int
	// NoteTutorMaxContextChars: máximo de caracteres del apunte enviados al modelo.
	NoteTutorMaxContextChars int
	// NoteTutorMaxOutputTokens: tope de tokens de la respuesta.
	NoteTutorMaxOutputTokens int
	// NoteTutorTimeout: tiempo máximo de cada intento contra Gemini.
	NoteTutorTimeout time.Duration
	// NoteTutorTotalTimeout: presupuesto total de la operación (todos los
	// intentos y la espera entre ellos). Debe quedar bajo el timeout de Notes.
	NoteTutorTotalTimeout time.Duration
	// NoteTutorThinkingLevel: thinkingConfig.thinkingLevel enviado a Gemini:
	// minimal | low | medium | high | default (no se envía). Vacío = low.
	NoteTutorThinkingLevel string
	// Adjuntos del tutor multimodal (límites internos de Sigma Academy; Gemini
	// admite hasta 100 MB por petición y 50 MB / 1 000 páginas por PDF).
	NoteTutorMaxAttachments          int
	NoteTutorMaxAttachmentBytes      int
	NoteTutorMaxTotalAttachmentBytes int
	NoteTutorMaxPDFPages             int
	// NoteTutorMaxMediaTokens: presupuesto estimado de tokens de los
	// adjuntos por pregunta (~560 por página de PDF, 258 por bloque de imagen).
	NoteTutorMaxMediaTokens int
	// NoteTutorMaxGeminiRequestBytes: tamaño máximo de la petición a Gemini.
	NoteTutorMaxGeminiRequestBytes int
}

// envInt lee un entero positivo del entorno; si falta o es inválido, usa def.
func envInt(name string, def int) int {
	if v := strings.TrimSpace(os.Getenv(name)); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			return n
		}
		log.Printf("config: %s inválido, usando %d", name, def)
	}
	return def
}

// envDuration lee una duración positiva (formato Go, p. ej. "30s").
func envDuration(name string, def time.Duration) time.Duration {
	if v := strings.TrimSpace(os.Getenv(name)); v != "" {
		if d, err := time.ParseDuration(v); err == nil && d > 0 {
			return d
		}
		log.Printf("config: %s inválido, usando %s", name, def)
	}
	return def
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
		Port:                os.Getenv("PORT"),
		AIPort:              os.Getenv("AI_PORT"),
		GeminiAPIKey:        os.Getenv("GEMINI_API_KEY"),
		GeminiModel:         os.Getenv("GEMINI_MODEL"),
		GeminiMaxFileSizeMB: 10,
		GeminiRateLimit:     5,
		JWTSecret:           os.Getenv("JWT_SECRET"),
		InternalAPIKey:      os.Getenv("INTERNAL_API_KEY"),
		DatabaseURL:         os.Getenv("DATABASE_URL"),

		NoteTutorRateLimit:       envInt("AI_NOTE_TUTOR_RATE_LIMIT", 20),
		NoteTutorMaxContextChars: envInt("AI_NOTE_TUTOR_MAX_CONTEXT_CHARS", 40000),
		NoteTutorMaxOutputTokens: envInt("AI_NOTE_TUTOR_MAX_OUTPUT_TOKENS", 2048),
		NoteTutorTimeout:         envDuration("AI_NOTE_TUTOR_TIMEOUT", 35*time.Second),
		NoteTutorTotalTimeout:    envDuration("AI_NOTE_TUTOR_TOTAL_TIMEOUT", 41*time.Second),
		NoteTutorThinkingLevel:   strings.ToLower(strings.TrimSpace(os.Getenv("AI_NOTE_TUTOR_THINKING_LEVEL"))),

		NoteTutorMaxAttachments:          envInt("AI_NOTE_TUTOR_MAX_ATTACHMENTS", 10),
		NoteTutorMaxAttachmentBytes:      envInt("AI_NOTE_TUTOR_MAX_ATTACHMENT_MB", 10) << 20,
		NoteTutorMaxTotalAttachmentBytes: envInt("AI_NOTE_TUTOR_MAX_TOTAL_ATTACHMENT_MB", 10) << 20,
		NoteTutorMaxPDFPages:             envInt("AI_NOTE_TUTOR_MAX_PDF_PAGES", 100),
		NoteTutorMaxMediaTokens:          envInt("AI_NOTE_TUTOR_MAX_MEDIA_TOKENS", 80000),
		NoteTutorMaxGeminiRequestBytes:   envInt("AI_NOTE_TUTOR_MAX_GEMINI_REQUEST_MB", 20) << 20,
	}
	switch cfg.NoteTutorThinkingLevel {
	case "":
		cfg.NoteTutorThinkingLevel = "low"
	case "minimal", "low", "medium", "high", "default":
	default:
		log.Printf("config: AI_NOTE_TUTOR_THINKING_LEVEL inválido, usando low (admitidos: minimal, low, medium, high, default)")
		cfg.NoteTutorThinkingLevel = "low"
	}
	if cfg.NoteTutorTimeout > cfg.NoteTutorTotalTimeout {
		log.Printf("config: AI_NOTE_TUTOR_TIMEOUT mayor que AI_NOTE_TUTOR_TOTAL_TIMEOUT; se limita al total")
		cfg.NoteTutorTimeout = cfg.NoteTutorTotalTimeout
	}
	if cfg.Port == "" {
		cfg.Port = cfg.AIPort
	}
	if cfg.Port == "" {
		cfg.Port = "8084"
	}
	if cfg.GeminiModel == "" {
		cfg.GeminiModel = "gemini-3.5-flash"
	}
	if cfg.InternalAPIKey == "" {
		cfg.InternalAPIKey = "dev-internal-key-change-me"
		log.Print("config: INTERNAL_API_KEY no seteado, usando fallback (no usar en prod)")
	}
	if cfg.JWTSecret == "" {
		cfg.JWTSecret = "dev-jwt-secret-change-me"
		log.Print("config: JWT_SECRET no seteado, usando fallback (no usar en prod)")
	}
	return cfg
}
