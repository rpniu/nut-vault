package model

import (
	"sort"
	"testing"
	"time"
)

func TestFormatTimeFixedWidth(t *testing.T) {
	cases := []struct {
		in   time.Time
		want string
	}{
		{
			time.Date(2026, 12, 6, 13, 58, 5, 344770300, time.UTC),
			"2026-12-06T13:58:05.344770300Z",
		},
		{
			// 纳秒为 0 时仍输出 9 位小数，保证宽度固定。
			time.Date(2026, 12, 6, 13, 58, 5, 0, time.UTC),
			"2026-12-06T13:58:05.000000000Z",
		},
		{
			// 非 UTC 时区先转换再格式化。
			time.Date(2026, 12, 6, 21, 58, 5, 1, time.FixedZone("CST", 8*3600)),
			"2026-12-06T13:58:05.000000001Z",
		},
	}
	for _, tc := range cases {
		if got := FormatTime(tc.in); got != tc.want {
			t.Errorf("FormatTime(%v) = %q, 期望 %q", tc.in, got, tc.want)
		}
		if len(tc.want) != len("2006-01-02T15:04:05.000000000Z") {
			t.Errorf("期望值 %q 宽度不固定", tc.want)
		}
	}
}

func TestParseTimeRoundTrip(t *testing.T) {
	original := time.Date(2026, 12, 6, 13, 58, 5, 344770300, time.UTC)
	parsed, err := ParseTime(FormatTime(original))
	if err != nil {
		t.Fatalf("ParseTime 返回错误: %v", err)
	}
	if !parsed.Equal(original) {
		t.Errorf("往返后时间 = %v, 期望 %v", parsed, original)
	}
}

func TestParseTimeInvalid(t *testing.T) {
	for _, in := range []string{"", "2026-12-06", "2026-12-06T13:58:05Z", "not a time"} {
		if _, err := ParseTime(in); err == nil {
			t.Errorf("ParseTime(%q) 期望返回错误", in)
		}
	}
}

// TestFormatTimeLexicographicOrder 保证固定宽度格式下字符串字典序与时间先后一致，
// 这是存储层按文本排序与游标比较的前提。
func TestFormatTimeLexicographicOrder(t *testing.T) {
	times := []time.Time{
		time.Date(2026, 12, 6, 13, 58, 5, 1, time.UTC),
		time.Date(2026, 12, 6, 13, 58, 5, 100000000, time.UTC),
		time.Date(2026, 12, 6, 13, 58, 6, 0, time.UTC),
		time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		time.Date(2025, 12, 31, 23, 59, 59, 999999999, time.UTC),
	}

	formatted := make([]string, len(times))
	for i, tm := range times {
		formatted[i] = FormatTime(tm)
	}

	byString := append([]string(nil), formatted...)
	sort.Strings(byString)

	byTime := append([]string(nil), formatted...)
	sort.Slice(byTime, func(i, j int) bool {
		return times[indexOf(formatted, byTime[i])].Before(times[indexOf(formatted, byTime[j])])
	})

	for i := range byString {
		if byString[i] != byTime[i] {
			t.Fatalf("字典序 %q 与时间序 %q 不一致", byString, byTime)
		}
	}
}

func indexOf(list []string, want string) int {
	for i, v := range list {
		if v == want {
			return i
		}
	}
	return -1
}

func TestNowIsUTC(t *testing.T) {
	if loc := Now().Location(); loc != time.UTC {
		t.Errorf("Now() 时区 = %v, 期望 UTC", loc)
	}
}
