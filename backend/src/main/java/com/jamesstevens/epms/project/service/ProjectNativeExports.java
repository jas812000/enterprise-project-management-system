package com.jamesstevens.epms.project.service;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import org.apache.pdfbox.pdmodel.PDDocument;
import org.apache.pdfbox.pdmodel.PDPage;
import org.apache.pdfbox.pdmodel.PDPageContentStream;
import org.apache.pdfbox.pdmodel.common.PDRectangle;
import org.apache.pdfbox.pdmodel.font.PDType0Font;
import org.apache.poi.ss.usermodel.Cell;
import org.apache.poi.ss.usermodel.CellStyle;
import org.apache.poi.ss.usermodel.Row;
import org.apache.poi.ss.usermodel.Sheet;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import tools.jackson.databind.json.JsonMapper;

/** Bounded native exports from the database-authorized report page, never from uploaded documents. */
public final class ProjectNativeExports {
    private static final int MAX_ROWS = 100;
    private static final float PDF_FONT_SIZE = 10;
    private static final float PDF_WIDTH = 490;
    private static final int PDF_LINES = 48;
    private static final int EXCEL_WIDTH_UNIT = 256;
    private static final int ID_WIDTH = 38;
    private static final int NAME_WIDTH = 55;
    private static final int STATUS_WIDTH = 20;
    private static final int DATE_WIDTH = 16;
    private static final int STATUS_COLUMN = 2;
    private static final int START_COLUMN = 3;
    private static final int END_COLUMN = 4;
    private static final float PDF_LEADING = 15;
    private static final float PDF_LEFT = 48;
    private static final float PDF_TOP = 790;
    private static final float FONT_SCALE = 1000;
    private static final String[] HEADINGS = {"Project ID", "Name", "Status", "Start date", "End date"};

    private ProjectNativeExports() { }

    public record PortfolioRow(String projectId, String name, String status, String startDate, String endDate) { }

    public static byte[] render(String json, String format) throws IOException {
        PortfolioRow[] rows = JsonMapper.builder().build().readValue(json, PortfolioRow[].class);
        if (rows.length > MAX_ROWS) {
            throw new IllegalArgumentException("Export page exceeds limit");
        }
        return switch (format) {
            case "XLSX" -> workbook(rows);
            case "PDF" -> pdf(rows);
            default -> throw new IllegalArgumentException("Unsupported export format");
        };
    }

    private static byte[] workbook(PortfolioRow... rows) throws IOException {
        try (XSSFWorkbook workbook = new XSSFWorkbook(); ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            Sheet sheet = workbook.createSheet("Project portfolio");
            Row header = sheet.createRow(0);
            CellStyle style = workbook.createCellStyle();
            org.apache.poi.ss.usermodel.Font font = workbook.createFont();
            font.setBold(true);
            style.setFont(font);
            for (int index = 0; index < HEADINGS.length; index++) {
                Cell cell = header.createCell(index);
                cell.setCellValue(HEADINGS[index]);
                cell.setCellStyle(style);
            }
            CellStyle dateStyle = workbook.createCellStyle();
            dateStyle.setDataFormat(workbook.createDataFormat().getFormat("yyyy-mm-dd"));
            int number = 1;
            for (PortfolioRow entry : rows) {
                Row row = sheet.createRow(number);
                number++;
                row.createCell(0).setCellValue(entry.projectId());
                row.createCell(1).setCellValue(entry.name());
                row.createCell(STATUS_COLUMN).setCellValue(entry.status());
                date(row.createCell(START_COLUMN), entry.startDate(), dateStyle);
                date(row.createCell(END_COLUMN), entry.endDate(), dateStyle);
            }
            sheet.setColumnWidth(0, ID_WIDTH * EXCEL_WIDTH_UNIT);
            sheet.setColumnWidth(1, NAME_WIDTH * EXCEL_WIDTH_UNIT);
            sheet.setColumnWidth(STATUS_COLUMN, STATUS_WIDTH * EXCEL_WIDTH_UNIT);
            sheet.setColumnWidth(START_COLUMN, DATE_WIDTH * EXCEL_WIDTH_UNIT);
            sheet.setColumnWidth(END_COLUMN, DATE_WIDTH * EXCEL_WIDTH_UNIT);
            sheet.createFreezePane(0, 1);
            workbook.write(output);
            return output.toByteArray();
        }
    }

    private static void date(Cell cell, String value, CellStyle style) {
        if (value != null) {
            cell.setCellValue(LocalDate.parse(value));
            cell.setCellStyle(style);
        }
    }

    private static byte[] pdf(PortfolioRow... rows) throws IOException {
        try (PDDocument document = new PDDocument(); ByteArrayOutputStream output = new ByteArrayOutputStream();
                InputStream fontStream = ProjectNativeExports.class.getResourceAsStream(
                        "/org/apache/pdfbox/resources/ttf/LiberationSans-Regular.ttf")) {
            if (fontStream == null) {
                throw new IOException("PDF font unavailable");
            }
            PDType0Font font = PDType0Font.load(document, fontStream);
            List<String> lines = new ArrayList<>();
            for (PortfolioRow row : rows) {
                wrap(lines, font, "Project: " + row.projectId());
                wrap(lines, font, "Name: " + row.name());
                wrap(lines, font, "Status: " + row.status());
                wrap(lines, font, "Dates: " + (row.startDate() == null ? "" : row.startDate())
                        + " — " + (row.endDate() == null ? "" : row.endDate()));
                lines.add("");
            }
            if (lines.isEmpty()) {
                lines.add("No matching projects");
            }
            for (int first = 0; first < lines.size(); first += PDF_LINES) {
                PDPage page = new PDPage(PDRectangle.A4);
                document.addPage(page);
                try (PDPageContentStream content = new PDPageContentStream(document, page)) {
                    content.beginText();
                    content.setFont(font, PDF_FONT_SIZE);
                    content.setLeading(PDF_LEADING);
                    content.newLineAtOffset(PDF_LEFT, PDF_TOP);
                    content.showText("Project portfolio — page " + (first / PDF_LINES + 1));
                    content.newLine();
                    content.newLine();
                    for (int index = first; index < Math.min(first + PDF_LINES, lines.size()); index++) {
                        content.showText(lines.get(index));
                        content.newLine();
                    }
                    content.endText();
                }
            }
            document.save(output);
            return output.toByteArray();
        }
    }

    private static void wrap(List<String> lines, PDType0Font font, String value) throws IOException {
        String clean = value.replaceAll("[\\p{Cc}]", " ");
        StringBuilder line = new StringBuilder();
        for (int index = 0; index < clean.length(); index = clean.offsetByCodePoints(index, 1)) {
            int codePoint = clean.codePointAt(index);
            String character = Character.toString(codePoint);
            if (font.getStringWidth(line.toString() + character) / FONT_SCALE * PDF_FONT_SIZE > PDF_WIDTH) {
                lines.add(line.toString());
                line.setLength(0);
            }
            line.append(character);
        }
        lines.add(line.toString());
    }
}
