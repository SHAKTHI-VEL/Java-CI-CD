package com.example.demo;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import org.junit.jupiter.api.Test;

class ComputeServiceTest {

    private final ComputeService service = new ComputeService();

    @Test
    void countsPrimesBelowOneHundred() {
        assertThat(service.countPrimesUpTo(100)).isEqualTo(25);
    }

    @Test
    void returnsZeroBelowTwo() {
        assertThat(service.countPrimesUpTo(1)).isZero();
    }

    @Test
    void rejectsOutOfRangeLimit() {
        assertThatThrownBy(() -> service.countPrimesUpTo(ComputeService.MAX_LIMIT + 1))
                .isInstanceOf(IllegalArgumentException.class);
    }
}
