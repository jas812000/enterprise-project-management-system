package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jamesstevens.epms.project.service.ProjectNativeExports;
import java.io.ByteArrayInputStream;
import org.apache.pdfbox.Loader;
import org.apache.pdfbox.text.PDFTextStripper;
import org.apache.poi.ss.usermodel.CellType;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import org.junit.jupiter.api.Test;

class ProjectNativeExportsTest {
    private static final String PAGE = """
            [{"projectId":"test-id","name":"=1+1 café","status":"PLANNED",
              "startDate":"2026-12-04","endDate":"2026-12-05"}]
            """;

    @Test
    void taskReportsContainScopedTeamAndWorkMinutes() throws Exception {
        String page = """
                [{"projectId":"task-1","name":"=1+1","status":"IN_PROGRESS",
                  "startDate":"2027-03-01","endDate":"2027-03-31","team":"Development","workMinutes":90}]
                """;
        try (var workbook = new XSSFWorkbook(new ByteArrayInputStream(
                ProjectNativeExports.renderTasks(page, "XLSX")))) {
            var sheet = workbook.getSheetAt(0);
            assertEquals("Task ID", sheet.getRow(0).getCell(0).getStringCellValue());
            assertEquals(CellType.STRING, sheet.getRow(1).getCell(1).getCellType());
            assertEquals("Development", sheet.getRow(1).getCell(5).getStringCellValue());
            assertEquals(90.0, sheet.getRow(1).getCell(6).getNumericCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.renderTasks(page, "PDF"))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("Task: task-1"));
            assertTrue(text.contains("Visible work minutes: 90"));
        }
    }

    @Test
    void excelUsesLiteralTextAndNativeDate() throws Exception {
        byte[] bytes = ProjectNativeExports.render(PAGE, "XLSX");
        try (XSSFWorkbook workbook = new XSSFWorkbook(new ByteArrayInputStream(bytes))) {
            var row = workbook.getSheetAt(0).getRow(1);
            assertEquals(CellType.STRING, row.getCell(1).getCellType());
            assertEquals("=1+1 café", row.getCell(1).getStringCellValue());
            assertEquals(CellType.NUMERIC, row.getCell(3).getCellType());
            assertEquals(4, row.getCell(3).getLocalDateTimeCellValue().getDayOfMonth());
        }
    }

    @Test
    void multipleRowsRetainOrderAndLongNamesWrap() throws Exception {
        String page = "[{\"projectId\":\"first\",\"status\":\"PLANNED\",\"name\":\"" + "long name ".repeat(35)
                + "\"},{\"projectId\":\"second\",\"status\":\"PLANNED\",\"name\":\"second name\"}]";
        try (XSSFWorkbook workbook = new XSSFWorkbook(new ByteArrayInputStream(
                ProjectNativeExports.render(page, "XLSX")))) {
            var sheet = workbook.getSheetAt(0);
            assertEquals("first", sheet.getRow(1).getCell(0).getStringCellValue());
            assertEquals("second", sheet.getRow(2).getCell(0).getStringCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render(page, "PDF"))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("Project: first"));
            assertTrue(text.contains("Project: second"));
            assertTrue(text.indexOf("Project: first") < text.indexOf("Project: second"));
        }
    }

    @Test
    void maximumPageExportsRetainAllRows() throws Exception {
        String page = java.util.stream.IntStream.range(0, 100)
                .mapToObj(i -> "{\"projectId\":\"row-" + i + "\",\"name\":\"Project " + i
                        + "\",\"status\":\"PLANNED\"}")
                .collect(java.util.stream.Collectors.joining(",", "[", "]"));
        try (var workbook = new XSSFWorkbook(new ByteArrayInputStream(ProjectNativeExports.render(page, "XLSX")))) {
            assertEquals(100, workbook.getSheetAt(0).getLastRowNum());
            assertEquals("row-99", workbook.getSheetAt(0).getRow(100).getCell(0).getStringCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render(page, "PDF"))) {
            assertTrue(document.getNumberOfPages() > 1);
            assertTrue(new PDFTextStripper().getText(document).contains("row-99"));
        }
    }

    @Test
    void pdfIsReadableAndContainsAuthorizedRows() throws Exception {
        try (var document = Loader.loadPDF(ProjectNativeExports.render(PAGE, "PDF"))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("test-id"));
            assertTrue(text.contains("café"));
            assertTrue(text.contains("2026-12-04"));
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render("[]", "PDF"))) {
            assertTrue(new PDFTextStripper().getText(document).contains("No matching projects"));
        }
    }
}
