param(
    [switch]$IncludeFlutter
)

$ErrorActionPreference = "Stop"

Write-Host "[P7] Running schema and daemon security checks..."
python -m unittest tests/schemas/test_product_schema_validation.py -v
python -m unittest tests/citadel/test_phase7_hardening.py -v
python -m unittest discover -s tests/citadel -p "test_*.py" -v
python -m unittest tests/release/test_phase1_network_anonymity_gate.py -v
python tests/schemas/validate_product_schemas.py `
    --proto-root proto/product `
    --output tests/security/evidence/product_schema_report.json

Write-Host "[P7] Running Rust hardening checks..."
python ci/release/enforce_phase1_network_anonymity_gate.py `
    --workspace-root rust `
    --allow-missing-tools `
    --output ci/release/evidence/phase1_network_anonymity_gate.json
Push-Location rust
try {
    cargo test -p libvoicesource_core -- --nocapture
    cargo test -p source_arcanum_hub -- --nocapture
}
finally {
    Pop-Location
}

if ($IncludeFlutter) {
    Write-Host "[P7] Running Flutter checks..."
    Push-Location citadel/flutter
    try {
        flutter test test/test_citadel_ui_states.dart test/test_subprocess_daemon_adapter.dart
    }
    finally {
        Pop-Location
    }

    Push-Location scout/flutter
    try {
        flutter test test/test_bridge_contracts.dart test/test_subprocess_scout_bridge.dart test/test_scout_navigation.dart test/test_contacts_chat_flow.dart test/test_pairing_status_cards.dart
    }
    finally {
        Pop-Location
    }
}

Write-Host "[P7] Checks complete."
