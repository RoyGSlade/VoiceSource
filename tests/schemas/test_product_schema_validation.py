from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

try:
    from tests.schemas.validate_product_schemas import evaluate_product_schema_contracts
except ModuleNotFoundError:
    import sys

    repo_root = Path(__file__).resolve().parents[2]
    if str(repo_root) not in sys.path:
        sys.path.insert(0, str(repo_root))
    from tests.schemas.validate_product_schemas import evaluate_product_schema_contracts


class ProductSchemaValidationTests(unittest.TestCase):
    def test_repository_product_schemas_pass_contract_checks(self) -> None:
        report = evaluate_product_schema_contracts(Path("proto/product").resolve())
        self.assertEqual(report["status"], "pass", report)
        self.assertEqual(report["issues"], [])

    def test_denylisted_fields_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            proto_root = Path(tmp_dir)
            for source in Path("proto/product").resolve().iterdir():
                if source.suffix != ".proto":
                    continue
                target = proto_root / source.name
                target.write_text(source.read_text(encoding="utf-8"), encoding="utf-8")
            target_file = proto_root / "mic_control.proto"
            content = target_file.read_text(encoding="utf-8")
            content = content.replace(
                "message MicProfileSettings {",
                "message MicProfileSettings {\n  bytes audio_bytes = 250;",
            )
            target_file.write_text(content, encoding="utf-8")

            report = evaluate_product_schema_contracts(proto_root)
            self.assertEqual(report["status"], "fail")
            codes = {issue["code"] for issue in report["issues"]}
            self.assertIn("denylist_field", codes)


if __name__ == "__main__":
    unittest.main()
