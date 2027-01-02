package com.jamesstevens.epms.project.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.DataInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.KeyManagerFactory;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLServerSocket;
import javax.net.ssl.SSLSocket;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ProjectClamAvClientTest {
    @TempDir
    static Path directory;
    private static SSLContext trustedServer;
    private static SSLContext wrongServer;
    private static SSLContext dnsServer;
    private static final String HOST = "127.0.0.1";
    private static final String TRUSTED = "trusted";
    private static final String WRONG = "wrong";
    private static final String DNS = "dns";
    private static final String ERROR = "ERROR";

    @BeforeAll
    static void createCertificates() throws Exception {
        trustedServer = certificate(TRUSTED, "ip:" + HOST);
        wrongServer = certificate(WRONG, "ip:127.0.0.2");
        dnsServer = certificate(DNS, "dns:scanner-tls");
    }

    private static SSLContext certificate(String name, String san) throws Exception {
        Path store = directory.resolve(name + ".p12");
        // Ephemeral test-only key material; never used for application trust.
        String fixturePassword = "changeit";
        Process process = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "keytool").toString(),
                "-genkeypair", "-alias", name, "-keyalg", "RSA", "-keysize", "2048", "-storetype", "PKCS12",
                "-keystore", store.toString(), "-storepass", fixturePassword, "-keypass", fixturePassword,
                "-dname", "CN=" + name, "-ext", "SAN=" + san, "-validity", "2", "-noprompt")
                .redirectErrorStream(true).redirectOutput(directory.resolve(name + ".log").toFile()).start();
        boolean finished = process.waitFor(30, TimeUnit.SECONDS);
        if (!finished) {
            process.destroyForcibly();
        }
        assertTrue(finished, "Test certificate generation timed out");
        assertEquals(0, process.exitValue());
        KeyStore keys = KeyStore.getInstance("PKCS12");
        try (var input = Files.newInputStream(store)) {
            keys.load(input, fixturePassword.toCharArray());
        }
        Files.write(directory.resolve(name + ".crt"), keys.getCertificate(name).getEncoded());
        KeyManagerFactory managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        managers.init(keys, fixturePassword.toCharArray());
        SSLContext context = SSLContext.getInstance("TLSv1.3");
        context.init(managers.getKeyManagers(), null, null);
        return context;
    }

    private static Path trust(String name) {
        return directory.resolve(name + ".crt");
    }

    @Test
    void invalidContentAndScannerIdentityFailClosed() {
        var client = new ProjectClamAvClient(3311, trust(TRUSTED));
        assertEquals(ERROR, client.scan(null));
        assertEquals(ERROR, client.scan(new byte[0]));
        assertEquals(ERROR, client.scan(new byte[1_048_577]));
        assertThrows(IllegalStateException.class,
                () -> new ProjectAttachmentScannerAutomation("unused", "wrong-role", "unused", 3311));
    }

    @Test
    void invalidPortsAreRejected() {
        assertThrows(IllegalArgumentException.class, () -> new ProjectClamAvClient(0));
        assertThrows(IllegalArgumentException.class, () -> new ProjectClamAvClient(65_536));
    }

    @Test
    void containerScannerHostnameIsExplicitAndOtherDestinationsAreRejected() {
        var client = new ProjectClamAvClient(3311, trust(TRUSTED), "scanner-tls");
        assertEquals(ERROR, client.scan(new byte[0]));
        assertThrows(IllegalArgumentException.class,
                () -> new ProjectClamAvClient(3311, trust(TRUSTED), "scanner.example.invalid"));
        assertThrows(IllegalArgumentException.class,
                () -> new ProjectClamAvClient(3311, trust(TRUSTED), "127.0.0.2"));
    }

    @Test
    void completeInfectedResponseIsRecognized() throws Exception {
        verifyResponse("stream: Fixture FOUND\0", "INFECTED", "TLSv1.3");
    }

    @Test
    void oversizedResponseFailsClosed() throws Exception {
        verifyResponse("x".repeat(1024) + "\0", ERROR, "TLSv1.3");
    }

    @Test
    void unterminatedCleanResponseIsNotAccepted() throws Exception {
        verifyResponse("stream: OK", ERROR, "TLSv1.2");
    }

    @Test
    void protocolRequiresCompleteRecognizedOutcome() throws Exception {
        assertEquals("CLEAN", ProjectClamAvClient.outcome("stream: OK"));
        assertEquals("INFECTED", ProjectClamAvClient.outcome("stream: Eicar-Test-Signature FOUND"));
        assertEquals(ERROR, ProjectClamAvClient.outcome("stream: INSTREAM size limit exceeded. ERROR"));
        assertEquals(ERROR, ProjectClamAvClient.outcome("OK"));
        assertEquals(ERROR, ProjectClamAvClient.outcome("stream: OK garbage"));
        verifyResponse("stream: OK\0", "CLEAN", "TLSv1.2");
        verifyResponse("stream: OK\0", "CLEAN", "TLSv1.3");
    }

    @Test
    void untrustedCertificateFailsClosed() throws Exception {
        verifyRejected(trustedServer, trust(WRONG));
    }

    @Test
    void trustedCertificateWithWrongIdentityFailsClosed() throws Exception {
        verifyRejected(wrongServer, trust(WRONG));
    }

    @Test
    void dnsOnlyCertificateCannotAuthenticateLoopbackIp() throws Exception {
        verifyRejected(dnsServer, trust(DNS));
    }

    @Test
    void missingCertificateFailsClosed() {
        assertEquals(ERROR, new ProjectClamAvClient(3311, directory.resolve("absent.crt")).scan(new byte[] {1}));
    }

    @Test
    void plaintextEndpointCannotReceiveAttachment() throws Exception {
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName(HOST));
                var executor = Executors.newSingleThreadExecutor()) {
            server.setSoTimeout(5000);
            var observed = executor.submit(() -> {
                try (Socket socket = server.accept()) {
                    socket.setSoTimeout(5000);
                    int firstByte = socket.getInputStream().read();
                    assertEquals(22, firstByte, "Only a TLS handshake may precede authentication");
                    socket.getOutputStream().write("stream: OK\0".getBytes(StandardCharsets.US_ASCII));
                    return true;
                }
            });
            assertEquals(ERROR, new ProjectClamAvClient(server.getLocalPort(), trust(TRUSTED)).scan(new byte[] {1}));
            assertTrue(observed.get(15, TimeUnit.SECONDS));
        }
    }

    @Test
    void unavailableEndpointFailsClosed() throws Exception {
        int port;
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName(HOST))) {
            port = server.getLocalPort();
        }
        assertEquals(ERROR, new ProjectClamAvClient(port, trust(TRUSTED)).scan(new byte[] {1}));
    }

    private static SSLServerSocket server(SSLContext context) throws IOException {
        var server = (SSLServerSocket) context.getServerSocketFactory()
                .createServerSocket(0, 1, InetAddress.getByName(HOST));
        server.setSoTimeout(5000);
        return server;
    }

    private static void verifyResponse(String response, String expected, String protocol) throws Exception {
        byte[] bytes = "clean test".getBytes(StandardCharsets.US_ASCII);
        try (SSLServerSocket server = server(trustedServer); var executor = Executors.newSingleThreadExecutor()) {
            server.setEnabledProtocols(new String[] {protocol});
            var observed = executor.submit(() -> {
                try (SSLSocket socket = (SSLSocket) server.accept();
                        DataInputStream input = new DataInputStream(socket.getInputStream())) {
                    socket.setSoTimeout(5000);
                    socket.startHandshake();
                    assertEquals(protocol, socket.getSession().getProtocol());
                    assertArrayEquals("zINSTREAM\0".getBytes(StandardCharsets.US_ASCII), input.readNBytes(10));
                    assertEquals(bytes.length, input.readInt());
                    assertArrayEquals(bytes, input.readNBytes(bytes.length));
                    assertEquals(0, input.readInt());
                    socket.getOutputStream().write(response.getBytes(StandardCharsets.US_ASCII));
                    return true;
                }
            });
            assertEquals(expected, new ProjectClamAvClient(server.getLocalPort(), trust(TRUSTED)).scan(bytes));
            assertTrue(observed.get(15, TimeUnit.SECONDS));
        }
    }

    private static void verifyRejected(SSLContext context, Path certificate) throws Exception {
        try (SSLServerSocket server = server(context); var executor = Executors.newSingleThreadExecutor()) {
            server.setEnabledProtocols(new String[] {"TLSv1.2"});
            var observed = executor.submit(() -> {
                try (SSLSocket socket = (SSLSocket) server.accept()) {
                    socket.setSoTimeout(5000);
                    assertThrows(IOException.class, socket::startHandshake);
                    return true;
                }
            });
            assertEquals(ERROR, new ProjectClamAvClient(server.getLocalPort(), certificate).scan(new byte[] {1}));
            assertTrue(observed.get(15, TimeUnit.SECONDS));
        }
    }
}
