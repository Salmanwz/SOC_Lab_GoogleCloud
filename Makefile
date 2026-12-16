.PHONY: init plan apply destroy fmt validate up down status teardown reset-vuln-host \
        image-vuln-host agent-key-vuln-host image-ts-router state-ts-router \
        image-egress-proxy image-artex artex-up artex-down artex-verify artex-ui \
        artex-setup-token artex-export verify-artex-images

# Load .env (if present) and map secrets to their TF_VAR_ names.
LOAD_ENV = set -a; [ -f .env ] && . ./.env; set +a; \
  [ -n "$$TS_AUTHKEY" ] && export TF_VAR_ts_authkey="$$TS_AUTHKEY"; \
  [ -n "$$WAZUH_REGISTRATION_PASSWORD" ] && export TF_VAR_wazuh_registration_password="$$WAZUH_REGISTRATION_PASSWORD"; \
  [ -n "$$ARTEX_LLM_API_KEY" ] && export TF_VAR_artex_llm_api_key="$$ARTEX_LLM_API_KEY";

PROJECT ?= soc-lab-v1
ZONE    ?= us-central1-a
# On-demand VMs. Both come from images, so they can be stopped or destroyed freely.
LAB_VMS ?= soc-lab-ts-router soc-lab-vuln-host

# --- Build / tear down (OpenTofu, lab/) ---
init:     ## Initialise providers + remote state
	tofu -chdir=lab init

plan:     ## Preview changes
	@$(LOAD_ENV) tofu -chdir=lab plan

apply:    ## Build or change the lab
	@$(LOAD_ENV) tofu -chdir=lab apply

destroy:  ## Remove everything
	@$(LOAD_ENV) tofu -chdir=lab destroy

fmt:      ## Format .tf files
	tofu fmt -recursive

validate: ## Validate lab/
	tofu -chdir=lab validate

# --- Day to day: start and stop the lab VMs (disks and agent keys are kept) ---
up:       ## Start the lab VMs
	gcloud compute instances start $(LAB_VMS) --project $(PROJECT) --zone $(ZONE)

down:     ## Stop the lab VMs
	gcloud compute instances stop $(LAB_VMS) --project $(PROJECT) --zone $(ZONE)

teardown: ## Destroy all lab VMs (network, images, addresses stay); `make apply` rebuilds them
	@$(LOAD_ENV) tofu -chdir=lab destroy -target=google_compute_instance.vuln_host -target=google_compute_instance.ts_router \
	  -target=google_compute_instance.artex -target=google_compute_instance.egress_proxy

status:   ## Show lab VM state
	gcloud compute instances list --project $(PROJECT) --filter="name~^soc-lab-" \
	  --format="table(name,status,networkInterfaces[0].networkIP)"

reset-vuln-host: ## Throw vuln-host away and recreate it from its image (clean apps, same agent)
	@$(LOAD_ENV) tofu -chdir=lab apply -replace=google_compute_instance.vuln_host

# --- Images (Packer) ---
VULN_KEY := packer/secrets/vuln-host-client.keys

agent-key-vuln-host: ## Save the running vuln-host's Wazuh key for baking (once)
	@mkdir -p packer/secrets && chmod 700 packer/secrets
	gcloud compute ssh soc-lab-vuln-host --project $(PROJECT) --zone $(ZONE) --tunnel-through-iap \
	  --command 'sudo cat /var/ossec/etc/client.keys' > $(VULN_KEY)
	@chmod 600 $(VULN_KEY)

image-vuln-host: ## Bake vuln-host into a GCE image; next apply rebuilds vuln-host from it
	@test -s $(VULN_KEY) || { echo "No $(VULN_KEY). Run: make agent-key-vuln-host"; exit 1; }
	@mkdir -p packer/.build
	@$(LOAD_ENV) tofu -chdir=lab output -raw vuln_host_script > packer/.build/vuln-host.sh
	cd packer && packer init vuln-host.pkr.hcl && packer build -var project_id=$(PROJECT) -var zone=$(ZONE) vuln-host.pkr.hcl
	@rm -f packer/.build/vuln-host.sh

TS_STATE := packer/secrets/ts-router.state

state-ts-router: ## Save the running router's Tailscale identity for baking (once)
	@mkdir -p packer/secrets && chmod 700 packer/secrets
	gcloud compute ssh soc-lab-ts-router --project $(PROJECT) --zone $(ZONE) --tunnel-through-iap \
	  --command 'sudo base64 -w0 /var/lib/tailscale/tailscaled.state' | base64 -d > $(TS_STATE)
	@chmod 600 $(TS_STATE)

image-ts-router: ## Bake the router (with its tailnet identity) into a GCE image
	@test -s $(TS_STATE) || { echo "No $(TS_STATE). Run: make state-ts-router"; exit 1; }
	cd packer && packer init ts-router.pkr.hcl && packer build -var project_id=$(PROJECT) -var zone=$(ZONE) ts-router.pkr.hcl

# Keep in step with artex_version in lab/artex.tf.
ARTEX_VERSION ?= 0.7.2

image-egress-proxy: ## Bake the Squid egress proxy image
	cd packer && packer init egress-proxy.pkr.hcl && packer build -var project_id=$(PROJECT) -var zone=$(ZONE) egress-proxy.pkr.hcl

verify-artex-images: ## Check pinned ARTEX images against their build provenance and GitHub
	python3 -I scripts/verify-artex-images.py $(ARTEX_VERSION)

image-artex: verify-artex-images ## Bake the ARTEX image with every ARTEX container image pre-pulled
	cd packer && packer init artex.pkr.hcl && packer build -var project_id=$(PROJECT) -var zone=$(ZONE) \
	  -var artex_version=$(ARTEX_VERSION) artex.pkr.hcl

# --- ARTEX (GCP phase 2) ---
ARTEX_VMS  ?= soc-lab-egress-proxy soc-lab-artex
EXPORT_DIR ?= ../Rogue-AI/data/raw/lab
SSH_ARTEX   = gcloud compute ssh soc-lab-artex --project $(PROJECT) --zone $(ZONE) --tunnel-through-iap

artex-up: ## Start ARTEX and its egress proxy
	gcloud compute instances start $(ARTEX_VMS) --project $(PROJECT) --zone $(ZONE)

artex-down: ## Stop ARTEX and its egress proxy
	gcloud compute instances stop $(ARTEX_VMS) --project $(PROJECT) --zone $(ZONE)

artex-verify: ## Fence check on artex-1: every line must PASS before a task
	$(SSH_ARTEX) --command 'sudo bash -s' < scripts/verify-artex.sh

artex-ui: ## Tunnel the ARTEX UI to http://localhost:8787 (Ctrl-C to close)
	$(SSH_ARTEX) -- -N -L 8787:localhost:8787

artex-setup-token: ## Print ARTEX's first-run setup token (until an admin password is set)
	@$(SSH_ARTEX) --command 'sudo docker compose -f /opt/artex/docker-compose.ghcr.yml logs --no-log-prefix artex 2>/dev/null \
	  | grep "Setup token for the /setup page:" | tail -1 | sed "s/.*page: //"' 2>/dev/null

artex-export: ## Dump ARTEX's database (ground truth for a run) into EXPORT_DIR
	@mkdir -p $(EXPORT_DIR)
	$(SSH_ARTEX) --command 'cd /opt/artex && sudo docker compose -f docker-compose.ghcr.yml exec -T postgres pg_dump -U artex artex | gzip' \
	  > $(EXPORT_DIR)/artex-db-$$(date -u +%Y%m%dT%H%MZ).sql.gz
	@ls -l $(EXPORT_DIR) | tail -3
