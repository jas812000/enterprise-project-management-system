"""Verify the local scanner through its authenticated TLS endpoint."""
import socket
import ssl
from pathlib import Path


def main():
    """Require an authenticated, complete clamd PONG response."""
    certificate = Path.home() / ".config/epms/clamav-tls/server.crt"
    try:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_verify_locations(cafile=str(certificate))
        with socket.create_connection(("127.0.0.1", 3311), timeout=5) as connection:
            with context.wrap_socket(connection, server_hostname="127.0.0.1") as secured:
                secured.sendall(b"zPING\0")
                response = bytearray()
                while len(response) < 16 and not response.endswith(b"\0"):
                    chunk = secured.recv(16)
                    if not chunk:
                        break
                    response.extend(chunk)
                if response != b"PONG\0":
                    raise ValueError("Invalid clamd response")
        print("PASS: authenticated TLS PONG")
        return 0
    except (OSError, ValueError) as exc:
        print(f"FAIL: secure scanner unavailable: {exc}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
