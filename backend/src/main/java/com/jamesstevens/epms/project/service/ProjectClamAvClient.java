package com.jamesstevens.epms.project.service;

import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLParameters;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.TrustManagerFactory;

/** Authenticated local TLS clamd INSTREAM client. An incomplete or unknown response never releases content. */
public final class ProjectClamAvClient {
    private static final byte IPV4_LOOPBACK_FIRST_OCTET = 127;
    private static final String LOOPBACK = ipv4Loopback();
    private static final String CONTAINER_SCANNER = "scanner-tls";
    private static final int TIMEOUT_MS = 10_000;
    private static final int MAX_CONTENT = 1_048_576;
    private static final int MAX_PHOTO_CONTENT = 25 * 1_048_576;
    private static final int MAX_RESPONSE = 1024;
    private static final int MAX_PORT = 65_535;
    private static final String ERROR = "ERROR";
    private static final String CLEAN_RESPONSE = "stream: OK";
    private final int port;
    private final Path certificate;
    private final String host;

    public ProjectClamAvClient(int port) {
        this(port, Path.of(System.getProperty("epms.clamav.certificate",
                Path.of(System.getProperty("user.home"), ".config", "epms",
                        "clamav-tls", "server.crt").toString())),
                System.getProperty("epms.clamav.host", LOOPBACK));
    }

    /* default */ ProjectClamAvClient(int port, Path certificate) {
        this(port, certificate, LOOPBACK);
    }

    /* default */ ProjectClamAvClient(int port, Path certificate, String host) {
        if (port < 1 || port > MAX_PORT) {
            throw new IllegalArgumentException("Invalid clamd port");
        }
        if (!LOOPBACK.equals(host) && !CONTAINER_SCANNER.equals(host)) {
            throw new IllegalArgumentException("Unsupported clamd endpoint");
        }
        this.port = port;
        this.certificate = certificate;
        this.host = host;
    }

    private static String ipv4Loopback() {
        // Preserve the IPv4 certificate identity used by the existing local scanner.
        try {
            return InetAddress.getByAddress(
                    new byte[] {IPV4_LOOPBACK_FIRST_OCTET, 0, 0, 1}).getHostAddress();
        } catch (UnknownHostException exception) {
            throw new IllegalStateException("Invalid IPv4 loopback address", exception);
        }
    }

    public String scan(byte[] content) {
        return scanBounded(content, MAX_CONTENT);
    }

    public String scanPhoto(byte[] content) {
        return scanBounded(content, MAX_PHOTO_CONTENT);
    }

    private String scanBounded(byte[] content, int limit) {
        String result = ERROR;
        if (content != null && content.length > 0 && content.length <= limit) {
            try {
                result = transmit(content);
            } catch (IOException | GeneralSecurityException exception) {
                result = ERROR;
            }
        }
        return result;
    }

    private String transmit(byte[] content) throws IOException, GeneralSecurityException {
        SSLContext context = scannerContext();
        try (Socket connection = new Socket()) {
            connection.connect(new InetSocketAddress(host, port), TIMEOUT_MS);
            connection.setSoTimeout(TIMEOUT_MS);
            // The layered socket authenticates the configured service name, not a reverse DNS name.
            try (SSLSocket socket = (SSLSocket) context.getSocketFactory()
                    .createSocket(connection, host, port, true)) {
                SSLParameters parameters = socket.getSSLParameters();
                parameters.setEndpointIdentificationAlgorithm("HTTPS");
                parameters.setProtocols(new String[] {"TLSv1.3", "TLSv1.2"});
                socket.setSSLParameters(parameters);
                socket.setSoTimeout(TIMEOUT_MS);
                socket.startHandshake();
                try (DataOutputStream output = new DataOutputStream(socket.getOutputStream());
                        InputStream input = socket.getInputStream()) {
                    output.write("zINSTREAM\0".getBytes(StandardCharsets.US_ASCII));
                    output.writeInt(content.length);
                    output.write(content);
                    output.writeInt(0);
                    output.flush();
                    return readOutcome(socket, input);
                }
            }
        }
    }

    private SSLContext scannerContext() throws IOException, GeneralSecurityException {
        X509Certificate trusted;
        try (InputStream input = Files.newInputStream(certificate)) {
            trusted = (X509Certificate) CertificateFactory.getInstance("X.509").generateCertificate(input);
        }
        trusted.checkValidity();
        KeyStore trustStore = KeyStore.getInstance(KeyStore.getDefaultType());
        trustStore.load(null, null);
        trustStore.setCertificateEntry("epms-clamav", trusted);
        TrustManagerFactory trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        trust.init(trustStore);
        SSLContext context = SSLContext.getInstance("TLSv1.3");
        context.init(null, trust.getTrustManagers(), null);
        return context;
    }

    private static String readOutcome(SSLSocket socket, InputStream input) throws IOException {
        String result = ERROR;
        byte[] buffer = new byte[MAX_RESPONSE];
        long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(TIMEOUT_MS);
        for (int index = 0; index < buffer.length; index++) {
            long remaining = deadline - System.nanoTime();
            if (remaining <= 0) {
                break;
            }
            socket.setSoTimeout((int) Math.max(1, TimeUnit.NANOSECONDS.toMillis(remaining)));
            int value = input.read();
            if (value <= 0) {
                if (value == 0) {
                    result = outcome(new String(buffer, 0, index, StandardCharsets.US_ASCII));
                }
                break;
            }
            buffer[index] = (byte) value;
        }
        return result;
    }

    /* default */ static String outcome(String response) {
        String result = ERROR;
        if (CLEAN_RESPONSE.equals(response)) {
            result = "CLEAN";
        } else if (response.matches("stream: [A-Za-z0-9._ -]+ FOUND")) {
            result = "INFECTED";
        }
        return result;
    }
}
