package api

import "errors"

// errDiskUnsupported 表示当前平台无法查询磁盘剩余空间，调用方据此跳过空间预检。
var errDiskUnsupported = errors.New("当前平台不支持查询磁盘空间")
