package com.jamesstevens.epms.project;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.jamesstevens.epms.common.exception.ResourceNotFoundException;
import com.jamesstevens.epms.organization.service.AppearanceService;
import com.jamesstevens.epms.project.dto.ProjectPortfolioQuery;
import com.jamesstevens.epms.project.service.ProjectNativeExports;
import com.jamesstevens.epms.project.service.ProjectNativeExports.ReportInformation;
import com.jamesstevens.epms.project.service.ProjectReportPresentation;
import java.io.ByteArrayInputStream;
import java.util.Base64;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.apache.pdfbox.Loader;
import org.apache.pdfbox.text.PDFTextStripper;
import org.apache.poi.ss.usermodel.CellType;
import org.apache.poi.xssf.usermodel.XSSFWorkbook;
import org.junit.jupiter.api.Test;

class ProjectNativeExportsTest {
    private static final String PAGE = """
            [{"projectId":"test-id","name":"=1+1 café","status":"IN_PROGRESS",
              "startDate":"2026-12-04","endDate":"2027-03-05"}]
            """;
    private static final String TASK_PAGE = """
            [{"projectId":"task-1","name":"=1+1","status":"IN_PROGRESS",
              "startDate":"2027-03-01","endDate":"2027-03-31","team":"Development","workMinutes":90}]
            """;
    private static final ReportInformation INFORMATION = new ReportInformation("Acme Enterprises",
            "Acme Project Management", "Dec 31, 2026 at 18:00 UTC",
            "Current authorized page | Name: Alpha | Status: In Progress", 20, 0);
    private static final byte[] NO_LOGO = new byte[0];

    private static byte[] approvedLogo() {
        return Base64.getDecoder().decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC");
    }

    @Test
    void pdfKeepsCompleteUuidOnOneLine() throws Exception {
        String identifier = "99999999-9999-7999-9999-999999999999";
        byte[] portfolio = ProjectNativeExports.render(PAGE.replace("test-id", identifier),
                "PDF", INFORMATION, NO_LOGO);
        byte[] tasks = ProjectNativeExports.renderTasks(TASK_PAGE.replace("task-1", identifier),
                "PDF", INFORMATION, NO_LOGO);
        try (var portfolioDocument = Loader.loadPDF(portfolio);
                var taskDocument = Loader.loadPDF(tasks)) {
            assertTrue(new PDFTextStripper().getText(portfolioDocument).contains(identifier));
            assertTrue(new PDFTextStripper().getText(taskDocument).contains(identifier));
        }
    }

    @Test
    void taskReportsContainScopedTeamAndWorkMinutes() throws Exception {
        try (var workbook = new XSSFWorkbook(new ByteArrayInputStream(
                ProjectNativeExports.renderTasks(TASK_PAGE, "XLSX", INFORMATION, NO_LOGO)))) {
            var sheet = workbook.getSheet("Data");
            String[] headers = {"taskId", "title", "status", "startDate", "dueDate", "team", "visibleWorkMinutes"};
            for (int i = 0; i < headers.length; i++) {
                assertEquals(headers[i], sheet.getRow(0).getCell(i).getStringCellValue());
            }
            assertEquals(CellType.STRING, sheet.getRow(1).getCell(1).getCellType());
            assertEquals("Development", sheet.getRow(1).getCell(5).getStringCellValue());
            assertEquals(90.0, sheet.getRow(1).getCell(6).getNumericCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.renderTasks(TASK_PAGE, "PDF", INFORMATION, NO_LOGO))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("Task Report"));
            assertTrue(text.contains("task-1"));
            assertTrue(text.contains("Development"));
            assertTrue(text.contains("90"));
            assertTrue(text.contains("Mar 31, 2027"));
            assertTrue(text.contains("Due Date"));
        }
    }

    @Test
    void excelUsesLiteralTextAndNativeDate() throws Exception {
        byte[] bytes = ProjectNativeExports.render(PAGE, "XLSX", INFORMATION, approvedLogo());
        try (XSSFWorkbook workbook = new XSSFWorkbook(new ByteArrayInputStream(bytes))) {
            assertEquals(2, workbook.getNumberOfSheets());
            assertEquals("Report Information", workbook.getSheetName(0));
            assertEquals("Data", workbook.getSheetName(1));
            var information = workbook.getSheetAt(0);
            assertEquals("Acme Enterprises", information.getRow(2).getCell(1).getStringCellValue());
            assertEquals("Acme Project Management", information.getRow(3).getCell(1).getStringCellValue());
            assertEquals(INFORMATION.scope(), information.getRow(5).getCell(1).getStringCellValue());
            assertEquals("1", information.getRow(8).getCell(1).getStringCellValue());
            assertEquals(1, workbook.getAllPictures().size());
            assertArrayEquals(approvedLogo(), workbook.getAllPictures().getFirst().getData());
            var data = workbook.getSheet("Data");
            String[] headers = {"projectId", "name", "status", "startDate", "endDate"};
            for (int i = 0; i < headers.length; i++) {
                assertEquals(headers[i], data.getRow(0).getCell(i).getStringCellValue());
            }
            var row = data.getRow(1);
            assertEquals(CellType.STRING, row.getCell(1).getCellType());
            assertEquals("=1+1 café", row.getCell(1).getStringCellValue());
            assertEquals("IN_PROGRESS", row.getCell(2).getStringCellValue());
            assertEquals(CellType.NUMERIC, row.getCell(3).getCellType());
            assertEquals(4, row.getCell(3).getLocalDateTimeCellValue().getDayOfMonth());
            assertTrue(data.getPaneInformation().isFreezePane());
        }
    }

    @Test
    void multipleRowsRetainOrderAndLongNamesWrap() throws Exception {
        String page = "[{\"projectId\":\"first\",\"status\":\"PLANNED\",\"name\":\"" + "long name ".repeat(35)
                + "\"},{\"projectId\":\"second\",\"status\":\"PLANNED\",\"name\":\"second name\"}]";
        try (XSSFWorkbook workbook = new XSSFWorkbook(new ByteArrayInputStream(
                ProjectNativeExports.render(page, "XLSX", INFORMATION, NO_LOGO)))) {
            var sheet = workbook.getSheet("Data");
            assertEquals("first", sheet.getRow(1).getCell(0).getStringCellValue());
            assertEquals("second", sheet.getRow(2).getCell(0).getStringCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render(page, "PDF", INFORMATION, NO_LOGO))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("first"));
            assertTrue(text.contains("second"));
            assertTrue(text.indexOf("first") < text.indexOf("second"));
            assertTrue(text.contains("long name"));
        }
    }

    @Test
    void maximumPageExportsRetainAllRowsAndRepeatBranding() throws Exception {
        String page = rows(100);
        try (var workbook = new XSSFWorkbook(new ByteArrayInputStream(
                ProjectNativeExports.render(page, "XLSX", INFORMATION, NO_LOGO)))) {
            assertEquals(100, workbook.getSheet("Data").getLastRowNum());
            assertEquals("row-99", workbook.getSheet("Data").getRow(100).getCell(0).getStringCellValue());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render(page, "PDF", INFORMATION, approvedLogo()))) {
            assertTrue(document.getNumberOfPages() > 1);
            PDFTextStripper stripper = new PDFTextStripper();
            String text = stripper.getText(document);
            for (int i = 0; i < 100; i++) {
                assertTrue(java.util.regex.Pattern.compile("\\brow-" + i + "\\b").matcher(text).find(),
                        "Missing row " + i);
            }
            for (int i = 1; i <= document.getNumberOfPages(); i++) {
                stripper.setStartPage(i);
                stripper.setEndPage(i);
                String pageText = stripper.getText(document);
                assertTrue(pageText.contains("Project ID"));
                assertTrue(pageText.contains("Acme Enterprises"));
                assertTrue(pageText.contains("Page " + i + " of " + document.getNumberOfPages()));
                assertTrue(document.getPage(i - 1).getResources().getXObjectNames().iterator().hasNext());
            }
        }
        assertThrows(IllegalArgumentException.class,
                () -> ProjectNativeExports.render(rows(101), "PDF", INFORMATION, NO_LOGO));
    }

    private static String rows(int count) {
        return IntStream.range(0, count)
                .mapToObj(i -> "{\"projectId\":\"row-" + i + "\",\"name\":\"Project " + i
                        + "\",\"status\":\"PLANNED\"}")
                .collect(Collectors.joining(",", "[", "]"));
    }

    @Test
    void pdfIsReadableAndContainsAuthorizedRows() throws Exception {
        try (var document = Loader.loadPDF(ProjectNativeExports.render(PAGE, "PDF", INFORMATION, approvedLogo()))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("Project Portfolio Report"));
            assertTrue(text.contains("Acme Project Management"));
            assertTrue(text.contains("test-id"));
            assertTrue(text.contains("café"));
            assertTrue(text.contains("In Progress"));
            assertTrue(text.contains("Dec 4, 2026"));
            assertTrue(text.contains("Mar 5, 2027"));
            assertFalse(text.contains("IN_PROGRESS"));
            assertFalse(text.contains("2026-12-04"));
            assertTrue(document.getPage(0).getMediaBox().getWidth() > document.getPage(0).getMediaBox().getHeight());
            assertTrue(document.getPage(0).getResources().getXObjectNames().iterator().hasNext());
        }
        try (var document = Loader.loadPDF(ProjectNativeExports.render("[]", "PDF", INFORMATION, NO_LOGO))) {
            assertTrue(new PDFTextStripper().getText(document).contains("No matching projects"));
            assertFalse(document.getPage(0).getResources().getXObjectNames().iterator().hasNext());
        }
    }

    @Test
    void presentationReadsOnlyPublishedBranding() throws Exception {
        AppearanceService appearance = mock(AppearanceService.class);
        ProjectReportPresentation presentation = new ProjectReportPresentation(appearance);
        ProjectPortfolioQuery query = new ProjectPortfolioQuery("Alpha", "IN_PROGRESS", null, null,
                null, "NAME", 20, 0);
        when(appearance.displayBranding()).thenReturn("""
                {"organizationName":"Acme Enterprises","applicationName":"Acme Project Management",
                 "hasLogo":false,"logoId":null}
                """);
        try (var document = Loader.loadPDF(presentation.portfolio(PAGE, "PDF", query))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("Acme Project Management"));
            assertTrue(text.contains("Name: Alpha"));
            assertFalse(document.getPage(0).getResources().getXObjectNames().iterator().hasNext());
        }
        verify(appearance, never()).displayLogo();
        when(appearance.displayBranding()).thenReturn("""
                {"organizationName":"Acme Enterprises","applicationName":"Acme Project Management",
                 "hasLogo":true,"logoId":"01a2ce9e-a6a0-78b7-baa6-52b7f9e375d3"}
                """);
        when(appearance.displayLogo()).thenReturn(approvedLogo());
        try (var document = Loader.loadPDF(presentation.portfolio(PAGE, "PDF", query))) {
            assertTrue(document.getPage(0).getResources().getXObjectNames().iterator().hasNext());
        }
        when(appearance.displayLogo()).thenThrow(new ResourceNotFoundException("Logo removed"));
        try (var document = Loader.loadPDF(presentation.portfolio(PAGE, "PDF", query))) {
            assertFalse(document.getPage(0).getResources().getXObjectNames().iterator().hasNext());
            assertTrue(new PDFTextStripper().getText(document).contains("Acme Project Management"));
        }
    }

    @Test
    void unsupportedPdfGlyphDoesNotAbortExport() throws Exception {
        String page = PAGE.replace("café", "café 漢");
        try (var document = Loader.loadPDF(ProjectNativeExports.render(page, "PDF", INFORMATION, NO_LOGO))) {
            String text = new PDFTextStripper().getText(document);
            assertTrue(text.contains("café"));
            assertTrue(text.contains("U+6F22") || text.contains("漢"));
        }
    }
}
