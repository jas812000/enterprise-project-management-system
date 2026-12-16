package com.jamesstevens.epms.project.service;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.nio.charset.StandardCharsets;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;

@EnabledIfSystemProperty(named = "epms.test.clamav.port", matches = "[0-9]+")
class ProjectLiveClamAvAcceptanceTest {
    @Test
    void photoScanAcceptsLargerContentWithoutRaisingProjectLimit() {
        int port = Integer.parseInt(System.getProperty("epms.test.clamav.port"));
        ProjectClamAvClient client = new ProjectClamAvClient(port);
        byte[] content = new byte[2 * 1_048_576];
        assertEquals("ERROR", client.scan(content));
        assertEquals("CLEAN", client.scanPhoto(content));
    }

    @Test
    void realClamdAcceptsCleanAndDetectsEicar() {
        int port = Integer.parseInt(System.getProperty("epms.test.clamav.port"));
        ProjectClamAvClient client = new ProjectClamAvClient(port);
        assertEquals("CLEAN", client.scan("EPMS clean test".getBytes(StandardCharsets.US_ASCII)));
        // Standard non-malicious antivirus test string; never executed or persisted.
        String fixture = "X5O!P%@AP[4\\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*";
        assertEquals("INFECTED", client.scan(fixture.getBytes(StandardCharsets.US_ASCII)));
    }
}
