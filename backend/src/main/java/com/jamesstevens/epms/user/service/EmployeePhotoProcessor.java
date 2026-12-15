package com.jamesstevens.epms.user.service;

import com.jamesstevens.epms.project.service.ProjectClamAvClient;
import java.awt.Color;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.Iterator;
import java.util.Locale;
import java.util.Set;
import javax.imageio.ImageReadParam;
import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.ImageWriter;
import javax.imageio.stream.MemoryCacheImageInputStream;
import javax.imageio.stream.MemoryCacheImageOutputStream;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.web.multipart.MultipartFile;

/** Accepts bounded supported raster images, scans original bytes and retains a metadata-free JPEG. */
@Component
public final class EmployeePhotoProcessor {
    private static final int MAX_BYTES = 25 * 1_048_576;
    private static final int MAX_STORED_BYTES = 1_048_576;
    private static final int MAX_DIMENSION = 12_000;
    private static final long MAX_PIXELS = 50_000_000L;
    private static final Set<String> FORMATS = Set.of("JPEG", "PNG", "GIF", "BMP", "TIFF", "TIF");
    private static final int PHOTO_DIMENSION = 512;
    private static final String INVALID = "INVALID";
    private final ProjectClamAvClient scanner;

    public EmployeePhotoProcessor(@Value("${epms.project.attachments.scanner.port:3311}") int port) {
        scanner = new ProjectClamAvClient(port);
    }

    public record Processed(byte[] content, String failure) {
        public Processed {
            content = content.clone();
        }

        @Override
        public byte[] content() {
            return content.clone();
        }
    }

    public Processed process(MultipartFile photo, boolean remove) {
        Processed result = new Processed(new byte[0], INVALID);
        if (remove && (photo == null || photo.isEmpty())) {
            result = new Processed(new byte[0], null);
        } else if (!remove && photo != null && photo.getSize() > 0 && photo.getSize() <= MAX_BYTES) {
            try (InputStream stream = photo.getInputStream()) {
                byte[] original = stream.readNBytes(MAX_BYTES + 1);
                if (original.length > 0 && original.length <= MAX_BYTES) {
                    String outcome = scanner.scanPhoto(original);
                    result = switch (outcome) {
                        case "CLEAN" -> new Processed(normalize(original), null);
                        case "INFECTED" -> new Processed(new byte[0], "PHOTO_REJECTED");
                        default -> new Processed(new byte[0], "SCAN_UNAVAILABLE");
                    };
                }
            } catch (IOException | IllegalArgumentException exception) {
                result = new Processed(new byte[0], INVALID);
            }
        }
        return result;
    }

    /* default */ static byte[] normalize(byte[] original) throws IOException {
        if (original == null || original.length == 0 || original.length > MAX_BYTES) {
            throw new IOException("Invalid photo size");
        }
        BufferedImage source = readImage(original);
        double ratio = Math.min(1.0, (double) PHOTO_DIMENSION / Math.max(source.getWidth(), source.getHeight()));
        int width = Math.max(1, (int) Math.round(source.getWidth() * ratio));
        int height = Math.max(1, (int) Math.round(source.getHeight() * ratio));
        BufferedImage normalized = new BufferedImage(width, height, BufferedImage.TYPE_INT_RGB);
        Graphics2D graphics = normalized.createGraphics();
        try {
            graphics.setColor(Color.WHITE);
            graphics.fillRect(0, 0, width, height);
            graphics.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
            graphics.drawImage(source, 0, 0, width, height, null);
        } finally {
            graphics.dispose();
            source.flush();
        }
        byte[] result = encode(normalized);
        normalized.flush();
        if (result.length > MAX_STORED_BYTES) {
            throw new IOException("Normalized photo exceeds size limit");
        }
        return result;
    }

    private static BufferedImage readImage(byte[] original) throws IOException {
        try (MemoryCacheImageInputStream input = new MemoryCacheImageInputStream(new ByteArrayInputStream(original))) {
            Iterator<ImageReader> readers = ImageIO.getImageReaders(input);
            if (!readers.hasNext()) {
                throw new IOException("Unsupported image content");
            }
            ImageReader reader = readers.next();
            try {
                String format = reader.getFormatName();
                if (!FORMATS.contains(format.toUpperCase(Locale.ROOT))) {
                    throw new IOException("Unsupported raster format");
                }
                reader.setInput(input, true, true);
                int width = reader.getWidth(0);
                int height = reader.getHeight(0);
                if (width < 1 || height < 1 || width > MAX_DIMENSION || height > MAX_DIMENSION
                        || (long) width * height > MAX_PIXELS) {
                    throw new IOException("Photo dimensions exceed limit");
                }
                ImageReadParam parameters = reader.getDefaultReadParam();
                int sample = Math.max(1, Math.max(width, height) / (PHOTO_DIMENSION * 2));
                parameters.setSourceSubsampling(sample, sample, 0, 0);
                BufferedImage image = reader.read(0, parameters);
                if (image == null) {
                    throw new IOException("Invalid image content");
                }
                return image;
            } finally {
                reader.dispose();
            }
        }
    }

    private static byte[] encode(BufferedImage image) throws IOException {
        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName("JPEG");
        if (!writers.hasNext()) {
            throw new IOException("JPEG encoder unavailable");
        }
        ImageWriter writer = writers.next();
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (MemoryCacheImageOutputStream output = new MemoryCacheImageOutputStream(bytes)) {
            writer.setOutput(output);
            writer.write(image);
            output.flush();
        } finally {
            writer.dispose();
        }
        return bytes.toByteArray();
    }
}
