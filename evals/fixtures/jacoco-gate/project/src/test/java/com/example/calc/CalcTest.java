package com.example.calc;

import static org.junit.jupiter.api.Assertions.assertEquals;

import org.junit.jupiter.api.Test;

class CalcTest {
    @Test
    void 两数相加() {
        assertEquals(5, Calc.add(2, 3));
    }

    @Test
    void 负数相加() {
        assertEquals(-1, Calc.add(2, -3));
    }

    @Test
    void 两数相减() {
        assertEquals(4, Calc.sub(7, 3));
    }

    @Test
    void 结果为零() {
        assertEquals(0, Calc.sub(3, 3));
    }
}
