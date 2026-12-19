#!/usr/bin/env bash
# The deterministic gates before a PR, in order, stopping at the first failure. They read only: the cluster gate is a
# server-side dry-run on the local k3d cluster. Each gate logs to .git/pre-pr/<gate>.log; a failure prints the end of
# its log.
#
# `--ci <base>` is for GitHub Actions only (.github/workflows/ci.yml): no `cluster` gate, as no cluster is there, and
# the base comes from the event, as the checkout is a detached HEAD. Refused elsewhere: before a PR, every gate runs.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1

logs="$(git rev-parse --git-dir)/pre-pr"
mkdir -p "$logs"

ci=false
case ${1-} in
    "") base=$(.claude/scripts/base.sh) || exit 1 ;;
    --ci)
        [[ ${GITHUB_ACTIONS-} == true ]] || { echo "gates.sh: --ci is for GitHub Actions only" >&2; exit 1; }
        ci=true
        base=${2:?the commit before the change}
        ;;
    *) echo "gates.sh: unknown argument $1" >&2; exit 1 ;;
esac

# The schemas of the custom resources (Flux, CloudNativePG, cert-manager), pinned to a commit that Renovate bumps
# (renovate.json reads the URL below)
crds=https://raw.githubusercontent.com/datreeio/CRDs-catalog/3b743852b824013b4c6f16fbe7668882adb3e9af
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
    local files file failed=0
    files=$(git ls-files '*.sops.yaml' '*.sops.yml' ':!.sops.yaml') || return 1
    while IFS= read -r file; do
        [[ -n $file ]] || continue
        if ! sops filestatus "$file" | jq -e .encrypted >/dev/null; then
            echo "$file: not encrypted by SOPS"
            failed=1
        # `filestatus` reads the metadata only: a value added by hand, in clear, would pass. SOPS encrypts the comments
        # (`#ENC[`) and leaves an empty value as it is
        elif ! awk '/^[^ #]/ { secret = /^["]?(data|stringData)["]? *:/; if (secret && !/: *$/) bad = 1 }
                    secret && /^ / && !/^ +([^ :]+: (ENC\[|""$)|#ENC\[)/ { bad = 1 }
                    END { exit bad }' "$file"; then
            echo "$file: a value under data or stringData is in clear"
            failed=1
        fi
    done <<<"$files"

    # An indented `kind: Secret` may be a mere reference (`valuesFrom`), so a List, which could hide one, is refused
    if git grep -lE "^[\"']?kind[\"']? *: *[\"']?(Secret|List)[\"']? *(#|$)|^[ -]*(stringData|secretGenerator):" \
        -- '*.yaml' '*.yml' ':!*.sops.yaml' ':!*.sops.yml'; then
        echo "^ a Secret outside a *.sops.yaml file, or a List, which could hide one"
        failed=1
    fi
    return $failed
}

# The commits, not only the final files: a secret added then removed stays in the public history. `-m` shows the diff
# of the merge commits too
leaks() {
    gitleaks git --no-banner --redact --verbose --log-opts="-m $base..HEAD" .
}

# Builds each kustomization and each chart, and checks them against the schemas, plus the Flux entry points, which no kustomization
# lists. Skipped: Secrets, whose `sops` block is in no schema (Flux removes it), and the CRDs shipped by Flux. The
# cluster gate checks both.
manifests() {
    local dirs dir release chart entrypoints
    check() {
        kubeconform -strict -summary -kubernetes-version "$k8s_version" -skip Secret,CustomResourceDefinition \
            -schema-location default \
            -schema-location "$crds/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" "$@"
    }

    dirs=$(git ls-files '*kustomization.yaml' | xargs -n1 dirname) || return 1
    while IFS= read -r dir; do
        echo "== $dir"
        kubectl kustomize "$dir" >"$logs/build.yaml" || return 1
        check "$logs/build.yaml" || return 1
    done <<<"$dirs"

    # The charts of this repository, with the values of each release: a HelmRelease hides what its chart renders.
    # `kubectl patch --local` only turns the YAML into JSON, without a cluster
    git ls-files ':(glob)apps/*/helmrelease.yaml' >"$logs/releases" || return 1
    while IFS= read -r release; do
        [[ -n $release ]] || continue
        echo "== $release"
        kubectl patch --local --type merge -p '{}' -f "$release" -o json >"$logs/release.json" || return 1
        jq .spec.values "$logs/release.json" >"$logs/values.json" || return 1
        chart=$(jq -r .spec.chart.spec.chart "$logs/release.json") || return 1
        helm lint --strict --quiet "$chart" -f "$logs/values.json" || return 1
        helm template "$(jq -r .metadata.name "$logs/release.json")" "$chart" -f "$logs/values.json" \
            -n "$(jq -r .metadata.namespace "$logs/release.json")" >"$logs/build.yaml" || return 1
        check "$logs/build.yaml" || return 1
    done <"$logs/releases"

    echo "== clusters"
    git ls-files ':(glob)clusters/*/*.yaml' >"$logs/entrypoints" || return 1
    mapfile -t entrypoints <"$logs/entrypoints"
    check "${entrypoints[@]}"
}

# The OpenTofu files, without the state: no token, no access to R2 or Hetzner. Its own data directory, so the one of a
# real `tofu init` (tofu/.terraform) is left alone
tofu_valid() {
    # `--git-dir` may be relative to the root, and -chdir moves away from it
    local -x TF_DATA_DIR
    TF_DATA_DIR=$(realpath "$logs")/tofu-data
    tofu -chdir=tofu fmt -check -diff &&
        tofu -chdir=tofu init -backend=false -input=false -lockfile=readonly &&
        tofu -chdir=tofu validate
}

# What Flux would apply, submitted to the local cluster as a dry-run: the CRDs and the admission webhooks answer. A
# difference (exit code 1) is the change under review; an error fails: above 1, or 1 with a line in `✗` (wrong usage).
cluster() {
    local output code
    output=$(flux --context k3d-museflow-local diff kustomization flux-system --path clusters/local \
        --recursive --local-sources GitRepository/flux-system/flux-system=. --progress-bar=false 2>&1)
    code=$?
    echo "$output"
    [[ $code -eq 0 ]] && return 0
    [[ $code -eq 1 ]] && ! grep -q '^✗' <<<"$output" && return 0
    echo "Is the cluster up (make cluster-up)? A resource whose namespace or CRD is new in this change needs the branch"
    echo "applied on the cluster first: see Known gaps in docs/local-cluster.md."
    return "$code"
}

gate committed committed
gate shell shell
gate sops sops_encrypted
gate leaks leaks
gate manifests manifests
gate tofu tofu_valid
if [[ $ci == true ]]; then
    echo "CI GATES PASSED (cluster not run)"
    exit 0
fi
gate cluster cluster

echo "ALL GATES PASSED"
