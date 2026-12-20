# Shortcuts for the clusters: the local one by default, `CONTEXT=museflow-prod` for the server. The logic lives in the CLIs and in scripts/.
CLUSTER   ?= museflow-local
# Renovate bumps K3S_IMAGE (renovate.json reads this line); gates.sh takes the Kubernetes version from it
K3S_IMAGE ?= rancher/k3s:v1.37.3-k3s1
AGE_KEY   ?= $(HOME)/.config/sops/age/keys.txt
BRANCH    ?= $(shell git branch --show-current)
CONTEXT   ?= k3d-$(CLUSTER)
KUBECTL   := kubectl --context $(CONTEXT)
PROD_CONTEXT ?= museflow-prod

.PHONY: tools cluster-up sops-key bootstrap deploy status cluster-down

tools: ## Install the pinned CLI tools in ~/.local/bin
	scripts/install-tools.sh

cluster-up: ## Create the local k3d cluster (ingress on localhost:8080 and :8443)
	k3d cluster create $(CLUSTER) --image $(K3S_IMAGE) --wait \
		-p "127.0.0.1:8080:80@loadbalancer" -p "127.0.0.1:8443:443@loadbalancer"

sops-key: ## Give the cluster the age private key (never committed)
	$(KUBECTL) create namespace flux-system --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) -n flux-system create secret generic sops-age --from-file=age.agekey=$(AGE_KEY)

bootstrap: ## Print the Flux bootstrap command: it needs your GitHub token, so you run it
	@echo "export GITHUB_TOKEN=<fine-grained token>   # then:"
	@echo "flux --context k3d-$(CLUSTER) bootstrap github --owner=ychab --repository=museflow-infra \\"
	@echo "  --branch=$(BRANCH) --path=clusters/local --personal --read-write-key \\"
	@echo "  --components-extra=image-reflector-controller,image-automation-controller"

# A full SHA only, the one that was read: `HEAD` or `main` would take whatever was pushed last. The source comes from that
# commit, not from the disk, and is applied only if it is this repository at this commit. Older commits have none.
deploy: ## Point the server at one commit of main: `make deploy COMMIT=<full sha>`, SSH tunnel open
	@echo "$(COMMIT)" | grep -Eqx '[0-9a-f]{40}' || { echo "usage: make deploy COMMIT=<full sha you read>"; exit 1; }
	git fetch --quiet origin main
	git merge-base --is-ancestor $(COMMIT) origin/main
	source=$$(git show "$(COMMIT):clusters/prod/flux-system/source.yaml") && \
		source=$$(printf '%s\n' "$$source" | sed "s/COMMIT_SHA/$(COMMIT)/") && \
		read=$$(printf '%s\n' "$$source" | kubectl patch --local -f - --type merge -p '{}' \
			-o jsonpath='{.kind} {.spec.url} {.spec.ref}') && \
		{ test "$$read" = 'GitRepository https://github.com/ychab/museflow-infra {"commit":"$(COMMIT)"}' || \
			{ echo "refused, source.yaml of this commit reads: $$read"; exit 1; }; } && \
		printf '%s\n' "$$source" | kubectl --context $(PROD_CONTEXT) apply -f -

status: ## Read-only view of Flux and of the pods
	flux --context $(CONTEXT) get all -A
	$(KUBECTL) get pods -A

cluster-down: ## Delete the local cluster
	k3d cluster delete $(CLUSTER)
