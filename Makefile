.PHONY: init plan apply destroy fmt validate up down status

# Load .env (if present) and map secrets to their TF_VAR_ names.
LOAD_ENV = set -a; [ -f .env ] && . ./.env; set +a; \
  [ -n "$$TS_AUTHKEY" ] && export TF_VAR_ts_authkey="$$TS_AUTHKEY"; \
  [ -n "$$WAZUH_REGISTRATION_PASSWORD" ] && export TF_VAR_wazuh_registration_password="$$WAZUH_REGISTRATION_PASSWORD";

PROJECT ?= soc-lab-v1
ZONE    ?= us-central1-a
# On-demand VMs. The Tailscale router is not in this list: it stays on (free tier).
LAB_VMS ?= soc-lab-vuln-host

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

status:   ## Show lab VM state
	gcloud compute instances list --project $(PROJECT) --filter="name~^soc-lab-" \
	  --format="table(name,status,networkInterfaces[0].networkIP)"
