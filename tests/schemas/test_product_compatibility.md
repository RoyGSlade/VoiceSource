# Step 7.1 Product Schema Compatibility

## Objective
Validate typed product schema contracts, denylisted-field policy, and payload-minimization guardrails.

## Automated Coverage
1. `python -m unittest tests/schemas/test_product_schema_validation.py -v`
2. `python tests/schemas/validate_product_schemas.py --proto-root proto/product --output tests/security/evidence/product_schema_report.json`

## Pass Conditions
1. All product proto files use package `voicesource.product.v1`.
2. Required Phase 7 message contracts are present.
3. Denylisted fields (`audio_bytes`, `pcm`, secrets, and geolocation keys) are rejected.
4. Attachment offer schema excludes preview-byte payloads.

## Evidence Artifacts
- `tests/security/evidence/product_schema_report.json`
