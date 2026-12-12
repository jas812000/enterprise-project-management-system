package com.jamesstevens.epms.security.service;

import com.jamesstevens.epms.security.config.PasswordEncoderConfig;
import java.security.SecureRandom;
import org.springframework.security.crypto.argon2.Argon2PasswordEncoder;

/** Generates a one-time recovery credential independently of the permanent-password length policy. */
public final class TemporaryRecoveryPassword {
    private static final int LENGTH = 12;
    private static final String ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
    private final SecureRandom random = new SecureRandom();
    private final Argon2PasswordEncoder encoder = PasswordEncoderConfig.rawArgon2Encoder();

    public Material generate() {
        StringBuilder value = new StringBuilder(LENGTH);
        for (int i = 0; i < LENGTH; i++) {
            value.append(ALPHABET.charAt(random.nextInt(ALPHABET.length())));
        }
        String password = value.toString();
        return new Material(password, encoder.encode(password));
    }

    public boolean matches(String value, String hash) {
        return value != null && value.length() == LENGTH
                && value.chars().allMatch(character -> ALPHABET.indexOf(character) >= 0)
                && hash != null && encoder.matches(value, hash);
    }

    public record Material(String value, String hash) {
        @Override
        public String toString() {
            return "TemporaryRecoveryPassword[REDACTED]";
        }
    }
}
