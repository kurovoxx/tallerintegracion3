// Package githubapp habla con GitHub como GitHub App: firma el JWT de la
// App (RS256), canjea tokens de instalación, consulta la API REST
// (repositorios, commits, issues, pull requests), verifica la instalación
// del usuario vía OAuth y valida la firma X-Hub-Signature-256 de los
// webhooks.
//
// No guarda secretos en disco ni en la base: la clave privada y el secreto
// del webhook vienen de variables de entorno y los tokens de instalación
// viven solo en memoria hasta poco antes de expirar.
package githubapp

import (
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// Config reúne la configuración de la GitHub App. Todo viene del entorno
// (ver .env.example); nada de esto debe commitearse con valores reales.
type Config struct {
	AppID         int64
	Slug          string // nombre corto de la App: github.com/apps/<slug>
	ClientID      string // OAuth de la App (verifica quién instaló)
	ClientSecret  string
	PrivateKey    *rsa.PrivateKey
	WebhookSecret string
	APIBaseURL    string // por defecto https://api.github.com
	WebBaseURL    string // por defecto https://github.com
}

var (
	// ErrNotConfigured indica que faltan variables de la App.
	ErrNotConfigured = errors.New("github app not configured")
	// ErrInvalidPrivateKey indica un PEM ilegible o que no es RSA.
	ErrInvalidPrivateKey = errors.New("github app private key must be an RSA PEM (PKCS#1 or PKCS#8)")
)

// Ready es true cuando hay lo mínimo para operar: App, clave, OAuth (para
// verificar instalaciones) y secreto de webhook.
func (c Config) Ready() bool {
	return c.AppID > 0 && c.Slug != "" && c.PrivateKey != nil &&
		c.ClientID != "" && c.ClientSecret != "" && c.WebhookSecret != ""
}

func (c Config) apiBase() string {
	if c.APIBaseURL == "" {
		return "https://api.github.com"
	}
	return strings.TrimRight(c.APIBaseURL, "/")
}

func (c Config) webBase() string {
	if c.WebBaseURL == "" {
		return "https://github.com"
	}
	return strings.TrimRight(c.WebBaseURL, "/")
}

// InstallURL arma el enlace para instalar la App con un state de un solo uso.
// GitHub lo devuelve tal cual al Callback URL configurado en la App.
func (c Config) InstallURL(state string) string {
	return c.webBase() + "/apps/" + url.PathEscape(c.Slug) +
		"/installations/new?state=" + url.QueryEscape(state)
}

// ParsePrivateKey lee la clave privada de la App. Acepta el PEM tal cual lo
// descarga GitHub (PKCS#1) o PKCS#8, y también `\n` literales, que es como
// suele quedar al guardarlo en una sola línea dentro de un Secret.
func ParsePrivateKey(raw string) (*rsa.PrivateKey, error) {
	raw = strings.TrimSpace(strings.ReplaceAll(raw, `\n`, "\n"))
	block, _ := pem.Decode([]byte(raw))
	if block == nil {
		return nil, ErrInvalidPrivateKey
	}
	if key, err := x509.ParsePKCS1PrivateKey(block.Bytes); err == nil {
		return key, nil
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, ErrInvalidPrivateKey
	}
	key, ok := parsed.(*rsa.PrivateKey)
	if !ok {
		return nil, ErrInvalidPrivateKey
	}
	return key, nil
}

// AppJWT firma el JWT de la App (RS256) que GitHub exige para canjear tokens
// de instalación. iat se adelanta 60 s por desfase de reloj y exp queda en
// 9 min (GitHub acepta hasta 10).
func AppJWT(cfg Config, now time.Time) (string, error) {
	if cfg.AppID <= 0 || cfg.PrivateKey == nil {
		return "", ErrNotConfigured
	}
	claims := jwt.RegisteredClaims{
		Issuer:    strconv.FormatInt(cfg.AppID, 10),
		IssuedAt:  jwt.NewNumericDate(now.Add(-60 * time.Second)),
		ExpiresAt: jwt.NewNumericDate(now.Add(9 * time.Minute)),
	}
	signed, err := jwt.NewWithClaims(jwt.SigningMethodRS256, claims).SignedString(cfg.PrivateKey)
	if err != nil {
		return "", fmt.Errorf("sign github app jwt: %w", err)
	}
	return signed, nil
}
