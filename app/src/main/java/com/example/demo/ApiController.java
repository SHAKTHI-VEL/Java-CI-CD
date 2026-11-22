package com.example.demo;

import java.util.Map;

import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api")
public class ApiController {

    private final ComputeService computeService;

    public ApiController(ComputeService computeService) {
        this.computeService = computeService;
    }

    @GetMapping("/hello")
    public Map<String, String> hello() {
        return Map.of(
                "message", "hello",
                "arch", System.getProperty("os.arch"),
                "version", System.getenv().getOrDefault("APP_VERSION", "dev"));
    }

    @GetMapping("/compute")
    public Map<String, Integer> compute(@RequestParam(defaultValue = "200000") int limit) {
        return Map.of("limit", limit, "primes", computeService.countPrimesUpTo(limit));
    }

    @ExceptionHandler(IllegalArgumentException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String, String> badRequest(IllegalArgumentException ex) {
        return Map.of("error", ex.getMessage());
    }
}
