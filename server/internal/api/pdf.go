package api

import (
	"bytes"
	"io"
	"os"
	"regexp"
)

const (
	pdfHeaderPrefix  = "%PDF-"
	pdfTailScanBytes = 128 * 1024
)

// pdfEncryptEntryPattern 匹配 PDF 字典中的 /Encrypt 键及其常见取值（间接引用或内联字典），
// 避免把 /EncryptMetadata 等前缀相似的键误判为加密。
var pdfEncryptEntryPattern = regexp.MustCompile(`/Encrypt\s+(?:\d+\s+\d+\s+R|<<)`)

// isPDFEncrypted 检查指定路径的 PDF 是否包含加密字典。
// 仅做轻量尾部扫描，读取失败时保守返回 false，不阻断入库流程。
func isPDFEncrypted(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()

	var header [8]byte
	n, err := io.ReadFull(f, header[:])
	if err != nil && n < len(pdfHeaderPrefix) {
		return false
	}
	if !bytes.HasPrefix(header[:n], []byte(pdfHeaderPrefix)) {
		return false
	}

	info, err := f.Stat()
	if err != nil {
		return false
	}
	size := info.Size()
	start := int64(0)
	if size > pdfTailScanBytes {
		start = size - pdfTailScanBytes
	}
	if _, err := f.Seek(start, io.SeekStart); err != nil {
		return false
	}
	tail, err := io.ReadAll(io.LimitReader(f, pdfTailScanBytes))
	if err != nil {
		return false
	}
	return detectPDFEncryptedInTail(tail)
}

// detectPDFEncryptedInTail 在 PDF 尾部字节中查找最后一个 trailer 或 XRef 流字典是否含 /Encrypt。
func detectPDFEncryptedInTail(tail []byte) bool {
	// 优先检查最后一个 classic trailer 字典，避免被正文中包含的伪造关键字干扰。
	if idx := bytes.LastIndex(tail, []byte("trailer")); idx >= 0 {
		segment := tail[idx:]
		if pdfEncryptEntryPattern.Match(segment) {
			return true
		}
		// 若 trailer 自身不含 /Encrypt，仍需检查其后是否追加了 PDF 1.5+ XRef 增量更新流。
		tail = segment
	}

	// PDF 1.5+ 交叉引用流（/Type /XRef）以字典形式出现且通常位于尾部。
	if idx := bytes.LastIndex(tail, []byte("/XRef")); idx >= 0 {
		dictStart := bytes.LastIndex(tail[:idx], []byte("<<"))
		if dictStart >= 0 {
			segment := tail[dictStart:]
			if end := bytes.Index(segment, []byte("stream")); end > 0 {
				segment = segment[:end]
			}
			return pdfEncryptEntryPattern.Match(segment)
		}
	}

	return false
}
