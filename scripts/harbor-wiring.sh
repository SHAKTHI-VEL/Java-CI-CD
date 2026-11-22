#!/usr/bin/env bash
# Makes http://harbor.local work from pods, kind nodes (containerd) and, optionally, the host.
# Idempotent. Pins the kube context so it can never touch another cluster.
set -euo pipefail

CLUSTER="${CLUSTER:-cicd}"
CTX="kind-${CLUSTER}"
HOST="harbor.local"
K="kubectl --context ${CTX}"

ingress_ip="$($K -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.clusterIP}')"

# 1) Pods: CoreDNS rewrites harbor.local to the ingress controller service.
corefile="$($K -n kube-system get cm coredns -o jsonpath='{.data.Corefile}')"
if ! grep -q "rewrite name ${HOST}" <<<"$corefile"; then
  patched="$(sed "0,/^\s*ready/s//    ready\n    rewrite name ${HOST} ingress-nginx-controller.ingress-nginx.svc.cluster.local/" <<<"$corefile")"
  $K -n kube-system create cm coredns --from-literal=Corefile="$patched" --dry-run=client -o yaml \
    | $K -n kube-system apply -f -
  $K -n kube-system rollout restart deploy/coredns
  $K -n kube-system rollout status deploy/coredns --timeout=60s
fi

# 2) Nodes: hosts entry + containerd registry config (plain HTTP).
for node in $(kind get nodes --name "${CLUSTER}"); do
  docker exec "$node" sh -c "
    grep -v ' ${HOST}\$' /etc/hosts > /tmp/hosts.new; echo '${ingress_ip} ${HOST}' >> /tmp/hosts.new; cat /tmp/hosts.new > /etc/hosts
    mkdir -p /etc/containerd/certs.d/${HOST}
    cat > /etc/containerd/certs.d/${HOST}/hosts.toml <<TOML
server = \"http://${HOST}\"
[host.\"http://${HOST}\"]
  capabilities = [\"pull\", \"resolve\", \"push\"]
TOML
    grep -q 'certs.d' /etc/containerd/config.toml || {
      printf '\n[plugins.\"io.containerd.grpc.v1.cri\".registry]\n  config_path = \"/etc/containerd/certs.d\"\n' >> /etc/containerd/config.toml
      systemctl restart containerd
    }"
done
echo "Done. For browser/CLI access from the host: echo '127.0.0.1 ${HOST}' | sudo tee -a /etc/hosts"
