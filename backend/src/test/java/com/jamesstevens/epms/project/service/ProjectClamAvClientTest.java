package com.jamesstevens.epms.project.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.io.DataInputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

class ProjectClamAvClientTest {
    @Test
    void invalidContentAndScannerIdentityFailClosed() {
        var client = new ProjectClamAvClient(3310);
        assertEquals("ERROR", client.scan(null));
        assertEquals("ERROR", client.scan(new byte[0]));
        assertEquals("ERROR", client.scan(new byte[1_048_577]));
        assertThrows(IllegalStateException.class,
                () -> new ProjectAttachmentScannerAutomation("unused", "wrong-role", "unused", 3310));
    }

    @Test
    void invalidPortsAreRejected() {
        assertThrows(IllegalArgumentException.class, () -> new ProjectClamAvClient(0));
        assertThrows(IllegalArgumentException.class, () -> new ProjectClamAvClient(65_536));
    }

    @Test
    void completeInfectedResponseIsRecognized() throws Exception {
        verifyResponse("stream: Fixture FOUND\0", "INFECTED");
    }

    @Test
    void oversizedResponseFailsClosed() throws Exception {
        verifyResponse("x".repeat(1024) + "\0", "ERROR");
    }

    private void verifyResponse(String response, String expected) throws Exception {
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
                var executor = Executors.newSingleThreadExecutor()) {
            var result = executor.submit(() -> {
                try (Socket socket = server.accept();
                        DataInputStream input = new DataInputStream(socket.getInputStream())) {
                    socket.setSoTimeout(3000);
                    assertArrayEquals("zINSTREAM\0".getBytes(StandardCharsets.US_ASCII), input.readNBytes(10));
                    assertEquals(1, input.readInt());
                    assertEquals(1, input.readUnsignedByte());
                    assertEquals(0, input.readInt());
                    socket.getOutputStream().write(response.getBytes(StandardCharsets.US_ASCII));
                    return true;
                }
            });
            assertEquals(expected, new ProjectClamAvClient(server.getLocalPort()).scan(new byte[] {1}));
            result.get(15, TimeUnit.SECONDS);
        }
    }

    @Test
    void unterminatedCleanResponseIsNotAccepted() throws Exception {
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
                var executor = Executors.newSingleThreadExecutor()) {
            var result = executor.submit(() -> {
                try (Socket socket = server.accept();
                        DataInputStream input = new DataInputStream(socket.getInputStream())) {
                    socket.setSoTimeout(3000);
                    input.readNBytes(10);
                    int length = input.readInt();
                    input.readNBytes(length);
                    assertEquals(0, input.readInt());
                    socket.getOutputStream().write("stream: OK".getBytes(StandardCharsets.US_ASCII));
                    return true;
                }
            });
            assertEquals("ERROR", new ProjectClamAvClient(server.getLocalPort()).scan(new byte[] {1}));
            result.get(15, TimeUnit.SECONDS);
        }
    }

    @Test
    void protocolRequiresCompleteRecognizedOutcome() throws Exception {
        assertEquals("CLEAN", ProjectClamAvClient.outcome("stream: OK"));
        assertEquals("INFECTED", ProjectClamAvClient.outcome("stream: Eicar-Test-Signature FOUND"));
        assertEquals("ERROR", ProjectClamAvClient.outcome("stream: INSTREAM size limit exceeded. ERROR"));
        assertEquals("ERROR", ProjectClamAvClient.outcome("OK"));
        assertEquals("ERROR", ProjectClamAvClient.outcome("stream: OK garbage"));
        byte[] bytes = "clean test".getBytes(StandardCharsets.UTF_8);
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
             var executor = Executors.newSingleThreadExecutor()) {
            var result = executor.submit(() -> {
                try (Socket socket = server.accept();
                     DataInputStream input = new DataInputStream(socket.getInputStream())) {
                    socket.setSoTimeout(3000);
                    assertArrayEquals("zINSTREAM\0".getBytes(StandardCharsets.US_ASCII), input.readNBytes(10));
                    assertEquals(bytes.length, input.readInt());
                    assertArrayEquals(bytes, input.readNBytes(bytes.length));
                    assertEquals(0, input.readInt());
                    socket.getOutputStream().write("stream: OK\0".getBytes(StandardCharsets.US_ASCII));
                    return true;
                }
            });
            assertEquals("CLEAN", new ProjectClamAvClient(server.getLocalPort()).scan(bytes));
            result.get(15, TimeUnit.SECONDS);
        }
    }
}
