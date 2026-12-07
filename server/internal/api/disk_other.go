//go:build !windows && !linux && !darwin && !freebsd && !netbsd && !openbsd && !dragonfly

package api

// diskUsage 在不支持的平台返回 errDiskUnsupported，调用方据此跳过相关统计。
func diskUsage(string) (total, free uint64, err error) {
	return 0, 0, errDiskUnsupported
}

// isDiskFull 在不支持的平台恒为 false，写入失败统一按内部错误处理。
func isDiskFull(error) bool {
	return false
}
