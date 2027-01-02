#!/usr/bin/env python3
"""Operate the independent, local-only EPMS Compose installation.

The existing tools/database/migrate.py remains the sole migration operator.
Nothing in this utility targets the shared PostgreSQL installation on 5432.
"""
import argparse
import getpass
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess  # nosec B404 - fixed argv for reviewed Docker and database tools
import sys
from datetime import datetime

ROOT = Path(__file__).resolve().parents[2]
PRIVATE = Path.home() / ".config" / "epms" / "container"
PROJECT = "epms-container"
PORT = "15432"
ADMIN = "epms_container_admin"
URL = "jdbc:" + "postgresql://127.0.0.1:" + PORT + "/epms"
VOLUME = PROJECT + "_db-data"
LOCK = PRIVATE / "images.env"
ROLE_FILES = {
    "epms_app": "app_password",
    "epms_rbac_runtime": "rbac_password",
    "epms_migrator": "migrator_password",
    "epms_attachment_scanner": "scanner_password",
}
OWNERS = ("epms_rbac_function_owner", "epms_bootstrap_owner", "epms_auth_function_owner",
          "epms_security_admin")
ROLES = (*ROLE_FILES, "epms_bootstrap_runtime", *OWNERS)
SECRET_FILES = ("admin_password", *ROLE_FILES.values(), "rate_hmac", "audit_hmac")
IMAGE_TAGS = {
    "EPMS_CONTAINER_JDK_IMAGE": "eclipse-temurin:25-jdk-noble",
    "EPMS_CONTAINER_JRE_IMAGE": "eclipse-temurin:25-jre-noble",
    "EPMS_CONTAINER_NODE_IMAGE": "node:24.12.0-bookworm-slim",
    "EPMS_CONTAINER_NGINX_IMAGE": "nginxinc/nginx-unprivileged:stable-alpine",
    "EPMS_CONTAINER_POSTGRES_IMAGE": "postgres:18.6",
    "EPMS_CONTAINER_CLAMAV_IMAGE": "clamav/clamav:1.5",
    "EPMS_CONTAINER_MAILPIT_IMAGE": "axllent/mailpit:v1.34.0",
    "EPMS_CONTAINER_STUNNEL_BASE": "debian:bookworm-slim",
}


def clean_env():
    """Do not forward shared database, Spring, Flyway or Compose configuration."""
    prefixes = ("EPMS_", "PG", "FLYWAY_", "COMPOSE_", "POSTGRES_", "SPRING_")
    blocked = ("JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS",
               "MAVEN_ARGS", "MAVEN_OPTS")
    return {k: v for k, v in os.environ.items()
            if not k.startswith(prefixes) and k not in blocked}


def safe_run(args, *, env=None, input_text=None, timeout=120, stream=False):
    """Fixed, reviewed commands only; never record arbitrary database stderr."""
    result = subprocess.run(  # nosec B603 - arguments are explicitly assembled, no shell
        args, cwd=ROOT, env=clean_env() if env is None else env,
        input=input_text, text=True, capture_output=not stream,
        timeout=timeout, check=False)
    if result.returncode:
        raise RuntimeError(f"{args[0]} operation failed (exit {result.returncode})")
    return "" if stream else result.stdout.strip()


def docker(*args, timeout=120, stream=False):
    """Execute a reviewed Docker command."""
    return safe_run(["docker", *args], timeout=timeout, stream=stream)


def local_engine():
    """Refuse a remote Docker endpoint and root execution."""
    if os.getuid() == 0:
        raise RuntimeError("Run as your normal local user, not root")
    host = os.environ.get("DOCKER_HOST")
    endpoint = docker("context", "inspect", "--format", "{{.Endpoints.docker.Host}}")
    if host and not host.startswith("unix://"):
        raise RuntimeError("Unexpected remote Docker host override")
    if not endpoint.startswith("unix://"):
        raise RuntimeError("Expected the local Docker Unix-socket engine")
    if docker("info", "--format", "{{.OSType}}") != "linux":
        raise RuntimeError("Expected a Linux container engine")


def secure_path(path, *, directory=False):
    """Private configuration must belong to this user and not be a symlink."""
    if path.is_symlink():
        raise RuntimeError(f"Unexpected symlink: {path.name}")
    metadata = path.stat()
    is_expected = stat.S_ISDIR(metadata.st_mode) if directory else stat.S_ISREG(metadata.st_mode)
    if not is_expected or metadata.st_uid != os.getuid() or metadata.st_mode & 0o077:
        raise RuntimeError(f"Private permissions/ownership invalid: {path.name}")


def read_private(name):
    """Read a verified owner-only configuration value."""
    path = PRIVATE / name
    secure_path(path)
    value = path.read_text(encoding="utf-8")
    if not value or any(c in value for c in ("\n", "\r", "\0")):
        raise RuntimeError(f"Invalid private material: {name}")
    return value


def write_private(name, value):
    """Create a new owner-only configuration file without overwriting."""
    path = PRIVATE / name
    with path.open("x", encoding="utf-8") as handle:
        handle.write(value)
    secure_path(path)


def password_prompt(label):
    """Read and confirm a private passphrase without echoing it."""
    if not sys.stdin.isatty():
        raise RuntimeError("A local interactive terminal is required for private passphrase entry")
    first = getpass.getpass(label + " (new private passphrase, at least 16 characters): ")
    second = getpass.getpass("Confirm: ")
    if first != second or len(first) < 16 or not first.strip() or any(
            c in first for c in ("\n", "\r", "\0")):
        raise RuntimeError("Passphrase confirmation or length failed; no password recorded")
    return first


def volume_exists():
    """Verify the isolated volume identity if it exists."""
    names = docker("volume", "ls", "--filter", "name=" + VOLUME,
                   "--format", "{{.Name}}").splitlines()
    if VOLUME not in names:
        return False
    metadata = json.loads(docker("volume", "inspect", VOLUME))[0]
    labels = metadata.get("Labels") or {}
    if labels.get("com.docker.compose.project") != PROJECT or labels.get(
            "com.docker.compose.volume") != "db-data":
        raise RuntimeError("Database volume does not belong to the isolated Compose project")
    if metadata.get("Driver") != "local" or metadata.get("Options"):
        raise RuntimeError("Database volume uses unexpected storage options")
    return True


def certificate_pair():
    """Create or validate the dedicated TLS certificate and key."""
    cert = PRIVATE / "server.crt"
    key = PRIVATE / "server.key"
    if cert.exists() != key.exists() or cert.is_symlink() or key.is_symlink():
        raise RuntimeError("Incomplete or unexpected scanner certificate pair; reconcile locally")
    if not cert.exists():
        config = """[req]
prompt = no
distinguished_name = dn
x509_extensions = server
[dn]
CN = scanner-tls
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:scanner-tls,IP:127.0.0.1
"""
        safe_run(["openssl", "req", "-x509", "-newkey", "rsa:3072", "-nodes", "-sha256",
                  "-days", "365", "-config", "/dev/stdin", "-keyout", str(key),
                  "-out", str(cert)], input_text=config)
    secure_path(cert)
    secure_path(key)
    safe_run(["openssl", "x509", "-in", str(cert), "-noout", "-checkend", "86400"])
    certificate_info = safe_run(["openssl", "x509", "-in", str(cert), "-noout", "-text"])
    if "DNS:scanner-tls" not in certificate_info or "IP Address:127.0.0.1" not in certificate_info:
        raise RuntimeError("Container scanner certificate identity does not match")
    cert_modulus = safe_run(["openssl", "x509", "-in", str(cert), "-noout", "-modulus"])
    key_modulus = safe_run(["openssl", "rsa", "-in", str(key), "-noout", "-modulus"])
    if cert_modulus != key_modulus:
        raise RuntimeError("Container scanner certificate and key are inconsistent")


def lock_images():
    """Resolve approved base tags to immutable image digests."""
    if LOCK.exists():
        image_lock()
        print("PASS: retained existing immutable base-image references", flush=True)
        return
    references = {}
    for variable, tag in IMAGE_TAGS.items():
        print(f"RUN: resolve {tag}", flush=True)
        docker("pull", tag, timeout=1800, stream=True)
        raw = docker("image", "inspect", tag, "--format", "{{json .RepoDigests}}")
        digests = json.loads(raw)
        if not digests or not re.fullmatch(r"[^\s@]+@sha256:[0-9a-f]{64}", digests[0]):
            raise RuntimeError(f"No immutable digest returned for {tag}")
        references[variable] = digests[0]
    write_private("images.env", "".join(f"{key}={value}\n" for key, value in references.items()))
    image_lock()
    print("PASS: immutable base-image references recorded", flush=True)


def image_lock():
    """Read and validate the complete approved image lock."""
    secure_path(LOCK)
    values = {}
    for line in LOCK.read_text(encoding="utf-8").splitlines():
        key, separator, value = line.partition("=")
        if not separator or key in values or key not in IMAGE_TAGS or not re.fullmatch(
                r"[^\s@]+@sha256:[0-9a-f]{64}", value):
            raise RuntimeError("Invalid immutable image reference file")
        tag_repository = IMAGE_TAGS[key].rsplit(":", 1)[0]
        digest_repository = value.split("@", 1)[0]
        if digest_repository not in (tag_repository, "docker.io/" + tag_repository,
                                     "docker.io/library/" + tag_repository,
                                     "library/" + tag_repository):
            raise RuntimeError("Image reference does not match its approved repository")
        values[key] = value
    if set(values) != set(IMAGE_TAGS):
        raise RuntimeError("Incomplete immutable image references")
    return values


def recovery_setting():
    """Read the explicit private local Mailpit recovery preference; default disabled."""
    path = PRIVATE / "recovery_enabled"
    if path.is_symlink():
        raise RuntimeError("Unexpected recovery preference symlink")
    if not path.exists():
        return "false"
    value = read_private("recovery_enabled")
    if value not in ("true", "false"):
        raise RuntimeError("Invalid local recovery preference")
    return value


def compose_env():
    """Construct a clean environment for the isolated Compose project."""
    secure_path(PRIVATE, directory=True)
    image_lock()
    env = clean_env()
    env.update({"EPMS_CONTAINER_DIR": str(PRIVATE),
                "EPMS_CONTAINER_UID": str(os.getuid()),
                "EPMS_CONTAINER_GID": str(os.getgid()),
                "EPMS_CONTAINER_RECOVERY_ENABLED": recovery_setting()})
    return env


def compose_command(*args):
    """Build the fixed Compose argument prefix for this project."""
    return ["docker", "compose", "--project-name", PROJECT, "--env-file", str(LOCK),
            "--file", str(ROOT / "compose.yaml"), "--parallel", "1", *args]


def compose(*args, timeout=120, stream=False):
    """Execute an operation against the isolated Compose project."""
    return safe_run(compose_command(*args), env=compose_env(), timeout=timeout, stream=stream)


def prepare():
    """Prepare private configuration and validate the Compose plan."""
    local_engine()
    if PRIVATE.is_symlink():
        raise RuntimeError("Unexpected private configuration symlink")
    PRIVATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    secure_path(PRIVATE, directory=True)
    if volume_exists() and any(not (PRIVATE / name).is_file() for name in SECRET_FILES):
        raise RuntimeError("Existing DB volume has missing private material; do not regenerate")
    for name in SECRET_FILES:
        path = PRIVATE / name
        if path.exists():
            read_private(name)
            continue
        value = (password_prompt("Container PostgreSQL administrator password")
                 if name == "admin_password" else secrets.token_hex(32))
        write_private(name, value)
    if len({read_private(name) for name in SECRET_FILES}) != len(SECRET_FILES):
        raise RuntimeError("Container credentials and HMAC keys must be distinct")
    certificate_pair()
    lock_images()
    compose("config", "--quiet")
    print("PASS: private container configuration and Compose plan verified", flush=True)


def db_container(*, running=True):
    """Check the exact named Compose DB and volume before any SQL connection."""
    ids = compose("ps", "-a", "-q", "db").splitlines()
    if len(ids) != 1:
        raise RuntimeError("Expected exactly one isolated Compose database container")
    metadata = json.loads(docker("inspect", ids[0]))[0]
    labels = metadata["Config"].get("Labels") or {}
    ports = metadata["HostConfig"].get("PortBindings") or {}
    mounts = [m for m in metadata.get("Mounts", []) if m.get("Type") == "volume"]
    expected_port = [{"HostIp": "127.0.0.1", "HostPort": PORT}]
    volume_ok = len(mounts) == 1 and mounts[0].get("Name") == VOLUME \
        and mounts[0].get("Destination") == "/var/lib/postgresql" and mounts[0].get("RW")
    identity_ok = (labels.get("com.docker.compose.project") == PROJECT
                   and labels.get("com.docker.compose.service") == "db")
    mounts_ok = not any(
        mount.get("Type") == "bind" and mount.get("Destination") != "/run/secrets/admin_password"
        for mount in metadata.get("Mounts", []))
    running_ok = not running or metadata["State"].get("Running")
    if not all((identity_ok, ports == {"5432/tcp": expected_port}, volume_ok,
                mounts_ok, running_ok)) or not volume_exists():
        raise RuntimeError("Isolated database identity, storage or loopback port mismatch")
    return ids[0]


def db_start():
    """Start only the isolated database and verify its identity."""
    volume_exists()
    ids = compose("ps", "-a", "-q", "db").splitlines()
    if ids:
        db_container(running=False)
    compose("up", "-d", "--no-build", "--wait", "--wait-timeout", "300", "db",
            timeout=360, stream=True)
    db_container()


def pg_env(role):
    """Supply only the selected database role credential."""
    env = clean_env()
    # Only the explicitly selected role's secret is supplied to its psql process.
    env["PGPASSWORD"] = read_private("admin_password" if role == ADMIN else ROLE_FILES[role])
    return env


def pg_args(executable, role):
    """Construct fixed arguments for the isolated PostgreSQL endpoint."""
    return [executable, "-h", "127.0.0.1", "-p", PORT, "-U", role, "-d", "epms"]


def sql(statement, role=ADMIN, *, script=False):
    """Execute SQL only against the verified isolated database."""
    db_container()
    args = pg_args("psql", role) + ["-X", "-w", "-v", "ON_ERROR_STOP=1", "-Atq"]
    if script:
        return safe_run(args + ["-f", "-"], env=pg_env(role), input_text=statement)
    return safe_run(args + ["-c", statement], env=pg_env(role))


def verify_identity(role=ADMIN):
    """Confirm the role, database and PostgreSQL version."""
    if sql("SELECT current_user || '|' || current_database()", role) != role + "|epms":
        raise RuntimeError("Unexpected database connection identity")
    if sql("SHOW server_version_num", role) != "180006":
        raise RuntimeError("Expected PostgreSQL server version 18.6")


def sql_literal(value):
    """Quote a SQL string literal with standard-conforming strings enabled."""
    if any(c in value for c in ("\n", "\r", "\0")):
        raise RuntimeError("Invalid SQL password input")
    return "'" + value.replace("'", "''") + "'"


def provision_roles():
    """Provision restricted roles only in an empty isolated database."""
    verify_identity()
    # Query names with fixed SQL, then compare against the approved role inventory.
    existing_roles = set(sql("SELECT rolname FROM pg_roles").splitlines())
    count = len(existing_roles.intersection(ROLES))
    if count == len(ROLES):
        for role in ROLE_FILES:
            verify_identity(role)
        print("PASS: existing isolated roles retained; runtime credentials verified", flush=True)
        return
    if count != 0 or sql("SELECT count(*) FROM pg_tables WHERE schemaname='public'") != "0":
        raise RuntimeError("Partial provisioning or nonempty schema; no automatic role changes")
    # Never persist or export the bootstrap password. The existing CLI will prompt
    # for this same value when the operator explicitly bootstraps the database.
    bootstrap_password = password_prompt("Container bootstrap database role password")
    if bootstrap_password in {read_private(name) for name in SECRET_FILES}:
        raise RuntimeError("Bootstrap password must be independent of all other credentials")
    statements = [
        "SET log_statement = 'none';",
        "SET log_min_error_statement = 'panic';",
        "SET standard_conforming_strings = on;",
        "BEGIN;",
    ]
    for role in ROLES:
        login = "NOLOGIN" if role in OWNERS else "LOGIN"
        statement = (f"CREATE ROLE {role} {login} NOINHERIT NOSUPERUSER NOCREATEDB "
                     "NOCREATEROLE NOREPLICATION NOBYPASSRLS")
        if role not in OWNERS:
            value = (bootstrap_password if role == "epms_bootstrap_runtime"
                     else read_private(ROLE_FILES[role]))
            statement += " PASSWORD " + sql_literal(value)
        statements.append(statement + ";")
    statements.extend(("REVOKE CREATE ON SCHEMA public FROM PUBLIC;",
                       "GRANT USAGE ON SCHEMA public TO " + ", ".join(ROLES) + ";",
                       "GRANT CREATE ON SCHEMA public TO epms_migrator;", "COMMIT;"))
    try:
        sql("\n".join(statements), script=True)
    finally:
        # Do not retain or report SQL containing passwords.
        statements.clear()
        bootstrap_password = None
    for role in ROLE_FILES:
        verify_identity(role)
    print("PASS: isolated database roles provisioned with restricted attributes", flush=True)


def migrate_env():
    """Supply the isolated migrator credential to the migration operator."""
    env = clean_env()
    env.update({"EPMS_FLYWAY_URL": URL, "EPMS_FLYWAY_USERNAME": "epms_migrator",
                "EPMS_FLYWAY_PASSWORD": read_private("migrator_password")})
    return env


def migration(*args, interactive=False):
    """Run the existing migration utility against the isolated target."""
    db_container()
    verify_identity("epms_migrator")
    return safe_run([sys.executable, "tools/database/migrate.py", *args],
                    env=migrate_env(), timeout=None if interactive else 2400, stream=interactive)


def backup():
    """Create and verify the isolated pre-migration recovery archive."""
    db_container()
    verify_identity()
    downloads = Path.home() / "Downloads"
    downloads.mkdir(mode=0o700, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    path = downloads / f"epms_container_pre_migration_{stamp}.dump"
    if path.exists():
        raise RuntimeError("Recovery archive already exists")
    safe_run(pg_args("pg_dump", ADMIN) + ["-w", "-Fc", "-f", str(path)],
             env=pg_env(ADMIN), timeout=600)
    secure_path(path)
    listing = safe_run(["pg_restore", "--list", str(path)])
    if not listing or path.stat().st_size == 0:
        raise RuntimeError("Isolated recovery archive is invalid")
    print("PASS: isolated pre-migration backup and archive inventory verified:", path, flush=True)


def require_schema():
    """Confirm all V193 migrations and the scanner role boundary."""
    verify_identity("epms_migrator")
    versions = sql("SELECT string_agg(version, ',' ORDER BY installed_rank) "
                   "FROM public.flyway_schema_history WHERE success AND version IS NOT NULL",
                   "epms_migrator")
    if versions != ",".join(str(n) for n in range(1, 194)):
        raise RuntimeError("Isolated database does not contain exactly successful V1–V193")
    failures = sql("SELECT count(*) FROM public.flyway_schema_history WHERE NOT success",
                   "epms_migrator")
    if failures != "0":
        raise RuntimeError("Failed migrations remain in the isolated database")
    scanner_ok = sql(
        "SELECT rolcanlogin AND NOT rolinherit AND NOT (rolsuper OR rolcreatedb OR "
        "rolcreaterole OR rolreplication OR rolbypassrls) AND "
        "NOT has_schema_privilege(rolname,'public','CREATE') AND "
        "NOT has_table_privilege(rolname,'public.flyway_schema_history',"
        "'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') "
        "FROM pg_roles WHERE rolname='epms_attachment_scanner'",
        "epms_migrator")
    if scanner_ok != "t":
        raise RuntimeError("Unexpected isolated scanner role privileges")
    for role in (*OWNERS, "epms_migrator"):
        if sql("SELECT pg_has_role('epms_attachment_scanner'," + sql_literal(role)
               + ",'MEMBER')", "epms_migrator") != "f":
            raise RuntimeError("Unexpected privileged scanner role membership")
    print("PASS: isolated database schema V193; 193 successful migrations", flush=True)


def runtime_access_state():
    """Inspect only the foundational reads required by the existing JPA login path."""
    return json.loads(sql("""
        SELECT jsonb_build_object(
          'restricted', EXISTS (
            SELECT 1 FROM pg_roles r WHERE r.rolname='epms_app' AND r.rolcanlogin
              AND NOT r.rolinherit AND NOT r.rolsuper AND NOT r.rolcreatedb
              AND NOT r.rolcreaterole AND NOT r.rolreplication AND NOT r.rolbypassrls
              AND NOT EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.member=r.oid))
            AND NOT has_schema_privilege('epms_app','public','CREATE'),
          'users_select', has_table_privilege('epms_app','public.users','SELECT'),
          'organizations_select', has_table_privilege('epms_app','public.organizations','SELECT'),
          'account_types_select', has_table_privilege('epms_app','public.account_types','SELECT'),
          'departments_select', has_table_privilege('epms_app','public.departments','SELECT'),
          'initial_access_boundary', EXISTS (
            SELECT 1 FROM pg_proc p WHERE p.oid=to_regprocedure(
              'public.epms_employee_initial_access_restricted(uuid)')
              AND p.prosecdef AND pg_get_userbyid(p.proowner)='epms_rbac_function_owner'
              AND p.proconfig @> ARRAY['search_path=pg_catalog'])
            AND has_function_privilege('epms_app',
              'public.epms_employee_initial_access_restricted(uuid)','EXECUTE')
            AND NOT has_function_privilege('epms_app',
              'public.epms_project_recipient_eligible(uuid,uuid)','EXECUTE'),
          'unapproved_access', EXISTS (
            SELECT 1 FROM (VALUES ('public.users'),('public.organizations'),
                                ('public.account_types'),('public.departments')) t(name)
            CROSS JOIN (VALUES ('INSERT'),('UPDATE'),('DELETE'),('TRUNCATE'),
                ('REFERENCES'),('TRIGGER'),('SELECT WITH GRANT OPTION')) p(privilege)
            WHERE has_table_privilege('epms_app',t.name,p.privilege))
            OR EXISTS (
            SELECT 1 FROM (VALUES ('public.users'),('public.organizations'),
                                ('public.account_types'),('public.departments')) t(name)
            CROSS JOIN (VALUES ('INSERT'),('UPDATE'),('REFERENCES')) p(privilege)
            WHERE has_any_column_privilege('epms_app',t.name,p.privilege)))
        """))


def require_restricted_runtime(state):
    """Do not grant anything to an unexpectedly privileged application identity."""
    if not state["restricted"] or state["unapproved_access"]:
        raise RuntimeError("Unexpected foundational runtime role privileges; no automatic changes")


def verify_runtime_reads():
    """Verify exact application identity and permission for four foundational JPA projections."""
    state = runtime_access_state()
    require_restricted_runtime(state)
    if not all(state[key] for key in ("users_select", "organizations_select",
                                     "account_types_select", "departments_select")):
        raise RuntimeError("Initial application reads missing; verify the V193 migration")
    if not state["initial_access_boundary"]:
        raise RuntimeError("Protected initial-access function boundary differs from V193")
    verify_identity("epms_app")
    # LIMIT 0 proves access to all mapped columns without returning business records.
    sql("SELECT * FROM public.users LIMIT 0; SELECT * FROM public.organizations LIMIT 0; "
        "SELECT * FROM public.account_types LIMIT 0; SELECT * FROM public.departments LIMIT 0;",
        "epms_app")
    print("PASS: restricted foundational reads and initial-access owner verified; no direct writes",
          flush=True)


def initialize_runtime_access():
    """Verify the migration-managed foundational reads and access check boundary."""
    local_engine()
    db_container()
    require_schema()
    verify_runtime_reads()


def set_recovery(enabled):
    """Persist an explicit local-only preference and reconcile only the backend service."""
    local_engine()
    db_container()
    require_schema()
    verify_runtime_reads()
    old = recovery_setting()
    value = "true" if enabled else "false"
    name = "recovery_enabled"
    path = PRIVATE / name
    if value != old:
        if path.exists():
            # The existing owner-only file was checked by recovery_setting.
            path.write_text(value, encoding="utf-8")
            secure_path(path)
        else:
            write_private(name, value)
    try:
        compose("up", "-d", "--no-deps", "--no-build", "--wait", "--wait-timeout", "300",
                "backend", timeout=360, stream=True)
    except (RuntimeError, OSError, subprocess.SubprocessError):
        if value != old:
            path.write_text(old, encoding="utf-8")
            secure_path(path)
            print("Recovery configuration rolled back; restoring previous backend", flush=True)
            compose("up", "-d", "--no-deps", "--no-build", "--wait", "--wait-timeout", "300",
                    "backend", timeout=360, stream=True)
        raise
    print("PASS: local Mailpit password recovery " + ("enabled" if enabled else "disabled"),
          flush=True)


def initialize_db():
    """Provision and migrate only the isolated database."""
    local_engine()
    compose("config", "--quiet")
    # Never migrate while this project's application runtime is running.
    if compose("ps", "-q", "backend"):
        raise RuntimeError("Stop the isolated application before database initialization")
    db_start()
    provision_roles()
    output = migration("--dry-run")
    # Existing utility writes its own controlled detailed report to Downloads.
    pending = re.search(r"^Pending versions:\s*(\[[0-9, ]*\])\s*$", output, re.M)
    if not pending or "Role and schema boundary audit PASS" not in output:
        raise RuntimeError("Migration inventory or role audit was not confirmed")
    versions = json.loads(pending.group(1))
    if versions:
        if any(not 1 <= n <= 193 for n in versions):
            raise RuntimeError("Unapproved migration version in the isolated database")
        print(f"PASS: {len(versions)} reviewed migration(s) pending on port {PORT}", flush=True)
        backup()
        print("Migration utility will request ELEVATE epms and the container admin password.",
              flush=True)
        migration("--apply", "--backup-confirmed", "--allow-elevation", "--admin-user", ADMIN,
                  interactive=True)
    else:
        print("PASS: no migrations pending; no new backup or apply operation required", flush=True)
        migration("--validate")
        migration("--audit")
    output = migration("--dry-run")
    if ("Schema version: 193" not in output or "Pending versions: []" not in output
            or "Required temporary owner roles: []" not in output
            or "Role and schema boundary audit PASS" not in output):
        raise RuntimeError("Isolated database migration/audit gate did not pass")
    initialize_runtime_access()
    print("PASS: isolated Flyway inventory, role audit and zero pending migrations", flush=True)


def build():
    """Build the three custom images from the reviewed source."""
    local_engine()
    compose("config", "--quiet")
    compose("build", "backend", "frontend", "scanner-tls", timeout=3600, stream=True)
    print("PASS: backend, frontend and TLS scanner images built", flush=True)


def start_stack():
    """Start the isolated application after its schema verification."""
    local_engine()
    db_start()
    require_schema()
    verify_runtime_reads()
    compose("up", "-d", "--no-build", "--wait", "--wait-timeout", "900",
            timeout=1000, stream=True)
    print("PASS: isolated Compose stack ready at http://localhost:8088", flush=True)


def organization_setup_status():
    """Read setup readiness without exposing user or credential data."""
    return sql("""
        SELECT CASE
          WHEN NOT EXISTS (SELECT 1 FROM public.organizations)
           AND NOT EXISTS (SELECT 1 FROM public.users)
           AND NOT EXISTS (SELECT 1 FROM public.departments)
           AND NOT EXISTS (SELECT 1 FROM public.project_organizational_sections)
           AND EXISTS (SELECT 1 FROM public.security_bootstrap_state
               WHERE singleton_id=1 AND completed_at IS NULL AND administrator_user_id IS NULL)
          THEN 'EMPTY'
          WHEN (SELECT count(*) FROM public.organizations)=1
           AND EXISTS (SELECT 1 FROM public.organizations WHERE is_active)
           AND (SELECT count(*) FROM public.departments WHERE is_active AND NOT is_archived)=6
           AND (SELECT count(*) FROM public.project_organizational_sections)=2
          THEN 'READY'
          ELSE 'INVALID'
        END
        """)


def create_initial_organization(name):
    """Create exactly one initial organization with its existing seed triggers."""
    name = name.strip()
    if not 1 <= len(name) <= 200 or any(ord(char) < 32 or ord(char) == 127 for char in name):
        raise RuntimeError("Organization name must contain 1–200 characters without controls")
    verify_identity()
    # psql's quoted variable syntax escapes the operator-selected name as a literal.
    # The administrator is used only for this explicit initial setup transaction.
    statement = """
        BEGIN;
        SELECT pg_advisory_xact_lock(1832,12);
        LOCK TABLE public.organizations IN SHARE ROW EXCLUSIVE MODE;
        DO $setup$
        BEGIN
          IF EXISTS (SELECT 1 FROM public.organizations)
           OR EXISTS (SELECT 1 FROM public.users)
           OR EXISTS (SELECT 1 FROM public.departments)
           OR EXISTS (SELECT 1 FROM public.project_organizational_sections)
           OR NOT EXISTS (SELECT 1 FROM public.security_bootstrap_state
               WHERE singleton_id=1 AND completed_at IS NULL AND administrator_user_id IS NULL)
          THEN RAISE EXCEPTION 'Initial organization setup is unavailable'; END IF;
        END $setup$;
        INSERT INTO public.organizations(name) VALUES (:'organization_name');
        DO $setup$
        BEGIN
          IF (SELECT count(*) FROM public.organizations WHERE is_active)<>1
           OR (SELECT count(*) FROM public.departments WHERE is_active AND NOT is_archived)<>6
           OR (SELECT count(*) FROM public.project_organizational_sections)<>2
          THEN RAISE EXCEPTION 'Initial organization seed inventory incomplete'; END IF;
        END $setup$;
        COMMIT;
        """
    db_container()
    args = pg_args("psql", ADMIN) + [
        "-X", "-w", "-v", "ON_ERROR_STOP=1", "-Atq",
        "-v", "organization_name=" + name, "-f", "-"]
    safe_run(args, env=pg_env(ADMIN), input_text=statement)


def ensure_initial_organization():
    """Prompt only for a genuinely empty installation before the restricted CLI."""
    verify_identity()
    status = organization_setup_status()
    if status == "READY":
        print("PASS: existing active organization, six departments and two sections retained",
              flush=True)
        return
    if status != "EMPTY":
        raise RuntimeError("Unexpected organization setup state; no database writes permitted")
    print("Confirmed: the isolated database has no initial organization.", flush=True)
    if not sys.stdin.isatty():
        raise RuntimeError("An interactive terminal is required for initial organization setup")
    name = input("Initial organization name: ")
    create_initial_organization(name)
    if organization_setup_status() != "READY":
        raise RuntimeError("Initial organization setup verification failed")
    print("PASS: one active organization, six departments and two sections initialized",
          flush=True)


def bootstrap():
    """Invoke only the existing interactive bootstrap CLI in a separate container."""
    local_engine()
    db_container()
    require_schema()
    verify_runtime_reads()
    backend_id = compose("ps", "-q", "backend")
    if not backend_id or "\n" in backend_id:
        raise RuntimeError("Start the initialized isolated stack before bootstrap")
    meta = json.loads(docker("inspect", backend_id))[0]
    labels = meta["Config"].get("Labels") or {}
    if labels.get("com.docker.compose.project") != PROJECT or labels.get(
            "com.docker.compose.service") != "backend":
        raise RuntimeError("Unexpected backend container")
    network = PROJECT + "_data"
    net_labels = json.loads(docker("network", "inspect", network))[0].get("Labels") or {}
    if net_labels.get("com.docker.compose.project") != PROJECT or net_labels.get(
            "com.docker.compose.network") != "data":
        raise RuntimeError("Unexpected bootstrap network")
    ensure_initial_organization()
    print("The CLI will prompt for the isolated bootstrap DB password and initial administrator.",
          flush=True)
    docker("run", "--rm", "-it", "--network", network, "--user",
           f"{os.getuid()}:{os.getgid()}", "--read-only", "--tmpfs",
           "/tmp:mode=1777",  # nosec B108 - private in-container tmpfs, not a host path
           "--cap-drop", "ALL", "--security-opt", "no-new-privileges:true",
           "-e", "EPMS_BOOTSTRAP_JDBC_URL=jdbc:" + "postgresql://db:5432/epms",
           "-e", "EPMS_BOOTSTRAP_USERNAME=epms_bootstrap_runtime",
           "--entrypoint", "java", meta["Image"],
           "-Duser.home=/tmp",
           "-Dloader.main=com.jamesstevens.epms.security.bootstrap.InitialAdminBootstrapCli",
           "-cp", "/opt/epms/app.jar", "org.springframework.boot.loader.launch.PropertiesLauncher",
           timeout=900, stream=True)
    print("PASS: isolated bootstrap CLI returned success", flush=True)


def main():
    """Dispatch an explicitly selected container operation."""
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("prepare", "build", "initialize-db", "up",
                                             "status", "stop", "bootstrap",
                                             "initialize-runtime-access",
                                             "enable-recovery", "disable-recovery"))
    args = parser.parse_args()
    if Path.cwd().resolve() != ROOT:
        parser.error(f"Run from repository root: {ROOT}")
    try:
        match args.command:
            case "prepare":
                prepare()
            case "build":
                build()
            case "initialize-db":
                initialize_db()
            case "up":
                start_stack()
            case "status":
                compose("ps", "-a", stream=True)
            case "stop":
                compose("stop", timeout=180, stream=True)
            case "bootstrap":
                bootstrap()
            case "initialize-runtime-access":
                initialize_runtime_access()
            case "enable-recovery":
                set_recovery(True)
            case "disable-recovery":
                set_recovery(False)
        return 0
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError,
            KeyboardInterrupt) as exc:
        # Do not print exception representations from subprocesses with credential inputs.
        message = str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__
        print("FAIL: " + message, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
