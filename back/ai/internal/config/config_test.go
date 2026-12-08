package config

import (
	"testing"
	"time"
)

// Defaults y validación de la configuración del tutor (5_4_3).
func TestLoad_TutorDefaults(t *testing.T) {
	for _, k := range []string{"AI_NOTE_TUTOR_TIMEOUT", "AI_NOTE_TUTOR_TOTAL_TIMEOUT", "AI_NOTE_TUTOR_THINKING_LEVEL", "AI_NOTE_TUTOR_RATE_LIMIT"} {
		t.Setenv(k, "")
	}
	cfg := Load()
	if cfg.NoteTutorTimeout != 35*time.Second || cfg.NoteTutorTotalTimeout != 41*time.Second {
		t.Fatalf("timeouts por defecto: intento=%s total=%s", cfg.NoteTutorTimeout, cfg.NoteTutorTotalTimeout)
	}
	if cfg.NoteTutorThinkingLevel != "low" || cfg.NoteTutorRateLimit != 20 {
		t.Fatalf("pensamiento=%q límite=%d", cfg.NoteTutorThinkingLevel, cfg.NoteTutorRateLimit)
	}
}

func TestLoad_TutorOverrides(t *testing.T) {
	t.Setenv("AI_NOTE_TUTOR_TIMEOUT", "30s")
	t.Setenv("AI_NOTE_TUTOR_TOTAL_TIMEOUT", "40s")
	t.Setenv("AI_NOTE_TUTOR_THINKING_LEVEL", "MINIMAL")
	cfg := Load()
	if cfg.NoteTutorTimeout != 30*time.Second || cfg.NoteTutorTotalTimeout != 40*time.Second || cfg.NoteTutorThinkingLevel != "minimal" {
		t.Fatalf("overrides: %s %s %q", cfg.NoteTutorTimeout, cfg.NoteTutorTotalTimeout, cfg.NoteTutorThinkingLevel)
	}
	t.Setenv("AI_NOTE_TUTOR_THINKING_LEVEL", "turbo")
	t.Setenv("AI_NOTE_TUTOR_TIMEOUT", "60s")
	cfg = Load()
	if cfg.NoteTutorThinkingLevel != "low" {
		t.Fatalf("nivel inválido debe volver a low: %q", cfg.NoteTutorThinkingLevel)
	}
	if cfg.NoteTutorTimeout != cfg.NoteTutorTotalTimeout {
		t.Fatalf("el intento no puede superar el total: %s > %s", cfg.NoteTutorTimeout, cfg.NoteTutorTotalTimeout)
	}
}

// "default" es un valor admitido: se conserva tal cual (el servicio omite
// entonces thinkingConfig y Gemini usa su nivel por defecto).
func TestLoad_TutorThinkingLevelDefault(t *testing.T) {
	for _, v := range []string{"default", "DEFAULT", "  Default  "} {
		t.Setenv("AI_NOTE_TUTOR_THINKING_LEVEL", v)
		if got := Load().NoteTutorThinkingLevel; got != "default" {
			t.Fatalf("AI_NOTE_TUTOR_THINKING_LEVEL=%q: obtuve %q, esperaba \"default\"", v, got)
		}
	}
}
