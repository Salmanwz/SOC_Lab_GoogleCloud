.PHONY: init plan apply destroy fmt validate up down status teardown reset-vuln-host \
        image-vuln-host agent-key-vuln-host image-ts-router state-ts-router

# Load .env (if present) and map secrets to their TF_VAR_ names.
LOAD_ENV = set -a; [ -f .env ] && . ./.env; set +a; \
  [ -n "$$TS_AUTHKEY" ] && export TF_VAR_ts_authkey="$$TS_AUTHKEY"; \
  [ -n "$$WAZUH_REGISTRATION_PASSWORD" ] && export TF_VAR_wazuh_registration_password="$$WAZUH_REGISTRATION_PASSWORD";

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

teardown: ## Destroy the lab VMs (network, images, address stay); `make apply` rebuilds them
	@$(LOAD_ENV) tofu -chdir=lab destroy -target=google_compute_instance.vuln_host -target=google_compute_instance.ts_router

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
