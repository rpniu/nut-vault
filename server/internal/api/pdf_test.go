package api

import (
	"os"
	"path/filepath"
	"testing"
)

func writeTempPDF(t *testing.T, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "sample.pdf")
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatalf("写入临时 PDF 失败: %v", err)
	}
	return p
}

func TestIsPDFEncrypted(t *testing.T) {
	cases := []struct {
		name    string
		content string
		want    bool
	}{
		{
			name:    "非 PDF 文件",
			content: "hello /Encrypt 1 0 R",
			want:    false,
		},
		{
			name:    "未加密经典 trailer",
			content: "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Size 2 /Root 1 0 R >>\nstartxref\n9\n%%EOF\n",
			want:    false,
		},
		{
			name:    "加密经典 trailer 间接引用",
			content: "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Size 3 /Root 1 0 R /Encrypt 2 0 R >>\nstartxref\n9\n%%EOF\n",
			want:    true,
		},
		{
			name:    "加密经典 trailer 内联字典",
			content: "%PDF-1.6\ntrailer\n<< /Size 2 /Root 1 0 R /Encrypt << /Filter /Standard /V 2 >> >>\n%%EOF\n",
			want:    true,
		},
		{
			name:    "加密 XRef 流字典",
			content: "%PDF-1.5\n5 0 obj\n<< /Type /XRef /Size 6 /Root 1 0 R /Encrypt 4 0 R >>\nstream\nbinary\nendstream\nendobj\nstartxref\n9\n%%EOF\n",
			want:    true,
		},
		{
			name:    "未加密 XRef 流字典",
			content: "%PDF-1.5\n5 0 obj\n<< /Type /XRef /Size 6 /Root 1 0 R >>\nstream\nbinary\nendstream\nendobj\nstartxref\n9\n%%EOF\n",
			want:    false,
		},
		{
			name:    "仅有 EncryptMetadata 不应误判",
			content: "%PDF-1.6\ntrailer\n<< /Size 2 /Root 1 0 R /EncryptMetadata false >>\n%%EOF\n",
			want:    false,
		},
		{
			name:    "正文中出现关键字但 trailer 未加密",
			content: "%PDF-1.4\n1 0 obj\n(fake /Encrypt 9 0 R)\nendobj\ntrailer\n<< /Size 2 /Root 1 0 R >>\nstartxref\n9\n%%EOF\n",
			want:    false,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := writeTempPDF(t, tc.content)
			if got := isPDFEncrypted(p); got != tc.want {
				t.Errorf("isPDFEncrypted() = %v, 期望 %v", got, tc.want)
			}
		})
	}
}

func TestIsPDFEncryptedMissingFile(t *testing.T) {
	if isPDFEncrypted(filepath.Join(t.TempDir(), "missing.pdf")) {
		t.Error("缺失文件不应判为加密")
	}
}
