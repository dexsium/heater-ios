import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location("bump_version", pathlib.Path(__file__).with_name("bump-version.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class VersionTest(unittest.TestCase):
    def test_increments(self):
        source = "settings:\n    MARKETING_VERSION: '1.2.3'\n    CURRENT_PROJECT_VERSION: '9'\nnext: true\n"
        for kind, version in (("major", "2.0.0"), ("minor", "1.3.0"), ("patch", "1.2.4"), ("build", "1.2.3")):
            with self.subTest(kind=kind):
                result = module.increment(source, kind)
                self.assertIn(f"MARKETING_VERSION: '{version}'", result)
                self.assertIn("CURRENT_PROJECT_VERSION: '10'", result)
                self.assertIn("next: true", result)

    def test_invalid_is_rejected(self):
        with self.assertRaises(ValueError):
            module.increment("MARKETING_VERSION: '1.0.0'\n", "patch")

    def test_project_has_single_version_definition(self):
        source = (module.ROOT / "project.yml").read_text(encoding="utf-8")
        result = module.increment(source, "build")
        self.assertIn("MARKETING_VERSION:", result)


if __name__ == "__main__":
    unittest.main()
