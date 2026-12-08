package service

import (
	"bytes"
	"compress/zlib"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"strings"
	"testing"
)

// Fixtures compartidas con back/notes (copia idéntica del archivo).

// tutorTestPDF arma un PDF mínimo válido de n páginas (objetos en claro).
func tutorTestPDF(n int, pageText func(i int) string) []byte {
	var b strings.Builder
	b.WriteString("%PDF-1.4\n")
	kids := make([]string, n)
	for i := 0; i < n; i++ {
		kids[i] = fmt.Sprintf("%d 0 R", 3+i)
	}
	b.WriteString("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
	fmt.Fprintf(&b, "2 0 obj\n<< /Type /Pages /Kids [%s] /Count %d >>\nendobj\n", strings.Join(kids, " "), n)
	for i := 0; i < n; i++ {
		text := ""
		if pageText != nil {
			text = pageText(i)
		}
		fmt.Fprintf(&b, "%d 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents (%s) >>\nendobj\n", 3+i, text)
	}
	b.WriteString("trailer\n<< /Root 1 0 R >>\n%%EOF\n")
	return []byte(b.String())
}

// tutorTestPDFObjStm arma un PDF cuyo árbol de páginas está dentro de un
// object stream comprimido (como generan muchas herramientas modernas).
func tutorTestPDFObjStm(n int) []byte {
	var objs strings.Builder
	kids := make([]string, n)
	for i := 0; i < n; i++ {
		kids[i] = fmt.Sprintf("%d 0 R", 3+i)
	}
	fmt.Fprintf(&objs, "<< /Type /Pages /Kids [%s] /Count %d >> ", strings.Join(kids, " "), n)
	for i := 0; i < n; i++ {
		objs.WriteString("<< /Type /Page /Parent 2 0 R >> ")
	}
	var z bytes.Buffer
	w := zlib.NewWriter(&z)
	_, _ = w.Write([]byte(objs.String()))
	_ = w.Close()
	var b bytes.Buffer
	b.WriteString("%PDF-1.7\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
	fmt.Fprintf(&b, "10 0 obj\n<< /Type /ObjStm /N %d /First 0 /Filter /FlateDecode /Length %d >>\nstream\n", n+1, z.Len())
	b.Write(z.Bytes())
	b.WriteString("\nendstream\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n")
	return b.Bytes()
}

func tutorTestImage(t *testing.T, format string, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for x := 0; x < w; x++ {
		img.Set(x, x%h, color.RGBA{R: 200, A: 255})
	}
	var buf bytes.Buffer
	var err error
	if format == "png" {
		err = png.Encode(&buf, img)
	} else {
		err = jpeg.Encode(&buf, img, nil)
	}
	if err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestInspectTutorMedia_Imagenes(t *testing.T) {
	info, err := InspectTutorMedia(tutorTestImage(t, "png", 1000, 500), TutorMimePNG)
	if err != nil || info.MimeType != TutorMimePNG || info.Width != 1000 || info.Height != 500 {
		t.Fatalf("png: %+v %v", info, err)
	}
	if got := EstimateTutorMediaTokens(info); got != 1120 {
		t.Fatalf("tokens por imagen (Gemini 3, por defecto) = %d", got)
	}
	info, err = InspectTutorMedia(tutorTestImage(t, "jpeg", 300, 200), TutorMimeJPEG)
	if err != nil || info.MimeType != TutorMimeJPEG || EstimateTutorMediaTokens(info) != 1120 {
		t.Fatalf("jpeg: %+v %v", info, err)
	}
	// Declarado PNG pero es JPEG: misma familia (imagen), vale el tipo real.
	if info, err := InspectTutorMedia(tutorTestImage(t, "jpeg", 10, 10), TutorMimePNG); err != nil || info.MimeType != TutorMimeJPEG {
		t.Fatalf("familia imagen: %+v %v", info, err)
	}
	// Imagen truncada: dañada.
	img := tutorTestImage(t, "png", 50, 50)
	if _, err := InspectTutorMedia(img[:20], TutorMimePNG); !errors.Is(err, ErrTutorMediaCorrupt) {
		t.Fatalf("png truncado: %v", err)
	}
}

func TestInspectTutorMedia_PDF(t *testing.T) {
	info, err := InspectTutorMedia(tutorTestPDF(3, nil), TutorMimePDF)
	if err != nil || info.Pages != 3 || EstimateTutorMediaTokens(info) != 3*560 {
		t.Fatalf("pdf simple: %+v %v", info, err)
	}
	if n, err := TutorPDFPageCount(tutorTestPDFObjStm(150)); err != nil || n != 150 {
		t.Fatalf("object stream comprimido: %d %v", n, err)
	}
	// Actualización incremental: el /Count mayor del nodo raíz manda.
	pdf := append(tutorTestPDF(2, nil), []byte("2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>\nendobj\n%%EOF\n")...)
	if n, _ := TutorPDFPageCount(pdf); n != 3 {
		t.Fatalf("incremental: %d", n)
	}
}

func TestInspectTutorMedia_Rechazos(t *testing.T) {
	cases := map[string]struct {
		data     []byte
		declared string
		want     error
	}{
		"vacío":                   {nil, TutorMimePDF, ErrTutorMediaCorrupt},
		"pdf sin %%EOF":           {bytes.TrimSuffix(tutorTestPDF(1, nil), []byte("%%EOF\n")), TutorMimePDF, ErrTutorMediaCorrupt},
		"pdf cifrado":             {[]byte("%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n<< /Root 1 0 R /Encrypt 9 0 R >>\n%%EOF\n"), TutorMimePDF, ErrTutorMediaCorrupt},
		"pdf sin páginas":         {[]byte("%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n"), TutorMimePDF, ErrTutorMediaCorrupt},
		"texto declarado pdf":     {[]byte("esto no es un pdf"), TutorMimePDF, ErrTutorMediaCorrupt},
		"gif no compatible":       {[]byte("GIF89a\x01\x00\x01\x00\x00\x00\x00;"), "image/gif", ErrTutorMediaUnsupported},
		"pdf declarado imagen":    {tutorTestPDF(1, nil), TutorMimePNG, ErrTutorMediaMismatch},
		"imagen declarada pdf":    {tutorTestImage(t, "png", 5, 5), TutorMimePDF, ErrTutorMediaMismatch},
		"ejecutable sin declarar": {[]byte("MZ\x90\x00binario"), "", ErrTutorMediaUnsupported},
	}
	for name, c := range cases {
		if _, err := InspectTutorMedia(c.data, c.declared); !errors.Is(err, c.want) {
			t.Errorf("%s: err=%v, esperaba %v", name, err, c.want)
		}
	}
}
