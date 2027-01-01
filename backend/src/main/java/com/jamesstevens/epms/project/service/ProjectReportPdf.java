package com.jamesstevens.epms.project.service;

import com.jamesstevens.epms.project.service.ProjectNativeExports.PortfolioRow;
import com.jamesstevens.epms.project.service.ProjectNativeExports.ReportInformation;
import java.awt.Color;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;
import org.apache.pdfbox.pdmodel.PDDocument;
import org.apache.pdfbox.pdmodel.PDPage;
import org.apache.pdfbox.pdmodel.PDPageContentStream;
import org.apache.pdfbox.pdmodel.common.PDRectangle;
import org.apache.pdfbox.pdmodel.font.PDType0Font;
import org.apache.pdfbox.pdmodel.graphics.image.PDImageXObject;

/** Readable, paginated reports with a white logo canvas and the established EPMS palette. */
final class ProjectReportPdf {
    private static final Color NAVY = new Color(0x17365D);
    private static final Color BLUE = new Color(0x2563EB);
    private static final Color SLATE = new Color(0x475569);
    private static final Color STRIPE = new Color(0xF1F5F9);
    private static final Color LINE = new Color(0xCBD5E1);
    private static final float LEFT = 40;
    private static final float TABLE_WIDTH = 760;
    private static final float BOTTOM = 53;
    private static final float FONT_SIZE = 9;
    private static final float FONT_SCALE = 1000;
    private static final float LEADING = 12;
    private static final float PADDING = 7;
    private static final float HEADER_HEIGHT = 48;
    private static final float EMPTY_ROW_OFFSET = 22;
    private static final float EMPTY_ROW_FONT_SIZE = 11;
    private static final float TOP_RULE_OFFSET = 29;
    private static final float TOP_RULE_HEIGHT = 4;
    private static final float IDENTITY_TOP_OFFSET = 42;
    private static final float LOGO_MAX_WIDTH = 132f;
    private static final float LOGO_MAX_HEIGHT = 53f;
    private static final float LOGO_GAP = 13;
    private static final float ORGANIZATION_FONT_SIZE = 16;
    private static final float APPLICATION_FONT_SIZE = 11;
    private static final float TITLE_GAP = 22;
    private static final float TITLE_FONT_SIZE = 22;
    private static final float METADATA_FONT_SIZE = 10;
    private static final float SUMMARY_OFFSET = 20;
    private static final float METADATA_GAP = 3;
    private static final float TABLE_GAP = 9;
    private static final float COLUMN_HEADING_OFFSET = 13;
    private static final float RULE_THICKNESS = 0.5f;
    private static final float FOOTER_RULE_Y = 41;
    private static final float FOOTER_BASELINE_Y = 26;
    private static final float TEXT_LINE_GAP = 3;
    private static final float[] PROJECT_WIDTHS = {200, 230, 110, 110, 110};
    private static final float[] TASK_WIDTHS = {200, 150, 84, 90, 90, 100, 46};
    private static final String[] PROJECT_COLUMNS = {"Project ID", "Project Name", "Status", "Start Date", "End Date"};
    private static final String[] TASK_COLUMNS = {"Task ID", "Title", "Status", "Start Date", "Due Date",
            "Team", "Visible Work Minutes"};
    private final PDDocument document;
    private final PDType0Font font;
    private final Optional<PDImageXObject> logo;
    private final ReportInformation information;
    private final boolean taskReport;

    private ProjectReportPdf(PDDocument document, PDType0Font font, Optional<PDImageXObject> logo,
            ReportInformation information, boolean taskReport) {
        this.document = document;
        this.font = font;
        this.logo = logo;
        this.information = information;
        this.taskReport = taskReport;
    }

    /* default */ static byte[] render(boolean taskReport, ReportInformation information, byte[] logo,
            PortfolioRow... rows) throws IOException {
        try (PDDocument document = new PDDocument(); ByteArrayOutputStream output = new ByteArrayOutputStream();
                InputStream fontStream = ProjectReportPdf.class.getResourceAsStream(
                        "/org/apache/pdfbox/resources/ttf/LiberationSans-Regular.ttf")) {
            if (fontStream == null) {
                throw new IOException("PDF font unavailable");
            }
            PDType0Font font = PDType0Font.load(document, fontStream);
            Optional<PDImageXObject> image = logo.length == 0 ? Optional.empty()
                    : Optional.of(PDImageXObject.createFromByteArray(document, logo, "organization-logo"));
            ProjectReportPdf renderer = new ProjectReportPdf(document, font, image, information, taskReport);
            renderer.writePages(rows);
            renderer.writeFooters();
            document.save(output);
            return output.toByteArray();
        }
    }

    private void writePages(PortfolioRow... rows) throws IOException {
        List<List<List<String>>> table = new ArrayList<>();
        for (PortfolioRow row : rows) {
            table.add(wrapRow(values(row)));
        }
        int index = 0;
        int lineOffset = 0;
        do {
            PDPage page = new PDPage(new PDRectangle(PDRectangle.A4.getHeight(), PDRectangle.A4.getWidth()));
            document.addPage(page);
            try (PDPageContentStream content = new PDPageContentStream(document, page)) {
                float top = writeHeader(content, page.getMediaBox().getHeight(), rows.length);
                top = writeColumnHeader(content, top);
                int first = index;
                int initialOffset = lineOffset;
                while (index < table.size()) {
                    List<List<String>> cells = table.get(index);
                    int remaining = lineCount(cells) - lineOffset;
                    int capacity = (int) ((top - BOTTOM - 2 * PADDING) / LEADING);
                    if (capacity < 1 || (remaining > capacity && index != first)) {
                        break;
                    }
                    int visible = Math.min(remaining, capacity);
                    top = writeRow(content, rowSlice(cells, lineOffset, visible), top, index);
                    if (visible < remaining) {
                        lineOffset += visible;
                        break;
                    }
                    lineOffset = 0;
                    index++;
                }
                if (table.isEmpty()) {
                    text(content, taskReport ? "No matching tasks" : "No matching projects",
                            LEFT + PADDING, top - EMPTY_ROW_OFFSET, EMPTY_ROW_FONT_SIZE, SLATE);
                } else if (first == index && initialOffset == lineOffset) {
                    throw new IOException("Report header leaves no space for rows");
                }
            }
        } while (index < table.size());
    }

    private List<String> values(PortfolioRow row) {
        List<String> result = new ArrayList<>(List.of(row.projectId(), row.name(),
                ProjectNativeExports.displayStatus(row.status()), ProjectNativeExports.displayDate(row.startDate()),
                ProjectNativeExports.displayDate(row.endDate())));
        if (taskReport) {
            result.add(Objects.toString(row.team(), "Not set"));
            result.add(Objects.toString(row.workMinutes(), "0"));
        }
        return result;
    }

    private float[] widths() {
        return taskReport ? TASK_WIDTHS : PROJECT_WIDTHS;
    }

    private List<List<String>> wrapRow(List<String> values) throws IOException {
        List<List<String>> cells = new ArrayList<>();
        for (int index = 0; index < values.size(); index++) {
            cells.add(wrap(values.get(index), widths()[index] - 2 * PADDING, FONT_SIZE));
        }
        return cells;
    }

    private float writeHeader(PDPageContentStream content, float pageHeight, int count) throws IOException {
        fill(content, BLUE, LEFT, pageHeight - TOP_RULE_OFFSET, TABLE_WIDTH, TOP_RULE_HEIGHT);
        float top = pageHeight - IDENTITY_TOP_OFFSET;
        float identityX = LEFT;
        float imageHeight = 0;
        if (logo.isPresent()) {
            PDImageXObject image = logo.orElseThrow();
            float scale = Math.min(LOGO_MAX_WIDTH / image.getWidth(), LOGO_MAX_HEIGHT / image.getHeight());
            float width = image.getWidth() * scale;
            imageHeight = image.getHeight() * scale;
            content.drawImage(image, LEFT, top - imageHeight, width, imageHeight);
            identityX += width + LOGO_GAP;
        }
        float identityWidth = LEFT + TABLE_WIDTH - identityX;
        float afterName = writeLines(content,
                wrap(information.organizationName(), identityWidth, ORGANIZATION_FONT_SIZE),
                identityX, top - ORGANIZATION_FONT_SIZE, ORGANIZATION_FONT_SIZE, NAVY);
        float afterApplication = writeLines(content,
                wrap(information.applicationName(), identityWidth, APPLICATION_FONT_SIZE),
                identityX, afterName - 2, APPLICATION_FONT_SIZE, SLATE);
        float titleY = Math.min(top - imageHeight, afterApplication) - TITLE_GAP;
        text(content, ProjectNativeExports.reportTitle(taskReport), LEFT, titleY, TITLE_FONT_SIZE, NAVY);
        String summary = "Generated: " + information.generatedAt() + "   |   Exported rows: " + count
                + "   |   Page limit: " + information.limit() + "   |   Offset: " + information.offset();
        float summaryY = writeLines(content, wrap(summary, TABLE_WIDTH, METADATA_FONT_SIZE),
                LEFT, titleY - SUMMARY_OFFSET, METADATA_FONT_SIZE, SLATE);
        return writeLines(content, wrap(information.scope(), TABLE_WIDTH, METADATA_FONT_SIZE),
                LEFT, summaryY - METADATA_GAP, METADATA_FONT_SIZE, SLATE) - TABLE_GAP;
    }

    private float writeColumnHeader(PDPageContentStream content, float top) throws IOException {
        fill(content, NAVY, LEFT, top - HEADER_HEIGHT, TABLE_WIDTH, HEADER_HEIGHT);
        String[] headings = taskReport ? TASK_COLUMNS : PROJECT_COLUMNS;
        float horizontal = LEFT;
        for (int index = 0; index < headings.length; index++) {
            writeLines(content, wrap(headings[index], widths()[index] - 2 * PADDING, FONT_SIZE),
                    horizontal + PADDING, top - COLUMN_HEADING_OFFSET, FONT_SIZE, Color.WHITE);
            horizontal += widths()[index];
        }
        return top - HEADER_HEIGHT;
    }

    private static int lineCount(List<List<String>> cells) {
        return cells.stream().mapToInt(List::size).max().orElse(1);
    }

    private static List<List<String>> rowSlice(List<List<String>> cells, int offset, int count) {
        List<List<String>> slice = new ArrayList<>();
        for (List<String> cell : cells) {
            int start = Math.min(offset, cell.size());
            int end = Math.min(offset + count, cell.size());
            slice.add(cell.subList(start, end));
        }
        return slice;
    }

    private static float rowHeight(List<List<String>> cells) {
        return lineCount(cells) * LEADING + 2 * PADDING;
    }

    private float writeRow(PDPageContentStream content, List<List<String>> cells, float top, int index)
            throws IOException {
        float height = rowHeight(cells);
        float bottom = top - height;
        if (index % 2 != 0) {
            fill(content, STRIPE, LEFT, bottom, TABLE_WIDTH, height);
        }
        float horizontal = LEFT;
        for (int column = 0; column < cells.size(); column++) {
            writeLines(content, cells.get(column), horizontal + PADDING, top - PADDING - FONT_SIZE, FONT_SIZE, NAVY);
            horizontal += widths()[column];
        }
        fill(content, LINE, LEFT, bottom, TABLE_WIDTH, RULE_THICKNESS);
        return bottom;
    }

    private void writeFooters() throws IOException {
        int number = 1;
        for (PDPage page : document.getPages()) {
            try (PDPageContentStream content = new PDPageContentStream(document, page,
                    PDPageContentStream.AppendMode.APPEND, true, true)) {
                fill(content, LINE, LEFT, FOOTER_RULE_Y, TABLE_WIDTH, RULE_THICKNESS);
                text(content, "EPMS | Authorized report page", LEFT, FOOTER_BASELINE_Y, FONT_SIZE, SLATE);
                String label = "Page " + number + " of " + document.getNumberOfPages();
                text(content, label, LEFT + TABLE_WIDTH - measure(label, FONT_SIZE),
                        FOOTER_BASELINE_Y, FONT_SIZE, SLATE);
            }
            number++;
        }
    }

    private static void fill(PDPageContentStream content, Color color, float horizontal, float vertical,
            float width, float height)
            throws IOException {
        content.setNonStrokingColor(color);
        content.addRect(horizontal, vertical, width, height);
        content.fill();
    }

    private float writeLines(PDPageContentStream content, List<String> lines, float horizontal, float vertical,
            float size, Color color) throws IOException {
        float next = vertical;
        for (String line : lines) {
            text(content, line, horizontal, next, size, color);
            next -= Math.max(LEADING, size + TEXT_LINE_GAP);
        }
        return next;
    }

    private void text(PDPageContentStream content, String value, float horizontal, float vertical,
            float size, Color color) throws IOException {
        content.beginText();
        content.setNonStrokingColor(color);
        content.setFont(font, size);
        content.newLineAtOffset(horizontal, vertical);
        content.showText(value);
        content.endText();
    }

    private float measure(String value, float size) throws IOException {
        return font.getStringWidth(value) / FONT_SCALE * size;
    }

    private String printable(String value) throws IOException {
        StringBuilder safe = new StringBuilder();
        String clean = value.replaceAll("[\\p{Cc}\\p{Cf}]", " ");
        for (int index = 0; index < clean.length(); index = clean.offsetByCodePoints(index, 1)) {
            int point = clean.codePointAt(index);
            String character = Character.toString(point);
            try {
                font.getStringWidth(character);
                safe.append(character);
            } catch (IllegalArgumentException unsupported) {
                // Preserve an identifiable representation instead of failing the entire authorized export.
                safe.append(String.format(Locale.ROOT, "[U+%04X]", point));
            }
        }
        return safe.toString();
    }

    private List<String> wrap(String value, float width, float size) throws IOException {
        List<String> lines = new ArrayList<>();
        StringBuilder current = new StringBuilder();
        for (String word : printable(value).split("\\s+")) {
            String candidate = current.isEmpty() ? word : current + " " + word;
            if (measure(candidate, size) <= width) {
                current.setLength(0);
                current.append(candidate);
            } else {
                if (!current.isEmpty()) {
                    lines.add(current.toString());
                    current.setLength(0);
                }
                appendWord(lines, current, word, width, size);
            }
        }
        lines.add(current.toString());
        return lines;
    }

    private void appendWord(List<String> lines, StringBuilder current, String word, float width, float size)
            throws IOException {
        for (int index = 0; index < word.length(); index = word.offsetByCodePoints(index, 1)) {
            String character = Character.toString(word.codePointAt(index));
            if (measure(current.toString() + character, size) > width && !current.isEmpty()) {
                lines.add(current.toString());
                current.setLength(0);
            }
            current.append(character);
        }
    }
}
