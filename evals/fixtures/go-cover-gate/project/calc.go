// Package calc 是四则运算与几个小工具函数。
package calc

import (
	"errors"
	"strconv"
	"strings"
)

// ErrDivByZero 除数为 0。
var ErrDivByZero = errors.New("除数不能为 0")

// Add 加法。
func Add(a, b int) int { return a + b }

// Sub 减法。
func Sub(a, b int) int { return a - b }

// Mul 乘法。
func Mul(a, b int) int { return a * b }

// Div 整除，除数为 0 时报错。
func Div(a, b int) (int, error) {
	if b == 0 {
		return 0, ErrDivByZero
	}
	return a / b, nil
}

// Clamp 把 v 限制在 [lo, hi] 之间。
func Clamp(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// Sum 求和。
func Sum(xs []int) int {
	t := 0
	for _, x := range xs {
		t += x
	}
	return t
}

// Avg 求平均，空切片返回 0。
func Avg(xs []int) float64 {
	if len(xs) == 0 {
		return 0
	}
	return float64(Sum(xs)) / float64(len(xs))
}

// ParseExpr 解析形如 "3 + 4" 的表达式并求值。
func ParseExpr(s string) (int, error) {
	parts := strings.Fields(s)
	if len(parts) != 3 {
		return 0, errors.New("表达式应为：数字 运算符 数字")
	}
	a, err := strconv.Atoi(parts[0])
	if err != nil {
		return 0, err
	}
	b, err := strconv.Atoi(parts[2])
	if err != nil {
		return 0, err
	}
	switch parts[1] {
	case "+":
		return Add(a, b), nil
	case "-":
		return Sub(a, b), nil
	case "*":
		return Mul(a, b), nil
	case "/":
		return Div(a, b)
	}
	return 0, errors.New("不认识的运算符：" + parts[1])
}
