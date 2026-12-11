package archive

import (
	"errors"
	"testing"
)

func TestCheckLimits(t *testing.T) {
	if err := checkLimits([]Entry{{Name: "a.txt", Size: 1024}, {Name: "dir/", Size: 0}}); err != nil {
		t.Errorf("常规条目错误 = %v, 期望 nil", err)
	}

	many := make([]Entry, MaxEntries+1)
	if err := checkLimits(many); !errors.Is(err, ErrTooLarge) {
		t.Errorf("条目数超限错误 = %v, 期望 ErrTooLarge", err)
	}

	if err := checkLimits([]Entry{{Name: "a.txt", Size: -1}}); !errors.Is(err, ErrTooLarge) {
		t.Errorf("负数尺寸错误 = %v, 期望 ErrTooLarge", err)
	}

	if err := checkLimits([]Entry{{Name: "a.txt", Size: MaxUncompressedBytes + 1}}); !errors.Is(err, ErrTooLarge) {
		t.Errorf("单条超限错误 = %v, 期望 ErrTooLarge", err)
	}

	half := int64(MaxUncompressedBytes/2 + 1)
	if err := checkLimits([]Entry{{Name: "a.bin", Size: half}, {Name: "b.bin", Size: half}}); !errors.Is(err, ErrTooLarge) {
		t.Errorf("累加超限错误 = %v, 期望 ErrTooLarge", err)
	}
}
