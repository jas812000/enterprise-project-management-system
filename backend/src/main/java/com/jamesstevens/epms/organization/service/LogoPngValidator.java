package com.jamesstevens.epms.organization.service;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Iterator;
import java.util.zip.CRC32;
import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.stream.MemoryCacheImageInputStream;

/** Accept only bounded, fully decodable PNG files; scanning uses the original bytes. */
public final class LogoPngValidator {
    public static final int MAX_BYTES = 1_048_576;
    private static final int MAX_DIMENSION = 2048;
    private static final int MIN_PNG_BYTES = 33;
    private static final int CHUNK_OVERHEAD = 12;
    private static final int IHDR = 0x49484452;
    private static final int IEND = 0x49454e44;
    private static final int IDAT = 0x49444154;
    private static final int IHDR_LENGTH = 13;
    private static final byte[] SIGNATURE = {(byte) 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a};

    private LogoPngValidator() {
    }

    public static void validate(byte[] content) {
        if (content == null || content.length < MIN_PNG_BYTES || content.length > MAX_BYTES
                || !Arrays.equals(SIGNATURE, Arrays.copyOf(content, SIGNATURE.length))) {
            throw invalid();
        }
        validateChunks(content);
        Iterator<ImageReader> readers = ImageIO.getImageReadersByFormatName("PNG");
        if (!readers.hasNext()) {
            throw new IllegalStateException("PNG decoder unavailable");
        }
        ImageReader reader = readers.next();
        try (MemoryCacheImageInputStream input =
                     new MemoryCacheImageInputStream(new ByteArrayInputStream(content))) {
            reader.setInput(input, true, true);
            int width = reader.getWidth(0);
            int height = reader.getHeight(0);
            if (width < 1 || height < 1 || width > MAX_DIMENSION || height > MAX_DIMENSION) {
                throw invalid();
            }
            if (reader.read(0) == null) {
                throw invalid();
            }
        } catch (IOException exception) {
            throw new IllegalArgumentException("Invalid PNG organization logo", exception);
        } finally {
            reader.dispose();
        }
    }

    private static void validateChunks(byte[] content) {
        ByteBuffer chunks = ByteBuffer.wrap(content);
        chunks.position(SIGNATURE.length);
        boolean first = true;
        boolean data = false;
        while (chunks.remaining() >= CHUNK_OVERHEAD) {
            int length = chunks.getInt();
            int typePosition = chunks.position();
            int type = chunks.getInt();
            if (length < 0 || length > chunks.remaining() - Integer.BYTES
                    || (first && (type != IHDR || length != IHDR_LENGTH)) || (!first && type == IHDR)) {
                throw invalid();
            }
            chunks.position(chunks.position() + length);
            CRC32 crc = new CRC32();
            crc.update(content, typePosition, Integer.BYTES + length);
            if (crc.getValue() != Integer.toUnsignedLong(chunks.getInt())) {
                throw invalid();
            }
            first = false;
            data |= type == IDAT;
            if (type == IEND) {
                if (length != 0 || chunks.hasRemaining() || !data) {
                    throw invalid();
                }
                return;
            }
        }
        throw invalid();
    }

    private static IllegalArgumentException invalid() {
        return new IllegalArgumentException("Invalid PNG organization logo");
    }
}
