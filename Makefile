.PHONY: help check lint shellcheck shfmt docs docs-serve fixture publish-fixture \
        publish-fixture-arch verify-local verify-local-arch verify-public \
        verify-public-arch clean

help:
	@echo "Targets:"
	@echo "  check                lint + docs --strict + fixture publish + verify-local (CI parity)"
	@echo "  lint                 shellcheck + shfmt --diff"
	@echo "  shellcheck           shellcheck on scripts/, infra/, fixtures/"
	@echo "  shfmt                shfmt --diff on the same"
	@echo "  docs                 uv run --locked zensical build --strict"
	@echo "  docs-serve           uv run --locked zensical serve at http://127.0.0.1:7070"
	@echo "  fixture              build fixtures/hello deb + arch pkg via nfpm"
	@echo "  publish-fixture      stage deb fixture into pool/ and run publish.sh in FIXTURE_MODE"
	@echo "  publish-fixture-arch stage arch fixture into arch-stage/ and run publish-arch.sh in FIXTURE_MODE"
	@echo "  verify-local         smoke-test the deb fixture publish via ubuntu:noble docker"
	@echo "  verify-local-arch    smoke-test the arch fixture publish via archlinux:latest docker"
	@echo "  verify-public        smoke-test https://apt.stridelabs.ai end-to-end"
	@echo "  verify-public-arch   smoke-test https://pkgs.stridelabs.ai end-to-end"
	@echo "  clean                remove pool/, dists/, arch-stage/, arch-out/, .tmp/, site-build/, pubkey.{gpg,asc}"

check: lint docs publish-fixture verify-local publish-fixture-arch verify-local-arch

lint: shellcheck shfmt

shellcheck:
	shellcheck scripts/*.sh infra/*.sh fixtures/*.sh

shfmt:
	shfmt --diff scripts/ infra/ fixtures/

docs:
	uv sync --locked --group docs
	uv run --locked zensical build --strict

docs-serve:
	uv sync --locked --group docs
	uv run --locked zensical serve

fixture:
	./fixtures/build-fixture.sh

publish-fixture:
	@mkdir -p pool/main/h/hello
	@cp fixtures/hello_0.0.1_amd64.deb pool/main/h/hello/
	FIXTURE_MODE=1 ./scripts/publish.sh

publish-fixture-arch:
	@mkdir -p arch-stage/x86_64
	@cp fixtures/hello-0.0.1-1-x86_64.pkg.tar.zst arch-stage/x86_64/
	FIXTURE_MODE=1 ./scripts/publish-arch.sh

verify-local: publish-fixture
	./scripts/verify.sh --local --pkg hello

verify-local-arch: publish-fixture-arch
	./scripts/verify-arch.sh --local --pkg hello

verify-public:
	./scripts/verify.sh --url https://apt.stridelabs.ai

verify-public-arch:
	./scripts/verify-arch.sh --url https://pkgs.stridelabs.ai

clean:
	rm -rf pool/ dists/ arch-stage/ arch-out/ .tmp/ site-build/ .cache/ pubkey.gpg pubkey.asc
