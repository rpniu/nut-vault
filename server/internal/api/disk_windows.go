//go:build windows

package api

import (
	"errors"

	"golang.org/x/sys/windows"
)

// diskFree 返回 path 所在卷的可用字节数。
func diskFree(path string) (uint64, error) {
	pathPtr, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}

	var free, total, totalFree uint64
	if err := windows.GetDiskFreeSpaceEx(pathPtr, &free, &total, &totalFree); err != nil {
		return 0, err
	}
	return free, nil
}

// isDiskFull 判断错误是否为磁盘空间不足。
func isDiskFull(err error) bool {
	return errors.Is(err, windows.ERROR_DISK_FULL) || errors.Is(err, windows.ERROR_HANDLE_DISK_FULL)
}
