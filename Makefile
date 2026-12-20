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

# The full SHA, checked before anything is applied: an empty one would make Flux follow a branch
deploy: ## Point the server at one commit of main: `make deploy COMMIT=<sha>`, SSH tunnel open
	@test -n "$(COMMIT)" || { echo "usage: make deploy COMMIT=<sha>"; exit 1; }
	git fetch --quiet origin main
	sha=$$(git rev-parse --verify "$(COMMIT)^{commit}") && \
		{ git merge-base --is-ancestor $$sha origin/main || { echo "$$sha is not on origin/main"; exit 1; }; } && \
		sed "s/COMMIT_SHA/$$sha/" clusters/prod/flux-system/source.yaml | kubectl --context $(PROD_CONTEXT) apply -f -

status: ## Read-only view of Flux and of the pods
	flux --context $(CONTEXT) get all -A
	$(KUBECTL) get pods -A

cluster-down: ## Delete the local cluster
	k3d cluster delete $(CLUSTER)
