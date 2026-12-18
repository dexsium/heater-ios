import importlib.util
import pathlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("fw_version", pathlib.Path(__file__).with_name("bump-firmware.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class FirmwareVersionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = pathlib.Path(tmp.name)
        self.patch = self.folder / "cloud-runtime.patch"
        self.header = self.folder / "wifi_join.h"
        self.patch.write_text('-String version = "1.3";\n+String version = "1.3.1";\n')
        self.header.write_text('    cJSON_AddNumberToObject(root, "firmwareBuild", 2);\n')

    def test_increments(self):
        for kind, version, number in (("build", "1.3.1", 3), ("patch", "1.3.2", 4),
                                      ("minor", "1.4.0", 5), ("major", "2.0.0", 6)):
            self.assertEqual(module.bump(self.folder, kind), f"{version} (сборка {number})")
            self.assertIn(f'+String version = "{version}";', self.patch.read_text())
            self.assertIn('-String version = "1.3";', self.patch.read_text())
            self.assertIn(f'"firmwareBuild", {number});', self.header.read_text())

    def test_preview_does_not_change_sources(self):
        before = (self.patch.read_bytes(), self.header.read_bytes())
        module.bump(self.folder, "major", dry_run=True)
        self.assertEqual(before, (self.patch.read_bytes(), self.header.read_bytes()))

    def test_ambiguous_build_rejected_before_writing(self):
        self.header.write_text(self.header.read_text() * 2)
        before = self.patch.read_bytes()
        with self.assertRaises(ValueError):
            module.bump(self.folder, "minor")
        self.assertEqual(before, self.patch.read_bytes())


if __name__ == "__main__":
    unittest.main()
