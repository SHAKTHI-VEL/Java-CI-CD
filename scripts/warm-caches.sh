#!/usr/bin/env bash
# Pre-populates the node-local Trivy database cache on every worker, so no build pays the cold-start
# cost (~1 GB of vulnerability databases, which can exceed Trivy's default timeout on a slow link).
# The caches are hostPath volumes shared with the Jenkins agent pods (see helm-values/jenkins.yaml).
set -euo pipefail

CLUSTER="${CLUSTER:-cicd}"
K="kubectl --context kind-${CLUSTER}"
NS="jenkins"

for node in $($K get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}'); do
  pod="trivy-warm-${node}"
  echo "warming Trivy cache on ${node}"
  $K -n "$NS" delete pod "$pod" --ignore-not-found --wait=true >/dev/null
  $K -n "$NS" run "$pod" --restart=Never --image=aquasec/trivy:latest \
    --overrides="$(cat <<JSON
{"spec":{"nodeName":"${node}","restartPolicy":"Never",
 "volumes":[{"name":"cache","hostPath":{"path":"/var/cache/jenkins/trivy","type":"DirectoryOrCreate"}}],
 "containers":[{"name":"${pod}","image":"aquasec/trivy:latest",
   "command":["sh","-c","trivy image --download-db-only --no-progress && trivy image --download-java-db-only --no-progress"],
   "volumeMounts":[{"name":"cache","mountPath":"/root/.cache/trivy"}]}]}}
JSON
)" >/dev/null
done

for node in $($K get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[*].metadata.name}'); do
  pod="trivy-warm-${node}"
  $K -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded "pod/${pod}" --timeout=30m
  $K -n "$NS" delete pod "$pod" --wait=false >/dev/null
  echo "cache warm on ${node}"
done
