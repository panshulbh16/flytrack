#!/usr/bin/env python3
"""Regression tests for the architecture guard, including transitive escapes."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("architecture", Path(__file__).with_name("check-architecture.py"))
architecture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(architecture)


class ArchitectureTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.config = {"backend_roots": ["core.ts"], "backend_forbidden_paths": [r"infra/.*"], "native_rules": []}

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def test_transitive_type_import_cannot_hide_vendor(self):
        self.write("core.ts", 'import type { Port } from "./port.ts";')
        self.write("port.ts", 'export type { Client } from "npm:@supabase/supabase-js@2";')
        self.assertIn("external dependency", " ".join(architecture.check(self.root, self.config)))

    def test_infrastructure_reexport_is_denied(self):
        self.write("core.ts", 'export * from "./infra/store.ts";')
        self.write("infra/store.ts", "export const store = {};")
        self.assertIn("infrastructure dependency", " ".join(architecture.check(self.root, self.config)))

    def test_vendor_adapter_is_permitted_outside_core(self):
        self.write("core.ts", 'export interface Store { save(): Promise<void> }')
        self.write("infra/store.ts", 'import { Client } from "npm:vendor";')
        self.assertEqual([], architecture.check(self.root, self.config))

    def test_multiline_import_and_dynamic_import(self):
        self.assertEqual(["./port.ts", "./adapter.ts"], architecture.dependencies('import type {\n Port\n} from "./port.ts"; const x = import("./adapter.ts");'))

    def test_computed_import_fails_closed(self):
        self.write("core.ts", "const x = import(providerName);")
        self.assertIn("computed import", " ".join(architecture.check(self.root, self.config)))

    def test_comments_and_string_messages_are_not_imports(self):
        self.assertEqual([], architecture.dependencies('// import "npm:vendor"\n/* export * from "npm:vendor" */\nconst message = "import vendor";'))

    def test_missing_relative_module_fails(self):
        self.write("core.ts", 'import "./absent.ts";')
        self.assertIn("missing", " ".join(architecture.check(self.root, self.config)))

    def test_network_and_env_not_allowed_in_domain(self):
        for body in ['fetch("https://example.com");', 'Deno.env.get("KEY");', 'process.env.KEY;']:
            self.write("core.ts", body)
            self.assertIn("runtime network/environment", " ".join(architecture.check(self.root, self.config)))

    def test_native_core_import_allowlist(self):
        self.write("core.ts", "")
        self.write("Core/Policy.swift", "import Foundation\nimport RevenueCat\n")
        self.config["native_rules"] = [{"glob": "Core/*.swift", "allowed_imports": ["Foundation"]}]
        self.assertIn("RevenueCat", " ".join(architecture.check(self.root, self.config)))

    def test_new_application_module_is_automatically_protected(self):
        self.write("core.ts", "")
        self.write("application/new.ts", 'import "npm:vendor";')
        self.config["backend_root_globs"] = ["application/**/*.ts"]
        self.assertIn("vendor", " ".join(architecture.check(self.root, self.config)))

    def test_runtime_reference_and_default_parameter_cannot_hide_fetch(self):
        for body in ['const request = fetch; request("/");', 'function f(request = fetch) { return request("/"); }', 'Deno["env"].get("KEY");', 'globalThis["fetch"]("/");']:
            self.write("core.ts", body)
            self.assertIn("runtime network/environment", " ".join(architecture.check(self.root, self.config)))

    def test_template_interpolation_cannot_hide_dependencies(self):
        for body in ["const x = `${await import('npm:vendor')}`;", "const x = `${fetch('/')}`;"]:
            self.write("core.ts", body)
            self.assertTrue(architecture.check(self.root, self.config))

    def test_native_access_modifier_cannot_hide_vendor_import(self):
        self.write("core.ts", "")
        self.write("Core/Policy.swift", "public import RevenueCat\n")
        self.config["native_rules"] = [{"glob": "Core/*.swift", "allowed_imports": ["Foundation"]}]
        self.assertIn("RevenueCat", " ".join(architecture.check(self.root, self.config)))


if __name__ == "__main__":
    unittest.main()
