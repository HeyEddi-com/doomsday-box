# Doomsday Box — common developer / lab actions
# Run `make help` for targets.

.DEFAULT_GOAL := help

REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BOX      := $(REPO_ROOT)/box
GOLDEN_VM := $(BOX)/host/scripts/run-golden-vm.sh
EXPORT_GOLDEN := $(BOX)/host/scripts/export-golden-image.sh

# Host-forwarded hub from the QEMU golden lab
GOLDEN_HUB_URL ?= http://127.0.0.1:18080/
# Lab guest RAM (MiB). Default 4096 — 8192 often OOM-kills QEMU on busy hosts
# while the guest installs Docker. Override: make golden-vm-rebuild GOLDEN_LAB_MEM_MB=8192
GOLDEN_LAB_MEM_MB ?= 4096
# Dev Compose on the workstation (not the golden path). Reads box/.env.
COMPOSE_PORT := $(shell awk -F= '/^GATEWAY_HTTP_PORT=/{print $$2; exit}' $(BOX)/.env 2>/dev/null)
ifeq ($(strip $(COMPOSE_PORT)),)
COMPOSE_PORT := 8080
endif
COMPOSE_HUB_URL ?= http://127.0.0.1:$(COMPOSE_PORT)/

# QEMU 11 initializes io_uring and fails when RLIMIT_MEMLOCK is the default 8 MB.
# Raise it in the same shell as the recipe (needs sudo once per make invocation).
# Permanent fix: /etc/security/limits.d/99-memlock.conf → soft/hard memlock unlimited
define with_qemu_memlock
	cur="$$(ulimit -l)"; \
	if [ "$$cur" != "unlimited" ]; then \
	  echo "==> Raising memlock for QEMU (was $$cur kB; needs sudo)"; \
	  sudo prlimit --pid $$$$ --memlock=unlimited:unlimited; \
	  echo "==> memlock now $$(ulimit -l)"; \
	fi
endef

# Cap guest RAM from host MemAvailable (keep ~3 GiB headroom). Honors GOLDEN_LAB_MEM_MB.
define with_golden_lab_mem
	want="$(GOLDEN_LAB_MEM_MB)"; \
	avail_kb="$$(awk '/MemAvailable:/ {print $$2}' /proc/meminfo 2>/dev/null || echo 0)"; \
	avail_mb="$$((avail_kb / 1024))"; \
	headroom=3072; \
	max="$$((avail_mb > headroom ? avail_mb - headroom : 2048))"; \
	if [ "$$want" -gt "$$max" ]; then \
	  echo "==> Capping lab RAM: $${want} → $${max} MiB (MemAvailable=$${avail_mb} MiB, keep $${headroom} MiB host headroom)"; \
	  want="$$max"; \
	fi; \
	if [ "$$want" -lt 2048 ]; then \
	  echo "ERROR: host has too little free RAM for the golden lab (need ≥2 GiB after headroom)" >&2; \
	  exit 1; \
	fi; \
	echo "==> Golden lab RAM: $${want} MiB (override: GOLDEN_LAB_MEM_MB=…)"; \
	export DOOMBOX_LAB_MEM_MB="$$want"
endef

.PHONY: help \
	golden-vm golden-vm-rebuild golden-vm-status golden-vm-stop golden-vm-pin \
	golden-export golden-flash \
	compose-up compose-down compose-logs \
	test test-fast \
	claim-pin

help: ## Show this help
	@printf 'Doomsday Box — make targets\n\n'
	@awk 'BEGIN {FS = ":.*## "}; /^[a-zA-Z0-9_-]+:.*## / {printf "  %-22s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@printf '\nGolden lab hub:  %s\n' '$(GOLDEN_HUB_URL)'
	@printf 'Dev Compose hub: %s\n' '$(COMPOSE_HUB_URL)'
	@printf 'Docs: box/host/GOLDEN.md · box/README.md\n'
	@printf '\nQEMU targets auto-raise memlock (sudo) and cap lab RAM (default %s MiB).\n' '$(GOLDEN_LAB_MEM_MB)'

# --- Golden QEMU lab (install-to-machine path; not host Docker) ---

golden-vm: ## Boot / reuse golden lab VM (no wipe) and print claim PIN
	@$(with_qemu_memlock); $(with_golden_lab_mem); $(GOLDEN_VM)

golden-vm-rebuild: ## Wipe + reprovision lab; print claim PIN when ready
	@$(with_qemu_memlock); $(with_golden_lab_mem); DOOMBOX_PULL_REMOTE=1 $(GOLDEN_VM) --rebuild

golden-vm-status: ## QEMU pid + hub health check
	@$(GOLDEN_VM) --status

golden-vm-stop: ## Stop the golden lab VM
	@$(GOLDEN_VM) --stop

golden-vm-pin: ## Print claim PIN from the running golden lab
	@$(GOLDEN_VM) --pin

golden-export: ## Stop VM and convert lab qcow → .golden/doombox-amd64.img (not an ISO)
	@$(with_qemu_memlock); $(EXPORT_GOLDEN)

# USB=/dev/sdX CONFIRM=YES — whole disk, not a partition. Destroys the stick.
golden-flash: ## Flash USB: make golden-flash USB=/dev/sdX CONFIRM=YES
	@test -n "$(USB)" || { echo 'Set USB=/dev/sdX (lsblk). Example: make golden-flash USB=/dev/sdb CONFIRM=YES'; exit 1; }
	@$(with_qemu_memlock); $(EXPORT_GOLDEN) --flash "$(USB)" --confirm "$(CONFIRM)"

# --- Dev Compose on this workstation ---

compose-up: ## Build/start core stack and print claim PIN (GATEWAY_HTTP_PORT)
	@test -f $(BOX)/.env || { cp $(BOX)/.env.example $(BOX)/.env && echo 'Created box/.env'; }
	cd $(BOX) && docker compose -f compose/docker-compose.yml --env-file .env up -d --build
	@printf 'Hub: %s\n' '$(COMPOSE_HUB_URL)'
	@$(BOX)/scripts/dev-claim-pin.sh

compose-down: ## Stop host Docker Compose stack
	cd $(BOX) && docker compose -f compose/docker-compose.yml --env-file .env down

compose-logs: ## Follow host Compose logs
	cd $(BOX) && docker compose -f compose/docker-compose.yml --env-file .env logs -f --tail=100

claim-pin: ## Show claim PINs for golden lab AND host Compose (both labeled)
	@printf '%s\n\n' '== Claim PINs (two different hubs — use the matching UI) =='
	@printf '%s\n' '--- Golden QEMU lab ---'
	@$(GOLDEN_VM) --pin || printf '%s\n' \
		"Unavailable (lab down or PIN not minted). Start: make golden-vm" \
		"Hub: $(GOLDEN_HUB_URL)setup"
	@printf '\n%s\n' '--- Host Compose (dev) ---'
	@$(BOX)/scripts/dev-claim-pin.sh || printf '%s\n' \
		"Unavailable (Compose down or no PIN). Start: make compose-up" \
		"Hub: $(COMPOSE_HUB_URL)setup"

# --- Tests ---

test: ## Full software gate (dashboard, API, container + compose smokes)
	$(BOX)/test/run-software-tests.sh

test-fast: ## Dashboard + API only (skip Docker smokes)
	DOOMBOX_SKIP_CONTAINER_TESTS=1 DOOMBOX_SKIP_COMPOSE_TESTS=1 \
		$(BOX)/test/run-software-tests.sh
