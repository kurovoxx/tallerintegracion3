package service

import (
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"strings"
)

const (
	studyPublicSnapshotTokenBytes = 32
	maxStudyPublicSnapshotBytes   = 25 * 1024 * 1024
)

// sanitizeStudySnapshotText limpia el texto que se guarda en un snapshot
// público de flashcards: reemplaza UTF-8 inválido y elimina bytes nulos.
func sanitizeStudySnapshotText(value string) string {
	value = strings.ToValidUTF8(value, "\uFFFD")
	return strings.ReplaceAll(value, "\x00", "")
}

func newStudyPublicSnapshotToken() (string, error) {
	buf := make([]byte, studyPublicSnapshotTokenBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("generate public study snapshot token: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}
