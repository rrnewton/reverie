.PHONY: checkout-all check-skill-discovery unsafe-census

check-skill-discovery:
	@./scripts/check-skill-discovery.rs

# The unsafe census ratchet, as the validate DAG's check/unsafe_census runs it.
unsafe-census:
	@rust-script --test scripts/unsafe-census.rs
	@./scripts/unsafe-census.rs check --base auto
	@./scripts/unsafe-census.rs compare-cargo-metadata
	@. scripts/stable-features.sh && PKG_CONFIG_ALLOW_CROSS=1 ./scripts/unsafe-census.rs compare-dep-info --check-target reverie-liteinst/extract-harness=aarch64-unknown-linux-gnu --skip-workspace 'reverie-proc-grammar/fuzz=cargo-fuzz targets, built with nightly and libFuzzer, with no tracked lockfile' --extra-pass ".=--workspace --features $$(echo $$STABLE_FEATURES_REGULAR | tr ' ' ,)" --extra-pass '.=-p reverie-ptrace --lib --target aarch64-unknown-linux-gnu'
	@bash scripts/unsafe-census-test.sh

# First-party Reverie has no backend submodules. Keep the normal recursive
# checkout entry for generic callers; extension repositories own their inputs.
checkout-all:
	@git submodule update --init --recursive
