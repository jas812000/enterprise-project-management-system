# Secure ClamAV transport

EPMS authenticates the local scanner endpoint and sends attachment contents only
through TLS 1.2 or 1.3. The Java client trusts the per-machine scanner certificate
and verifies its endpoint identity: IP subject alternative name (127.0.0.1)
for host development or the scanner-tls DNS subject alternative name for the
independent Compose installation. Missing trust material,
invalid/expired certificates, failed handshakes, invalid scan responses and
unavailable services return ERROR. Quarantine remains fail-closed.

## Independent full-application container stack

The [container operation guide](../docker/container/README.md) covers a separate
scanner pair on the private Compose networks. The backend connects to
`scanner-tls:3311` and validates the separately provisioned DNS certificate;
stunnel forwards to `clamav:3310`. Neither scanner port is published to the
host in this installation. Its scanner signature volume and owner-only
certificate files are independent of the host-development scanner. Do not
reuse the host loopback certificate or private key. The procedures below apply
to the separately maintained host-development scanner.

## Local infrastructure

Docker Compose starts ClamAV and stunnel on a dedicated Docker network. Only the
TLS port is published, bound to 127.0.0.1:3311. Stunnel decrypts traffic and forwards
it to clamd:3310 (the Compose service name is `clamav`). This internal hop is
plaintext; it is not a host-published port. This is server-authenticated TLS, not
mutual TLS. Local users/processes can request scans, and Docker administrators or
compromised hosts are outside this transport's protection. Production network
isolation and client authentication remain deployment-hardening requirements.
ClamAV retains outbound signature update connectivity. Do not attach unrelated
containers to this dedicated network or publish port 3310.

## Certificate provisioning

For each development Mac, create a private directory at
`~/.config/epms/clamav-tls` (permissions 0700). The B2 installer provisions a
self-signed RSA-3072 endpoint certificate valid for 365 days with an IP SAN of
127.0.0.1 and server authentication usage. The unencrypted service private key
must be readable only by its owner (0600); Docker mounts it read-only. The TLS process runs with your host UID/GID and
without Linux capabilities; the startup command supplies those IDs. No key or
certificate is generated inside the repository. Never commit or upload the key.
The Java trust anchor is this exact locally provisioned self-signed certificate,
not a public trust store. The default trust path is
`~/.config/epms/clamav-tls/server.crt`; JVM property `epms.clamav.certificate`
can select an explicit certificate file for controlled testing. Do not select an
untrusted file. The probe always uses the default path.

To provision independently, run the B2 installer with `--cert-only` or use its
OpenSSL configuration and commands from a reviewed copy. Existing certificate
pairs are never replaced automatically. To renew, stop EPMS and the scanner,
move the existing certificate pair to a protected backup outside Git, then use
`--cert-only` to generate a fresh pair. Start the services again and verify TLS
readiness before enabling scanning. Check expiration with:

```sh
openssl x509 -in ~/.config/epms/clamav-tls/server.crt -noout -dates
```

## Start and verify

From the EPMS root:

```sh
EPMS_SCANNER_UID="$(id -u)" EPMS_SCANNER_GID="$(id -g)" docker compose -f docker/clamav/compose.yaml up -d --build
docker compose -f docker/clamav/compose.yaml ps -a
python3 docker/clamav/probe.py
```

The initial build installs Debian's packaged stunnel4; ClamAV may need time to
update signatures. Expect an authenticated TLS PONG. The legacy `epms-clamav`
container must remain stopped after the secure endpoint has been verified.
Do not delete it until the replacement is accepted. No private key is stored in
Docker image layers. If a private environment explicitly sets
`EPMS_PROJECT_ATTACHMENTS_SCANNER_PORT`, set it to 3311. The opt-in scanner flag
and restricted database identity are unchanged.

Run live verification from `backend/`:

```sh
./mvnw -Depms.test.clamav.port=3311 verify
```

## Troubleshooting and shutdown

Check `docker compose -f docker/clamav/compose.yaml logs --tail 50` and the
certificate expiry. A failed handshake must never be repaired by disabling trust
or hostname checks. Confirm both services are running and the probe passes.
When stopping work, stop EPMS first, then run
`docker compose -f docker/clamav/compose.yaml stop`. Signature data is retained
in the named Docker volume. Do not remove the volume unnecessarily.

This configuration is local-development infrastructure. Production deployment
must define certificate issuance, rotation, access and network isolation for its
actual topology; it must not reuse the development private key.
