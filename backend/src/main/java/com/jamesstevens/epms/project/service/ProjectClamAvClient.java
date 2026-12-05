package com.jamesstevens.epms.project.service;

import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;

/** Local clamd INSTREAM client. An incomplete or unknown response never releases content. */
public final class ProjectClamAvClient {
    private static final int TIMEOUT_MS = 10_000;
    private static final int MAX_CONTENT = 1_048_576;
    private static final int MAX_RESPONSE = 1024;
    private static final int MAX_PORT = 65_535;
    private static final String ERROR = "ERROR";
    private static final String CLEAN_RESPONSE = "stream: OK";
    private final int port;

    public ProjectClamAvClient(int port) {
        if (port < 1 || port > MAX_PORT) {
            throw new IllegalArgumentException("Invalid clamd port");
        }
        this.port = port;
    }

    public String scan(byte[] content) {
        String result = ERROR;
        if (content != null && content.length > 0 && content.length <= MAX_CONTENT) {
            try (Socket socket = new Socket()) {
                socket.connect(new InetSocketAddress(InetAddress.getLoopbackAddress(), port), TIMEOUT_MS);
                socket.setSoTimeout(TIMEOUT_MS);
                try (DataOutputStream output = new DataOutputStream(socket.getOutputStream());
                        InputStream input = socket.getInputStream()) {
                    output.write("zINSTREAM\0".getBytes(StandardCharsets.US_ASCII));
                    output.writeInt(content.length);
                    output.write(content);
                    output.writeInt(0);
                    output.flush();
                    result = readOutcome(socket, input);
                }
            } catch (IOException exception) {
                result = ERROR;
            }
        }
        return result;
    }

    private static String readOutcome(Socket socket, InputStream input) throws IOException {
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
