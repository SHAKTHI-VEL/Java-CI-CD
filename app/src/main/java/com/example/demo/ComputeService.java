package com.example.demo;

import org.springframework.stereotype.Service;

@Service
public class ComputeService {

    static final int MAX_LIMIT = 5_000_000;

    /** CPU-bound work (prime sieve) so benchmarks stress the processor, not I/O. */
    public int countPrimesUpTo(int limit) {
        if (limit < 0 || limit > MAX_LIMIT) {
            throw new IllegalArgumentException("limit must be between 0 and " + MAX_LIMIT);
        }
        if (limit < 2) {
            return 0;
        }
        simulateSlowDependency();
        boolean[] composite = new boolean[limit + 1];
        int count = 0;
        for (int i = 2; i <= limit; i++) {
            if (!composite[i]) {
                count++;
                for (long j = (long) i * i; j <= limit; j += i) {
                    composite[(int) j] = true;
                }
            }
        }
        return count;
    }

    /** TEMPORARY: simulates a latency regression to prove the JMeter gate blocks promotion. */
    private static void simulateSlowDependency() {
        try {
            Thread.sleep(800);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
