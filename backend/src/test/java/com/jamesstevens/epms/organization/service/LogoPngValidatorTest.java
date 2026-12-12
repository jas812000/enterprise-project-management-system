package com.jamesstevens.epms.organization.service;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.util.Arrays;
import javax.imageio.ImageIO;
import org.junit.jupiter.api.Test;

class LogoPngValidatorTest {
    @Test
    void acceptsBoundedPng() throws IOException {
        byte[] valid = png(32, 16);
        assertDoesNotThrow(() -> LogoPngValidator.validate(valid));
    }

    @Test
    void rejectsInvalidOversizedAndTrailingContent() throws IOException {
        byte[] valid = png(16, 16);
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(null));
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(new byte[32]));
        assertThrows(IllegalArgumentException.class,
                () -> LogoPngValidator.validate(new byte[LogoPngValidator.MAX_BYTES + 1]));
        byte[] truncated = Arrays.copyOf(valid, valid.length - 1);
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(truncated));
        byte[] trailing = Arrays.copyOf(valid, valid.length + 1);
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(trailing));
        valid[20] ^= 1;
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(valid));
    }

    @Test
    void rejectsExcessiveDimensions() throws IOException {
        byte[] wide = png(2049, 1);
        assertThrows(IllegalArgumentException.class, () -> LogoPngValidator.validate(wide));
    }

    private static byte[] png(int width, int height) throws IOException {
        try (var output = new ByteArrayOutputStream()) {
            assertTrue(ImageIO.write(new BufferedImage(width, height, BufferedImage.TYPE_INT_RGB), "PNG", output));
            return output.toByteArray();
        }
    }
}
