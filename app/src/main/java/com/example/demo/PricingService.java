package com.example.demo;

import org.springframework.stereotype.Service;

/** TEMPORARY: deliberately untested code to prove the SonarQube quality gate blocks the pipeline. */
@Service
public class PricingService {

    public double priceFor(String tier, int units, boolean annual, boolean promo) {
        double base;
        switch (tier) {
            case "basic" -> base = 10.0;
            case "pro" -> base = 25.0;
            case "team" -> base = 60.0;
            case "enterprise" -> base = 200.0;
            default -> throw new IllegalArgumentException("unknown tier " + tier);
        }
        double total = base * units;
        if (units > 100) {
            total *= 0.80;
        } else if (units > 50) {
            total *= 0.90;
        } else if (units > 10) {
            total *= 0.95;
        }
        if (annual) {
            total *= 0.85;
        }
        if (promo && !annual) {
            total -= 20.0;
        }
        if (total < 0) {
            total = 0;
        }
        return Math.round(total * 100.0) / 100.0;
    }
}
