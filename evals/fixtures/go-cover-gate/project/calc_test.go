package calc

import "testing"

func TestAdd(t *testing.T) {
	if got := Add(2, 3); got != 5 {
		t.Fatalf("Add(2, 3) = %d，应为 5", got)
	}
}

func TestDiv(t *testing.T) {
	if got, err := Div(7, 2); err != nil || got != 3 {
		t.Fatalf("Div(7, 2) = %d, %v，应为 3, nil", got, err)
	}
	if _, err := Div(1, 0); err != ErrDivByZero {
		t.Fatalf("Div(1, 0) 应报 ErrDivByZero，实际 %v", err)
	}
}

func TestClamp(t *testing.T) {
	if got := Clamp(15, 0, 10); got != 10 {
		t.Fatalf("Clamp(15, 0, 10) = %d，应为 10", got)
	}
}

func TestAvg(t *testing.T) {
	if got := Avg([]int{1, 2, 3, 6}); got != 3 {
		t.Fatalf("Avg = %v，应为 3", got)
	}
}
