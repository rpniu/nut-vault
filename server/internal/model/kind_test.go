package model

import (
	"strings"
	"testing"
)

// TestKindOfAllExtensions 覆盖归类表中的全部扩展名。
func TestKindOfAllExtensions(t *testing.T) {
	if len(kindByExt) == 0 {
		t.Fatal("归类表为空")
	}
	for ext, want := range kindByExt {
		if got := KindOf("file" + ext); got != want {
			t.Errorf("KindOf(%q) = %q, 期望 %q", "file"+ext, got, want)
		}
	}
}

// TestKindOfCaseInsensitive 覆盖扩展名大小写不敏感。
func TestKindOfCaseInsensitive(t *testing.T) {
	for ext, want := range kindByExt {
		upper := "FILE" + strings.ToUpper(ext)
		if got := KindOf(upper); got != want {
			t.Errorf("KindOf(%q) = %q, 期望 %q", upper, got, want)
		}
		mixed := "File" + strings.ToUpper(ext[:1]) + ext[1:]
		if got := KindOf(mixed); got != want {
			t.Errorf("KindOf(%q) = %q, 期望 %q", mixed, got, want)
		}
	}
}

func TestKindOfUnclassified(t *testing.T) {
	cases := []string{"README", "archive.bin", "data.", ".gitignore", "noext", ""}
	for _, name := range cases {
		if got := KindOf(name); got != KindOther {
			t.Errorf("KindOf(%q) = %q, 期望 %q", name, got, KindOther)
		}
	}
}

func TestKindOfUsesLastExtension(t *testing.T) {
	if got := KindOf("photo.tar.gz"); got != KindArchive {
		t.Errorf("KindOf(photo.tar.gz) = %q, 期望 %q", got, KindArchive)
	}
	if got := KindOf("report.final.pdf"); got != KindPDF {
		t.Errorf("KindOf(report.final.pdf) = %q, 期望 %q", got, KindPDF)
	}
}

func TestMIMEOf(t *testing.T) {
	cases := map[string]string{
		"logo.png":       "image/png",
		"LOGO.PNG":       "image/png",
		"clip.mp4":       "video/mp4",
		"note.md":        "text/markdown; charset=utf-8",
		"doc.pdf":        "application/pdf",
		"pack.7z":        "application/x-7z-compressed",
		"unknown.bin":    DefaultMIME,
		"noext":          DefaultMIME,
		"archive.tar.gz": "application/gzip",
	}
	for name, want := range cases {
		if got := MIMEOf(name); got != want {
			t.Errorf("MIMEOf(%q) = %q, 期望 %q", name, got, want)
		}
	}
}

// TestKindAndMIMETablesConsistent 保证每个已归类的扩展名都有对应 MIME，
// 避免新增扩展名时遗漏 MIME 配置。
func TestKindAndMIMETablesConsistent(t *testing.T) {
	for ext := range kindByExt {
		if _, ok := mimeByExt[ext]; !ok {
			t.Errorf("扩展名 %q 已归类但缺少 MIME 配置", ext)
		}
	}
	for ext := range mimeByExt {
		if _, ok := kindByExt[ext]; !ok {
			t.Errorf("扩展名 %q 有 MIME 配置但未归类", ext)
		}
	}
}

func TestIsText(t *testing.T) {
	if !IsText("notes.md") {
		t.Error("notes.md 应判定为纯文本")
	}
	if !IsText("DATA.JSON") {
		t.Error("DATA.JSON 应判定为纯文本")
	}
	for _, name := range []string{"logo.png", "clip.mp4", "pack.zip", "doc.pdf", "data.bin"} {
		if IsText(name) {
			t.Errorf("%s 不应判定为纯文本", name)
		}
	}
}

func TestValidKind(t *testing.T) {
	for _, k := range []Kind{KindImage, KindVideo, KindAudio, KindText, KindPDF, KindArchive, KindOther} {
		if !ValidKind(string(k)) {
			t.Errorf("ValidKind(%q) = false, 期望 true", k)
		}
	}
	for _, s := range []string{"", "image/png", "IMAGE", "unknown", "dir", "file"} {
		if ValidKind(s) {
			t.Errorf("ValidKind(%q) = true, 期望 false", s)
		}
	}
}
