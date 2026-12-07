//go:build linux || darwin || freebsd || netbsd || openbsd || dragonfly

package api

import (
	"errors"
	"syscall"

	"golang.org/x/sys/unix"
)

// diskUsage 返回 path 所在文件系统的总字节数与可用字节数。
func diskUsage(path string) (total, free uint64, err error) {
	var stat unix.Statfs_t
	if err := unix.Statfs(path, &stat); err != nil {
		return 0, 0, err
	}
	blockSize := uint64(stat.Bsize)
	return uint64(stat.Blocks) * blockSize, uint64(stat.Bavail) * blockSize, nil
}

// isDiskFull 判断错误是否为磁盘空间不足。
func isDiskFull(err error) bool {
	return errors.Is(err, syscall.ENOSPC)
}
