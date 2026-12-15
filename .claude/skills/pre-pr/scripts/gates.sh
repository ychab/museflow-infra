#!/usr/bin/env bash
# The deterministic gates before a PR, in order, stopping at the first failure. They read only: the cluster gate is a
# server-side dry-run on the local k3d cluster. Each gate logs to .git/pre-pr/<gate>.log; a failure prints the end of
# its log.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1

logs="$(git rev-parse --git-dir)/pre-pr"
mkdir -p "$logs"
base=$(.claude/scripts/base.sh) || exit 1

# The schemas of the custom resources (Flux, CloudNativePG, cert-manager), pinned to a commit
crds=https://raw.githubusercontent.com/datreeio/CRDs-catalog/d2e317b7e8745be8edec578f8fab731be1a4a345
# The Kubernetes version of the cluster, from its only definition
k8s_version=$(sed -nE 's/^K3S_IMAGE.*:v([0-9.]+)-k3s.*/\1/p' Makefile)

gate() {
    local name=$1
    shift

    "$@" >"$logs/$name.log" 2>&1
    local code=$?

    if [[ $code -eq 0 ]]; then
        echo "PASS $name"
        return 0
    fi

    echo "FAIL $name (exit code $code), end of $logs/$name.log:"
    tail -n 40 "$logs/$name.log"
    exit 1
}

# The gates check a commit, the one the PR opens from. Without any since the base, `leaks` would pass on nothing
committed() {
    local changes
    changes=$(git status --porcelain) || return 1
    [[ -z $changes ]] || { echo "commit these changes first:"; echo "$changes"; return 1; }
    [[ $(git rev-list --count "$base..HEAD") -gt 0 ]] || { echo "no commit since $base"; return 1; }
}

shell() {
    git ls-files -z '*.sh' | xargs -0 shellcheck
}

# Every `*.sops.yaml` is encrypted, each of its values included, and no Secret lives in another file
sops_encrypted() {
    local file failed=0
    while IFS= read -r file; do
        if ! sops filestatus "$file" | jq -e .encrypted >/dev/null; then
            echo "$file: not encrypted by SOPS"
            failed=1
        # `filestatus` reads the metadata only: a value added by hand, in clear, would pass. SOPS encrypts the comments
        # (`#ENC[`) and leaves an empty value as it is
        elif ! awk '/^[^ #]/ { secret = /^(data|stringData):/; if (secret && !/: *$/) bad = 1 }
                    secret && /^ / && !/^ +([^ :]+: (ENC\[|""$)|#ENC\[)/ { bad = 1 }
                    END { exit bad }' "$file"; then
            echo "$file: a value under data or stringData is in clear"
            failed=1
        fi
    done < <(git ls-files '*.sops.yaml' '*.sops.yml' ':!.sops.yaml')

    # An indented `kind: Secret` may be a mere reference (`valuesFrom`): `stringData` gives away a nested Secret
    if git grep -lE "^kind: *[\"']?Secret[\"']? *(#|$)|^[ -]*(stringData|secretGenerator):" \
        -- '*.yaml' '*.yml' ':!*.sops.yaml' ':!*.sops.yml'; then
        echo "^ a Secret outside a *.sops.yaml file"
        failed=1
    fi
    return $failed
}

# The commits, not only the final files: a secret added then removed stays in the public history. `-m` shows the diff
# of the merge commits too
leaks() {
    gitleaks git --no-banner --redact --verbose --log-opts="-m $base..HEAD" .
}

# Builds each kustomization and checks it against the schemas, plus the Flux entry points, which no kustomization
# lists. Skipped: Secrets, whose `sops` block is in no schema (Flux removes it), and the CRDs shipped by Flux. The
# cluster gate checks both.
manifests() {
    local dir
    check() {
        kubeconform -strict -summary -kubernetes-version "$k8s_version" -skip Secret,CustomResourceDefinition \
            -schema-location default \
            -schema-location "$crds/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" "$@"
    }

    while IFS= read -r dir; do
        echo "== $dir"
        kubectl kustomize "$dir" >"$logs/build.yaml" || return 1
        check "$logs/build.yaml" || return 1
    done < <(git ls-files '*kustomization.yaml' | xargs -n1 dirname)

    echo "== clusters"
    git ls-files ':(glob)clusters/*/*.yaml' | xargs -r printf '%s\n' >"$logs/entrypoints"
    mapfile -t entrypoints <"$logs/entrypoints"
    check "${entrypoints[@]}"
}

# What Flux would apply, submitted to the local cluster as a dry-run: the CRDs and the admission webhooks answer. A
# difference (exit code 1) is the change under review; only an error (above 1) fails.
cluster() {
    flux --context k3d-museflow-local diff kustomization flux-system --path clusters/local \
        --recursive --local-sources GitRepository/flux-system/flux-system=. --progress-bar=false
    local code=$?
    [[ $code -le 1 ]] && return 0
    echo "Is the cluster up (make cluster-up)? A resource whose namespace or CRD is new in this change needs the branch"
    echo "applied on the cluster first: see Known gaps in docs/local-cluster.md."
    return "$code"
}

gate committed committed
gate shell shell
gate sops sops_encrypted
gate leaks leaks
gate manifests manifests
gate cluster cluster

echo "ALL GATES PASSED"
