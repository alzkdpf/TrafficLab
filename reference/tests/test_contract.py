import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from trafficlab.config import LabError, load, plan, validate
from trafficlab.launcher import launch, proxy_url, public_ca
from trafficlab.__main__ import register

ROOT = Path(__file__).resolve().parents[2]


def config(root):
    return {
        "schemaVersion": 1, "id": "test-project", "name": "테스트", "projectRoot": str(root),
        "commands": [{"id": "test", "name": "Test", "mode": "argv",
                      "argv": [sys.executable, "-c", "print('ok')"],
                      "runtime": {"kind": "python", "executable": sys.executable},
                      "certificatePolicy": "strict", "timeoutSeconds": 10}]
    }


class ContractTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="TrafficLab 한글 ")
        self.root = Path(self.tmp.name)
        self.path = self.root / "project.json"
        self.data = config(self.root)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self):
        self.path.write_text(json.dumps(self.data))
        return self.path

    def test_unknown_fields_and_duplicate_command_ids_fail(self):
        for mutate in (lambda d: d.update(typo=True),
                       lambda d: d["commands"].append(copy.deepcopy(d["commands"][0]))):
            d = copy.deepcopy(self.data); mutate(d)
            with self.assertRaises(LabError): validate(d)

    def test_reserved_env_case_variants_fail(self):
        for key in ("HTTP_PROXY", "http_proxy", "Node_Extra_CA_Certs", "NODE_OPTIONS"):
            self.data["commands"][0]["environment"] = {key: "override"}
            with self.assertRaises(LabError) as error: validate(self.data)
            self.assertEqual(error.exception.code, "ENV_RESERVED")

    def test_invalid_type_enum_and_version_fail(self):
        for field, value in (("timeoutSeconds", True), ("mode", "sh"), ("certificatePolicy", "off")):
            d = copy.deepcopy(self.data); d["commands"][0][field] = value
            with self.assertRaises(LabError): validate(d)
        for version in (2, True):
            d = copy.deepcopy(self.data); d["schemaVersion"] = version
            with self.assertRaises(LabError): validate(d)

    def test_argv_is_literal_and_unicode_paths_work(self):
        self.data["commands"][0]["argv"] += ["$(touch SHOULD_NOT_EXIST)", "a b", "'quoted'"]
        p = plan(self.write())
        self.assertEqual(p.argv[-3:], self.data["commands"][0]["argv"][-3:])
        self.assertEqual(p.cwd, self.root.resolve())
        self.assertFalse((self.root / "SHOULD_NOT_EXIST").exists())

    def test_directory_escape_and_symlink_escape_fail(self):
        self.data["commands"][0]["workingDirectory"] = ".."
        with self.assertRaises(LabError): plan(self.write())
        (self.root / "outside").symlink_to(self.root.parent)
        self.data["commands"][0]["workingDirectory"] = "outside"
        with self.assertRaises(LabError): plan(self.write())

    def test_shell_mode_preserves_multiline_script(self):
        c = self.data["commands"][0]
        del c["argv"]
        c.update(mode="shell", shell="/bin/zsh", script="printf '%s\\n' 'a b' | tr a A\nprintf done")
        p = plan(self.write())
        self.assertEqual(p.argv, ["/bin/zsh", "-f", "-c", c["script"]])

    def test_missing_ca_never_launches_user_command(self):
        p = plan(self.write())
        with patch("trafficlab.launcher.subprocess.Popen") as started:
            with self.assertRaises(LabError) as error:
                launch(p, self.root / "missing.pem", "http://127.0.0.1:8899", base={})
        self.assertEqual(error.exception.code, "CA_INVALID")
        started.assert_not_called()

    def test_custom_runtime_is_not_misreported_as_verified(self):
        self.data["commands"][0]["runtime"]["kind"] = "custom"
        p = plan(self.write())
        with self.assertRaises(LabError) as error:
            launch(p, self.root / "missing.pem", "http://127.0.0.1:8899", base={})
        self.assertEqual(error.exception.code, "RUNTIME_UNSUPPORTED")

    def test_proxy_is_loopback_only(self):
        for value in ("http://example.com:8080", "https://127.0.0.1:8080", "http://a:b@127.0.0.1:8080", "http://127.0.0.1", "http://127.0.0.1:8080/path"):
            with self.assertRaises(LabError): proxy_url(value)
        self.assertEqual(proxy_url("http://127.0.0.1:8899"), "http://127.0.0.1:8899")

    def test_private_key_is_never_accepted_as_public_ca(self):
        key = self.root / "key.pem"; key.write_text("-----BEGIN PRIVATE KEY-----\nsecret")
        with self.assertRaises(LabError): public_ca(key)

    def test_registry_is_atomic_and_preserves_other_projects(self):
        registry = self.root / "registry.json"
        register(self.write(), registry)
        self.data["id"] = "second-project"
        register(self.write(), registry)
        self.assertEqual(set(json.loads(registry.read_text())), {"test-project", "second-project"})
        self.assertEqual(registry.stat().st_mode & 0o777, 0o600)

    def test_examples_match_contract(self):
        load(ROOT / "examples/project.json")

    def test_json_schema_when_validator_available(self):
        try:
            from jsonschema import Draft202012Validator
        except ImportError:
            self.skipTest("Optional jsonschema validation requires the validation environment")
        schema = json.loads((ROOT / "schemas/project.schema.json").read_text())
        Draft202012Validator.check_schema(schema)
        validator = Draft202012Validator(schema)
        validator.validate(self.data)
        validator.validate(load(ROOT / "examples/project.json"))
        invalid = copy.deepcopy(self.data)
        invalid["commands"][0]["script"] = "echo accidental"
        self.assertTrue(list(validator.iter_errors(invalid)))


if __name__ == "__main__": unittest.main()
