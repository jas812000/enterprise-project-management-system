package com.jamesstevens.epms.user.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import javax.imageio.ImageIO;
import org.junit.jupiter.api.Test;

class EmployeePhotoProcessorTest {
    @Test
    void normalizesPngAndRemovesOriginalTrailingData() throws IOException {
        byte[] png = image(1024, 512, "PNG");
        byte[] suffix = "fixture trailing text".getBytes(StandardCharsets.UTF_8);
        byte[] combined = new byte[png.length + suffix.length];
        System.arraycopy(png, 0, combined, 0, png.length);
        System.arraycopy(suffix, 0, combined, png.length, suffix.length);
        byte[] result = EmployeePhotoProcessor.normalize(combined);
        assertTrue(result.length <= 1_048_576);
        assertEquals(0xff, Byte.toUnsignedInt(result[0]));
        assertEquals(0xd8, Byte.toUnsignedInt(result[1]));
        assertEquals(0xff, Byte.toUnsignedInt(result[result.length - 2]));
        assertEquals(0xd9, Byte.toUnsignedInt(result[result.length - 1]));
        BufferedImage decoded = ImageIO.read(new ByteArrayInputStream(result));
        assertNotNull(decoded);
        assertEquals(512, decoded.getWidth());
        assertEquals(256, decoded.getHeight());
        decoded.flush();
    }

    @Test
    void rejectsUnsupportedAndExcessiveImagesBeforeStorage() throws IOException {
        byte[] oversized = image(12_001, 1, "PNG");
        assertThrows(IOException.class, () -> EmployeePhotoProcessor.normalize(oversized));
        assertThrows(IOException.class, () -> EmployeePhotoProcessor.normalize(new byte[25 * 1_048_576 + 1]));
        assertThrows(IOException.class, () -> EmployeePhotoProcessor.normalize(new byte[] {1, 2, 3}));
    }

    @Test
    void normalizesAdditionalRasterFormatsAndLargePhonePhotos() throws IOException {
        for (String format : new String[] {"GIF", "BMP", "TIFF"}) {
            byte[] normalized = EmployeePhotoProcessor.normalize(image(80, 60, format));
            assertNotNull(ImageIO.read(new ByteArrayInputStream(normalized)));
        }
        byte[] normalized = EmployeePhotoProcessor.normalize(image(4032, 3024, "PNG"));
        BufferedImage result = ImageIO.read(new ByteArrayInputStream(normalized));
        assertEquals(512, result.getWidth());
        assertEquals(384, result.getHeight());
        result.flush();
    }

    @Test
    void representsAbsentPhotoWithoutNullableArrays() {
        EmployeePhotoProcessor processor = new EmployeePhotoProcessor(3311);
        EmployeePhotoProcessor.Processed invalid = processor.process(null, false);
        EmployeePhotoProcessor.Processed removal = processor.process(null, true);
        assertEquals(0, invalid.content().length);
        assertEquals("INVALID", invalid.failure());
        assertEquals(0, removal.content().length);
        assertNull(removal.failure());
    }

    @Test
    void protectsStoredBytesFromExternalMutation() {
        byte[] original = {1, 2, 3};
        EmployeePhotoProcessor.Processed image = new EmployeePhotoProcessor.Processed(original, null);
        original[0] = 4;
        byte[] copy = image.content();
        copy[0] = 5;
        assertEquals(1, image.content()[0]);
    }

    private static byte[] image(int width, int height, String format) throws IOException {
        BufferedImage image = new BufferedImage(width, height, BufferedImage.TYPE_INT_RGB);
        try (ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            assertTrue(ImageIO.write(image, format, output));
            return output.toByteArray();
        } finally {
            image.flush();
        }
    }
}
