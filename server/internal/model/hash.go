package model

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
)

// HashPrefix 是哈希字段的算法前缀，格式为 sha256:<hex>。
const HashPrefix = "sha256:"

// IDBytes 是资源 ID 的随机字节数，编码后为 32 位十六进制。
const IDBytes = 16

// NewID 生成 32 位十六进制的资源 ID。
func NewID() (string, error) {
	buf := make([]byte, IDBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("生成 ID 失败: %w", err)
	}
	return hex.EncodeToString(buf), nil
}

// HashReader 计算字节流的 SHA-256，返回 sha256:<hex>。
func HashReader(r io.Reader) (string, error) {
	h := sha256.New()
	if _, err := io.Copy(h, r); err != nil {
		return "", fmt.Errorf("计算哈希失败: %w", err)
	}
	return HashPrefix + hex.EncodeToString(h.Sum(nil)), nil
}

// HashFile 计算文件内容的 SHA-256，返回 sha256:<hex>。
func HashFile(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", fmt.Errorf("打开文件失败: %w", err)
	}
	defer f.Close()
	return HashReader(f)
}
