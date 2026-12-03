.PHONY: help package plan apply destroy chat validate

TF_DIR := terraform

help:
	@echo "make package  - build build/agent.zip (ARM64 deps, no Docker)"
	@echo "make validate - terraform fmt + validate"
	@echo "make plan     - terraform plan"
	@echo "make apply    - terraform apply"
	@echo "make chat     - start the terminal chatbot"
	@echo "make destroy  - tear everything down"

package:
	python3 scripts/package.py

validate:
	terraform -chdir=$(TF_DIR) fmt -recursive
	terraform -chdir=$(TF_DIR) init -upgrade
	terraform -chdir=$(TF_DIR) validate

plan: package
	terraform -chdir=$(TF_DIR) init
	terraform -chdir=$(TF_DIR) plan

apply: package
	terraform -chdir=$(TF_DIR) init
	terraform -chdir=$(TF_DIR) apply

chat:
	AGENT_RUNTIME_ARN="$$(terraform -chdir=$(TF_DIR) output -raw agent_runtime_arn)" python3 chat.py

destroy:
	terraform -chdir=$(TF_DIR) destroy
