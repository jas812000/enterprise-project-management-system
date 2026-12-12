package com.jamesstevens.epms.security.service;

import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;

class TemporaryRecoveryPasswordTest {
    @Test
    void generatesTwelveCharactersWithArgon2idAndNoSecretInDiagnosticText() {
        TemporaryRecoveryPassword generator = new TemporaryRecoveryPassword();
        TemporaryRecoveryPassword.Material one = generator.generate();
        TemporaryRecoveryPassword.Material two = generator.generate();
        assertEquals(12, one.value().length());
        assertTrue(one.hash().startsWith("$argon2id$"));
        assertTrue(generator.matches(one.value(), one.hash()));
        assertFalse(generator.matches(two.value(), one.hash()));
        assertFalse(generator.matches(null, one.hash()));
        assertFalse(generator.matches("short", one.hash()));
        assertFalse(one.toString().contains(one.value()));
        assertFalse(one.toString().contains(one.hash()));
    }
}
