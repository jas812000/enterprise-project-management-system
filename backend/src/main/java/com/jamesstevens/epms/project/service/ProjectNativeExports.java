package com.jamesstevens.epms.project.service;

import java.awt.Color;
import java.awt.Dimension;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.Locale;
import org.apache.poi.ss.usermodel.Cell;
import org.apache.poi.ss.usermodel.CellStyle;
import org.apache.poi.ss.usermodel.ClientAnchor;
import org.apache.poi.ss.usermodel.FillPatternType;
import org.apache.poi.ss.usermodel.Font;
import org.apache.poi.ss.usermodel.IndexedColors;
import org.apache.poi.ss.usermodel.Picture;
import org.apache.poi.ss.usermodel.Row;
import org.apache.poi.ss.usermodel.Sheet;
import org.apache.poi.ss.usermodel.Workbook;
import org.apache.poi.ss.util.CellRangeAddress;
import org.apache.poi.xssf.usermodel.DefaultIndexedColorMap;
import org.apache.poi.xssf.usermodel.XSSFCellStyle;
import org.apache.poi.xssf.usermodel.XSSFColor;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import tools.jackson.databind.json.JsonMapper;

/** Native exports from the bounded, database-authorized report page. */
public final class ProjectNativeExports {
    private static final int MAX_ROWS = 100;
    private static final int EXCEL_WIDTH_UNIT = 256;
    private static final Color HEADING_NAVY = new Color(0x17365D);
    private static final int INFO_LABEL_WIDTH = 25;
    private static final int INFO_VALUE_WIDTH = 90;
    private static final int INFO_LOGO_COLUMN_WIDTH = 40;
    private static final int INFO_REPORT_ROW = 1;
    private static final int INFO_ORGANIZATION_ROW = 2;
    private static final int INFO_APPLICATION_ROW = 3;
    private static final int INFO_GENERATED_ROW = 4;
    private static final int INFO_SCOPE_ROW = 5;
    private static final int INFO_LIMIT_ROW = 6;
    private static final int INFO_OFFSET_ROW = 7;
    private static final int INFO_COUNT_ROW = 8;
    private static final double LOGO_MAX_WIDTH = 220.0;
    private static final double LOGO_MAX_HEIGHT = 100.0;
    private static final int INFO_LINE_HEIGHT = 16;
    private static final int INFO_CHARS_PER_LINE = 70;
    private static final int DATA_LINE_HEIGHT = 15;
    private static final int NAME_CHARS_PER_LINE = 40;
    private static final int TEAM_CHARS_PER_LINE = 25;
    private static final int STATUS_COLUMN = 2;
    private static final int START_COLUMN = 3;
    private static final int END_COLUMN = 4;
    private static final int TEAM_COLUMN = 5;
    private static final int WORK_COLUMN = 6;
    private static final int[] PROJECT_WIDTHS = {40, 55, 22, 16, 16};
    private static final int[] TASK_WIDTHS = {40, 55, 22, 16, 16, 35, 22};
    private static final String[] HEADINGS = {"projectId", "name", "status", "startDate", "endDate"};
    private static final String[] TASK_HEADINGS = {"taskId", "title", "status", "startDate", "dueDate",
            "team", "visibleWorkMinutes"};
    private static final DateTimeFormatter DISPLAY_DATE = DateTimeFormatter.ofPattern("MMM d, uuuu", Locale.US);

    private ProjectNativeExports() { }

    public record PortfolioRow(String projectId, String name, String status, String startDate, String endDate,
                               String team, Long workMinutes) { }

    public record ReportInformation(String organizationName, String applicationName, String generatedAt,
                                    String scope, int limit, int offset) { }

    public static byte[] render(String json, String format, ReportInformation information, byte[] logo)
            throws IOException {
        return renderPage(json, format, information, logo, false);
    }

    public static byte[] renderTasks(String json, String format, ReportInformation information, byte[] logo)
            throws IOException {
        return renderPage(json, format, information, logo, true);
    }

    private static byte[] renderPage(String json, String format, ReportInformation information, byte[] logo,
            boolean taskReport) throws IOException {
        PortfolioRow[] rows = JsonMapper.builder().build().readValue(json, PortfolioRow[].class);
        if (rows.length > MAX_ROWS) {
            throw new IllegalArgumentException("Export page exceeds limit");
        }
        return switch (format) {
            case "XLSX" -> workbook(taskReport, information, logo, rows);
            case "PDF" -> ProjectReportPdf.render(taskReport, information, logo, rows);
            default -> throw new IllegalArgumentException("Unsupported export format");
        };
    }

    /* default */ static String reportTitle(boolean taskReport) {
        return taskReport ? "Task Report" : "Project Portfolio Report";
    }

    /* default */ static String displayDate(String value) {
        return value == null ? "Not set" : LocalDate.parse(value).format(DISPLAY_DATE);
    }

    /* default */ static String displayStatus(String value) {
        StringBuilder label = new StringBuilder();
        for (String word : value.toLowerCase(Locale.ROOT).split("_")) {
            if (!word.isEmpty()) {
                if (!label.isEmpty()) {
                    label.append(' ');
                }
                label.append(Character.toUpperCase(word.charAt(0))).append(word.substring(1));
            }
        }
        return label.toString();
    }

    private static byte[] workbook(boolean taskReport, ReportInformation information, byte[] logo,
            PortfolioRow... rows) throws IOException {
        try (XSSFWorkbook workbook = new XSSFWorkbook(); ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            XSSFCellStyle headingStyle = workbook.createCellStyle();
            Font font = workbook.createFont();
            font.setBold(true);
            font.setColor(IndexedColors.WHITE.getIndex());
            headingStyle.setFont(font);
            headingStyle.setFillForegroundColor(
                    new XSSFColor(HEADING_NAVY, new DefaultIndexedColorMap()));
            headingStyle.setFillPattern(FillPatternType.SOLID_FOREGROUND);
            informationSheet(workbook, information, taskReport, rows.length, headingStyle, logo);
            dataSheet(workbook, taskReport, headingStyle, rows);
            workbook.write(output);
            return output.toByteArray();
        }
    }

    private static void informationSheet(XSSFWorkbook workbook, ReportInformation information, boolean taskReport,
            int rowCount, CellStyle headingStyle, byte[] logo) {
        Sheet sheet = workbook.createSheet("Report Information");
        Row header = sheet.createRow(0);
        header.createCell(0).setCellValue("Report Information");
        header.getCell(0).setCellStyle(headingStyle);
        header.createCell(1).setCellStyle(headingStyle);
        sheet.setColumnWidth(0, INFO_LABEL_WIDTH * EXCEL_WIDTH_UNIT);
        sheet.setColumnWidth(1, INFO_VALUE_WIDTH * EXCEL_WIDTH_UNIT);
        sheet.setColumnWidth(2, INFO_LOGO_COLUMN_WIDTH * EXCEL_WIDTH_UNIT);
        CellStyle wrapped = workbook.createCellStyle();
        wrapped.setWrapText(true);
        informationRow(sheet, INFO_REPORT_ROW, "Report", reportTitle(taskReport), wrapped);
        informationRow(sheet, INFO_ORGANIZATION_ROW, "Organization Name", information.organizationName(), wrapped);
        informationRow(sheet, INFO_APPLICATION_ROW, "Application Name", information.applicationName(), wrapped);
        informationRow(sheet, INFO_GENERATED_ROW, "Generated At", information.generatedAt(), wrapped);
        informationRow(sheet, INFO_SCOPE_ROW, "Scope and Filters", information.scope(), wrapped);
        informationRow(sheet, INFO_LIMIT_ROW, "Page Limit", Integer.toString(information.limit()), wrapped);
        informationRow(sheet, INFO_OFFSET_ROW, "Page Offset", Integer.toString(information.offset()), wrapped);
        informationRow(sheet, INFO_COUNT_ROW, "Exported Rows", Integer.toString(rowCount), wrapped);
        if (logo.length > 0) {
            int pictureIndex = workbook.addPicture(logo, Workbook.PICTURE_TYPE_PNG);
            ClientAnchor anchor = workbook.getCreationHelper().createClientAnchor();
            anchor.setCol1(2);
            anchor.setRow1(1);
            Picture picture = sheet.createDrawingPatriarch().createPicture(anchor, pictureIndex);
            Dimension image = picture.getImageDimension();
            double scale = Math.min(1, Math.min(LOGO_MAX_WIDTH / image.width, LOGO_MAX_HEIGHT / image.height));
            picture.resize(scale);
        }
    }

    private static void informationRow(Sheet sheet, int index, String label, String value, CellStyle wrapped) {
        Row row = sheet.createRow(index);
        row.createCell(0).setCellValue(label);
        Cell cell = row.createCell(1);
        cell.setCellValue(value);
        cell.setCellStyle(wrapped);
        row.setHeightInPoints(INFO_LINE_HEIGHT * wrappedLineCount(value, INFO_CHARS_PER_LINE));
    }

    private static void dataSheet(XSSFWorkbook workbook, boolean taskReport, CellStyle headingStyle,
            PortfolioRow... rows) {
        Sheet sheet = workbook.createSheet("Data");
        String[] headings = taskReport ? TASK_HEADINGS : HEADINGS;
        int[] widths = taskReport ? TASK_WIDTHS : PROJECT_WIDTHS;
        Row header = sheet.createRow(0);
        for (int index = 0; index < headings.length; index++) {
            Cell cell = header.createCell(index);
            cell.setCellValue(headings[index]);
            cell.setCellStyle(headingStyle);
            sheet.setColumnWidth(index, widths[index] * EXCEL_WIDTH_UNIT);
        }
        CellStyle dateStyle = workbook.createCellStyle();
        dateStyle.setDataFormat(workbook.createDataFormat().getFormat("yyyy-mm-dd"));
        CellStyle textStyle = workbook.createCellStyle();
        textStyle.setWrapText(true);
        int number = 1;
        for (PortfolioRow entry : rows) {
            Row row = sheet.createRow(number);
            number++;
            writeDataRow(row, entry, taskReport, dateStyle, textStyle);
        }
        sheet.createFreezePane(0, 1);
        sheet.setAutoFilter(new CellRangeAddress(0, rows.length, 0, headings.length - 1));
    }

    private static void writeDataRow(Row row, PortfolioRow entry, boolean taskReport, CellStyle dateStyle,
            CellStyle textStyle) {
        row.createCell(0).setCellValue(entry.projectId());
        Cell name = row.createCell(1);
        name.setCellValue(entry.name());
        name.setCellStyle(textStyle);
        row.createCell(STATUS_COLUMN).setCellValue(entry.status());
        date(row.createCell(START_COLUMN), entry.startDate(), dateStyle);
        date(row.createCell(END_COLUMN), entry.endDate(), dateStyle);
        int lines = wrappedLineCount(entry.name(), NAME_CHARS_PER_LINE);
        if (taskReport) {
            Cell team = row.createCell(TEAM_COLUMN);
            team.setCellValue(entry.team());
            team.setCellStyle(textStyle);
            row.createCell(WORK_COLUMN).setCellValue(entry.workMinutes() == null ? 0 : entry.workMinutes());
            lines = Math.max(lines, wrappedLineCount(entry.team(), TEAM_CHARS_PER_LINE));
        }
        row.setHeightInPoints(DATA_LINE_HEIGHT * lines);
    }

    private static int wrappedLineCount(String value, int charsPerLine) {
        return Math.max(1, (value.length() + charsPerLine - 1) / charsPerLine);
    }

    private static void date(Cell cell, String value, CellStyle style) {
        if (value != null) {
            cell.setCellValue(LocalDate.parse(value));
            cell.setCellStyle(style);
        }
    }
}
