"""Offline tests for the isolated Compose operator; no database or Docker writes."""
import os
from pathlib import Path
import unittest
from unittest.mock import Mock, patch
import json

import manage


class ContainerOperatorTests(unittest.TestCase):
    """Verify the operator boundaries without contacting Docker."""

    def test_shared_configuration_is_not_forwarded(self):
        """Reject inherited shared configuration."""
        with patch.dict(os.environ, {"EPMS_FLYWAY_PASSWORD": "fixture",
                                     "EPMS_DB_PASSWORD": "fixture",
                                     "PGPASSWORD": "fixture",
                                     "SPRING_DATASOURCE_URL": "fixture",
                                     "FLYWAY_URL": "fixture",
                                     "POSTGRES_PASSWORD": "fixture",
                                     "COMPOSE_PROJECT_NAME": "fixture",
                                     "JAVA_TOOL_OPTIONS": "fixture",
                                     "PATH": "/bin"}, clear=True):
            self.assertEqual(manage.clean_env(), {"PATH": "/bin"})

    def test_only_container_target_is_used(self):
        """Use only the isolated database and migration identity."""
        self.assertEqual(manage.PORT, "15432")
        self.assertEqual(manage.URL, "jdbc:" + "postgresql://127.0.0.1:15432/epms")
        with patch.object(manage, "read_private", return_value="fixture") as secret:
            env = manage.migrate_env()
        secret.assert_called_once_with("migrator_password")
        self.assertEqual(env["EPMS_FLYWAY_USERNAME"], "epms_migrator")
        self.assertNotIn("EPMS_DB_PASSWORD", env)

    def test_sql_literal_quotes_apostrophes_and_rejects_controls(self):
        """Quote SQL literals and reject invalid inputs."""
        self.assertEqual(manage.sql_literal("it'works"), "'it''works'")
        for value in ("bad\nvalue", "bad\rvalue", "bad\0value"):
            with self.assertRaises(RuntimeError):
                manage.sql_literal(value)

    @staticmethod
    def metadata():
        """Build a representative isolated database inspection fixture."""
        return {
            "Config": {"Labels": {"com.docker.compose.project": manage.PROJECT,
                                   "com.docker.compose.service": "db"}},
            "HostConfig": {"PortBindings": {"5432/tcp": [
                {"HostIp": "127.0.0.1", "HostPort": manage.PORT}]}},
            "State": {"Running": True},
            "Mounts": [{"Type": "volume", "Name": manage.VOLUME,
                        "Destination": "/var/lib/postgresql", "RW": True},
                       {"Type": "bind", "Destination": "/run/secrets/admin_password"}],
        }

    def check_metadata(self, metadata):
        """Verify a fixture without contacting Docker."""
        with patch.object(manage, "compose", return_value="fixture-container"), \
                patch.object(manage, "docker", return_value=json.dumps([metadata])), \
                patch.object(manage, "volume_exists", return_value=True):
            return manage.db_container()

    def test_expected_isolated_container_is_accepted(self):
        """Accept the approved container identity."""
        self.assertEqual(self.check_metadata(self.metadata()), "fixture-container")

    def test_wrong_port_project_or_storage_is_rejected(self):
        """Reject an alternate target or unsafe storage."""
        metadata = self.metadata()
        metadata["HostConfig"]["PortBindings"]["5432/tcp"][0]["HostPort"] = "5432"
        with self.assertRaises(RuntimeError):
            self.check_metadata(metadata)
        metadata = self.metadata()
        metadata["Config"]["Labels"]["com.docker.compose.project"] = "other"
        with self.assertRaises(RuntimeError):
            self.check_metadata(metadata)
        metadata = self.metadata()
        metadata["Mounts"][0]["Type"] = "bind"
        metadata["Mounts"][0]["Source"] = "/Volumes/DevDatabase/postgresql18"
        with self.assertRaises(RuntimeError):
            self.check_metadata(metadata)
        metadata = self.metadata()
        metadata["Mounts"].append({"Type": "bind", "Destination": "/unapproved"})
        with self.assertRaises(RuntimeError):
            self.check_metadata(metadata)

    def test_existing_roles_are_reused_without_writes(self):
        """Confirm existing roles are verified without provisioning."""
        role_names = "\n".join((*manage.ROLES, "unrelated"))
        with patch.object(manage, "verify_identity") as verify, \
                patch.object(manage, "sql", return_value=role_names) as query, \
                patch.object(manage, "password_prompt") as prompt:
            manage.provision_roles()
        query.assert_called_once_with("SELECT rolname FROM pg_roles")
        self.assertEqual(verify.call_count, 1 + len(manage.ROLE_FILES))
        prompt.assert_not_called()

    def test_partial_roles_are_rejected_without_writes(self):
        """Refuse partial role inventory before prompting or writing."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "sql", return_value="epms_app") as query, \
                patch.object(manage, "password_prompt") as prompt:
            with self.assertRaisesRegex(RuntimeError, "Partial provisioning"):
                manage.provision_roles()
        query.assert_called_once_with("SELECT rolname FROM pg_roles")
        prompt.assert_not_called()

    def test_image_lock_rejects_mutable_wrong_and_incomplete_references(self):
        """Reject invalid image lock entries."""
        valid = {key: tag.rsplit(":", 1)[0] + "@sha256:" + "a" * 64
                 for key, tag in manage.IMAGE_TAGS.items()}
        lock = Mock(spec=Path)
        lock.read_text.return_value = "".join(f"{key}={value}\n" for key, value in valid.items())
        with patch.object(manage, "LOCK", lock), patch.object(manage, "secure_path"):
            self.assertEqual(manage.image_lock(), valid)
            for wrong in ("node:latest", "unrelated@sha256:" + "a" * 64):
                changed = dict(valid)
                changed["EPMS_CONTAINER_NODE_IMAGE"] = wrong
                lock.read_text.return_value = "".join(
                f"{key}={value}\n" for key, value in changed.items())
                with self.assertRaises(RuntimeError):
                    manage.image_lock()
            lock.read_text.return_value = ""
            with self.assertRaises(RuntimeError):
                manage.image_lock()


    def test_existing_organization_is_retained(self):
        """An existing valid installation never creates or updates its organization."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "organization_setup_status", return_value="READY"), \
                patch.object(manage, "create_initial_organization") as create, \
                patch("builtins.input") as prompt:
            manage.ensure_initial_organization()
        create.assert_not_called()
        prompt.assert_not_called()

    def test_empty_setup_creates_then_verifies_organization(self):
        """An empty installation invokes the explicit one-time seed operation."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "organization_setup_status", side_effect=["EMPTY", "READY"]), \
                patch.object(manage.sys.stdin, "isatty", return_value=True), \
                patch("builtins.input", return_value="Docker Acceptance Organization"), \
                patch.object(manage, "create_initial_organization") as create:
            manage.ensure_initial_organization()
        create.assert_called_once_with("Docker Acceptance Organization")

    def test_invalid_setup_does_not_write(self):
        """Do not attempt to repair an inconsistent existing installation."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "organization_setup_status", return_value="INVALID"), \
                patch.object(manage, "create_initial_organization") as create:
            with self.assertRaisesRegex(RuntimeError, "Unexpected organization"):
                manage.ensure_initial_organization()
        create.assert_not_called()

    def test_organization_name_is_bound_as_psql_variable(self):
        """Names are data, not SQL; the isolated administrator executes one transaction."""
        name = "O'Connor Development"
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "db_container"), \
                patch.object(manage, "pg_env", return_value={}), \
                patch.object(manage, "safe_run") as run:
            manage.create_initial_organization(name)
        args, kwargs = run.call_args
        self.assertIn("15432", args[0])
        self.assertIn(manage.ADMIN, args[0])
        self.assertIn("organization_name=" + name, args[0])
        statement = kwargs["input_text"]
        self.assertIn("VALUES (:'organization_name')", statement)
        self.assertIn("BEGIN;", statement)
        self.assertIn("COMMIT;", statement)
        self.assertNotIn(name, statement)

    def test_invalid_organization_names_are_rejected_before_sql(self):
        """Reject empty, oversized or control-containing names before connecting."""
        with patch.object(manage, "verify_identity") as verify:
            for value in ("", "   ", "x" * 201, "bad\nname", "bad\0name"):
                with self.assertRaises(RuntimeError):
                    manage.create_initial_organization(value)
        verify.assert_not_called()

    def test_empty_setup_requires_interactive_terminal(self):
        """No automatic organization creation during unattended startup."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "organization_setup_status", return_value="EMPTY"), \
                patch.object(manage.sys.stdin, "isatty", return_value=False), \
                patch.object(manage, "create_initial_organization") as create:
            with self.assertRaisesRegex(RuntimeError, "interactive terminal"):
                manage.ensure_initial_organization()
        create.assert_not_called()

    def test_setup_requires_successful_seed_verification(self):
        """Stop before bootstrap if the resulting seed inventory is incomplete."""
        with patch.object(manage, "verify_identity"), \
                patch.object(manage, "organization_setup_status",
                             side_effect=["EMPTY", "INVALID"]), \
                patch.object(manage.sys.stdin, "isatty", return_value=True), \
                patch("builtins.input", return_value="Example Organization"), \
                patch.object(manage, "create_initial_organization"):
            with self.assertRaisesRegex(RuntimeError, "setup verification failed"):
                manage.ensure_initial_organization()


class RuntimeAccessAndRecoveryTests(unittest.TestCase):
    """Verify restricted database reads and opt-in local recovery."""

    @staticmethod
    def runtime_state(*, readable=True, restricted=True, unapproved=False):
        """Build a representative foundational application ACL state."""
        return {"restricted": restricted, "users_select": readable,
                "organizations_select": readable, "account_types_select": readable,
                "departments_select": readable, "initial_access_boundary": True,
                "unapproved_access": unapproved}

    def test_runtime_access_missing_permissions_does_not_grant(self):
        """Require migration-managed reads; never silently mutate database permissions."""
        with patch.object(manage, "local_engine"), patch.object(manage, "db_container"), \
                patch.object(manage, "require_schema"), \
                patch.object(manage, "runtime_access_state",
                             return_value=self.runtime_state(readable=False)), \
                patch.object(manage, "sql") as query:
            with self.assertRaisesRegex(RuntimeError, "Initial application reads missing"):
                manage.initialize_runtime_access()
        query.assert_not_called()

    def test_runtime_access_retains_valid_existing_grants(self):
        """Verify existing V193 access without issuing a grant."""
        with patch.object(manage, "local_engine"), patch.object(manage, "db_container"), \
                patch.object(manage, "require_schema"), \
                patch.object(manage, "verify_runtime_reads") as verify:
            manage.initialize_runtime_access()
        verify.assert_called_once()

    def test_runtime_access_denies_unexpected_role_or_write_grants(self):
        """Fail closed on inherited privileges or unexpected direct mutation authority."""
        for state in (self.runtime_state(restricted=False), self.runtime_state(unapproved=True)):
            with patch.object(manage, "runtime_access_state", return_value=state), \
                    patch.object(manage, "sql") as query:
                with self.assertRaisesRegex(RuntimeError, "Unexpected foundational"):
                    manage.verify_runtime_reads()
                query.assert_not_called()

    def test_runtime_verification_rejects_unreviewed_function_boundary(self):
        """Do not start with the incorrect function owner or an exposed internal helper."""
        state = self.runtime_state()
        state["initial_access_boundary"] = False
        with patch.object(manage, "runtime_access_state", return_value=state), \
                patch.object(manage, "sql") as query:
            with self.assertRaisesRegex(RuntimeError, "Protected initial-access"):
                manage.verify_runtime_reads()
        query.assert_not_called()

    def test_runtime_verification_executes_as_application_role(self):
        """Use actual epms_app rather than migrator or administrator for read probes."""
        with patch.object(manage, "runtime_access_state", return_value=self.runtime_state()), \
                patch.object(manage, "verify_identity") as identity, \
                patch.object(manage, "sql") as query:
            manage.verify_runtime_reads()
        identity.assert_called_once_with("epms_app")
        query.assert_called_once_with(
            "SELECT * FROM public.users LIMIT 0; SELECT * FROM public.organizations LIMIT 0; "
            "SELECT * FROM public.account_types LIMIT 0; SELECT * FROM public.departments LIMIT 0;",
            "epms_app")

    def test_runtime_verification_rejects_missing_foundation(self):
        """Startup verification cannot silently grant missing permissions."""
        with patch.object(manage, "runtime_access_state",
                          return_value=self.runtime_state(readable=False)), \
                patch.object(manage, "sql") as query:
            with self.assertRaisesRegex(RuntimeError, "Initial application reads missing"):
                manage.verify_runtime_reads()
        query.assert_not_called()

    def test_recovery_default_and_explicit_preference(self):
        """Read an explicit local option; default off and reject invalid values."""
        path = Mock(spec=Path)
        path.is_symlink.return_value = False
        path.exists.return_value = False
        manager = Mock(spec=Path)
        manager.__truediv__ = Mock(return_value=path)
        with patch.object(manage, "PRIVATE", manager), \
                patch.object(manage, "read_private", return_value="true") as read:
            self.assertEqual(manage.recovery_setting(), "false")
            read.assert_not_called()
            path.exists.return_value = True
            self.assertEqual(manage.recovery_setting(), "true")
            read.return_value = "unexpected"
            with self.assertRaisesRegex(RuntimeError, "Invalid local recovery"):
                manage.recovery_setting()

    def test_enable_recovery_reconciles_only_backend(self):
        """Persist explicit opt-in and leave other containers and volumes intact."""
        path = Mock(spec=Path)
        path.exists.return_value = False
        manager = Mock(spec=Path)
        manager.__truediv__ = Mock(return_value=path)
        with patch.object(manage, "PRIVATE", manager), \
                patch.object(manage, "local_engine"), patch.object(manage, "db_container"), \
                patch.object(manage, "require_schema"), \
                patch.object(manage, "verify_runtime_reads"), \
                patch.object(manage, "recovery_setting", return_value="false"), \
                patch.object(manage, "write_private") as write, \
                patch.object(manage, "compose") as command:
            manage.set_recovery(True)
        write.assert_called_once_with("recovery_enabled", "true")
        command.assert_called_once_with(
            "up", "-d", "--no-deps", "--no-build", "--wait", "--wait-timeout", "300",
            "backend", timeout=360, stream=True)

    def test_recovery_failure_restores_previous_value(self):
        """Restore the prior setting if the backend cannot start after a change."""
        path = Mock(spec=Path)
        path.exists.return_value = True
        manager = Mock(spec=Path)
        manager.__truediv__ = Mock(return_value=path)
        with patch.object(manage, "PRIVATE", manager), \
                patch.object(manage, "local_engine"), patch.object(manage, "db_container"), \
                patch.object(manage, "require_schema"), \
                patch.object(manage, "verify_runtime_reads"), \
                patch.object(manage, "recovery_setting", return_value="false"), \
                patch.object(manage, "secure_path"), \
                patch.object(manage, "compose",
                             side_effect=[RuntimeError("fixture"), ""]) as command:
            with self.assertRaisesRegex(RuntimeError, "fixture"):
                manage.set_recovery(True)
        self.assertEqual(path.write_text.call_count, 2)
        path.write_text.assert_called_with("false", encoding="utf-8")
        self.assertEqual(command.call_count, 2)


if __name__ == "__main__":
    unittest.main()
