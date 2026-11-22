# Runbook

Operational notes for the kind-based CI/CD platform: how to bring it up, how to operate it, and what to
check when something breaks. Everything here was run against the live cluster during development; the
one thing **not** yet verified is a rebuild from an empty machine in a single pass (see
[Known gaps](#known-gaps)).

All `kubectl`/`helm` commands pin `--context kind-cicd`. Keep doing that if your kubeconfig also holds
other clusters.

## 1. Prerequisites

| Need | Notes |
|---|---|
| Docker, `kind`, `kubectl`, `helm` | kind v0.33 / Kubernetes 1.37 were used |
| ~16 GB RAM free for Docker | It ran on 13 GB, but with about 2.5 GB headroom and sluggish builds |
| `fs.inotify.max_user_instances` ≥ 512 | Only if other kind/minikube clusters exist; the default 128 is exhausted quickly. `sudo sysctl -w fs.inotify.max_user_instances=1024` |
| `vm.max_map_count` ≥ 524288 | SonarQube's embedded Elasticsearch. The chart's privileged init container is disabled |
| A private GitHub repo + two fine-grained tokens | One read-only, one read/write (Contents) on that repo only |

## 2. Bring-up order

The order matters: Jenkins mounts secrets at start-up, and those secrets come from Harbor and SonarQube.

```bash
make cluster-up        # 1 control plane + 2 workers, ingress-nginx
make harbor-up         # Harbor + in-cluster/node name resolution for harbor.local
make sonarqube-up      # SonarQube Community Build + its PostgreSQL
make argo-up           # Argo CD + Argo Rollouts
```

Add the host names to `/etc/hosts` so a browser can reach the ingress on `127.0.0.1`:

```
127.0.0.1 jenkins.local harbor.local sonar.local argocd.local rollouts.local grafana.local demo.local demo-preview.local
```

### 2.1 Harbor robot account (push/pull on `library` only)

```bash
curl -s -u admin:<harbor-admin-password> -X POST http://harbor.local/api/v2.0/robots \
  -H 'Content-Type: application/json' -d '{
    "name":"jenkins","duration":-1,"level":"system","disable":false,
    "permissions":[{"kind":"project","namespace":"library","access":[
      {"resource":"repository","action":"push"},{"resource":"repository","action":"pull"},
      {"resource":"artifact","action":"read"},{"resource":"scan","action":"create"}]}]}'
```

The response contains the account name (`robot$jenkins`) and a one-time `secret`.

### 2.2 SonarQube: password, analysis token, webhook

```bash
S=http://sonar.local
curl -s -u admin:admin -X POST $S/api/users/change_password -d login=admin -d previousPassword=admin \
     --data-urlencode "password=<new-admin-password>"
curl -s -u admin:<new-admin-password> -X POST $S/api/user_tokens/generate \
     -d name=jenkins -d type=GLOBAL_ANALYSIS_TOKEN              # returns the token once
curl -s -u admin:<new-admin-password> -X POST $S/api/webhooks/create -d name=jenkins \
     -d url=http://jenkins.jenkins.svc.cluster.local:8080/sonarqube-webhook/
```

`sonar.validateWebhooks=false` (already in `helm-values/sonarqube.yaml`) is required: SonarQube otherwise
refuses to call a private cluster address.

### 2.3 Secrets Jenkins mounts at start-up

Create these **before** `make jenkins-up`; the pod will not start without them.

```bash
kubectl --context kind-cicd create ns jenkins
kubectl --context kind-cicd -n jenkins create secret generic sonar-analysis --from-literal=token='<sonar token>'
kubectl --context kind-cicd -n jenkins create secret generic harbor-robot \
  --from-literal=username='robot$jenkins' --from-literal=password='<robot secret>'
kubectl --context kind-cicd -n jenkins create secret generic github-pat \
  --from-literal=username=<github user> --from-literal=password='<read-only token>'
kubectl --context kind-cicd -n jenkins create secret generic github-write \
  --from-literal=username=<github user> --from-literal=password='<read/write token>'
```

### 2.4 Jenkins, permissions, GitOps, monitoring

```bash
make jenkins-up        # controller + agent pod template (maven, trivy, kubectl, jmeter)
make jenkins-rbac      # narrow rights for agents: read/patch the demo Rollout, refresh one Argo app
make warm-caches       # pre-download Trivy databases on each worker (≈1 GB per node)

# Argo CD needs read access to the repo (same read-only token as Jenkins):
kubectl --context kind-cicd -n argocd create secret generic repo-java-ci-cd \
  --from-literal=type=git --from-literal=url=https://github.com/<user>/<repo>.git \
  --from-literal=username=<github user> --from-literal=password='<read-only token>'
kubectl --context kind-cicd -n argocd label secret repo-java-ci-cd argocd.argoproj.io/secret-type=repository
make argocd-app        # Argo CD Application -> deploy/demo

make monitoring-up     # Prometheus, Grafana, Rollouts metrics
```

The Jenkins job `java-ci-cd` is created from configuration-as-code. If it is missing after a restart,
reload from disk (`POST /reload`, or *Manage Jenkins → Reload Configuration from Disk*).

## 3. Everyday operations

| Task | How |
|---|---|
| Check for new commits now | Job page → *Git Polling Log* → poll, or `POST /job/java-ci-cd/polling` |
| Force a full run when only docs/manifests changed | *Build with Parameters* → `FORCE_BUILD` |
| See the demo app | `http://demo.local/api/hello` (live) and `http://demo-preview.local/api/hello` (preview) |
| Promote a paused preview by hand | `kubectl --context kind-cicd -n demo patch rollout demo --subresource=status --type merge -p '{"status":{"pauseConditions":null}}'` |
| Reject a preview by hand | same command with `-p '{"status":{"abort":true}}'` |
| Demonstrate Jenkins scaling | Run `scale-test` with five different `RUN_ID`s at once and watch `kubectl -n jenkins get pods -w` |
| Tear everything down | `make cluster-down` |

Builds take about 6 minutes with warm node caches and about 11 minutes cold. The release stages
(commit tag → preview → load test → promote) account for roughly two minutes after the image is pushed.

## 4. Troubleshooting

Each of these happened during development.

| Symptom | Cause | Fix |
|---|---|---|
| `kind create cluster` fails: *Too many open files* | inotify instance limit exhausted by other clusters | Raise `fs.inotify.max_user_instances` |
| Jenkins crash-loops on first start | Startup probe killed it while unpacking ~90 plugins | Probe window is already extended in `helm-values/jenkins.yaml`; delete the pod to retry |
| Job `java-ci-cd` missing after a restart | Job written to disk before Jenkins loaded its job list | Reload configuration from disk |
| Two builds start at once after a config reload | The reload recreates the job and drops *disable concurrent builds* until a run re-applies it | Stop the duplicate; the setting returns after the first run |
| Trivy / `crane` fail with *realm scheme "http" not allowed* | Harbor serves plain HTTP on kind and Go registry clients refuse its token realm | The pipeline scans image tarballs before pushing; Jib is given `-DsendCredentialsOverHttp=true` |
| Trivy stage times out (5 min) on one build | That node's Trivy cache was cold (≈1 GB download) | `make warm-caches`; the pipeline also sets `--timeout 20m` |
| A manifest-only commit rebuilds the app | Git polling uses `ls-remote` and cannot filter paths | The Jenkinsfile's first stage marks such builds `NOT_BUILT` |
| A failed build keeps retriggering itself | The change guard compared against the last *successful* build | It now compares against the previous build's commit (`GIT_PREVIOUS_COMMIT`) |
| Promote fails: *cannot get resource rollouts/status* | `kubectl patch --subresource` reads before writing | Role includes `get` on `rollouts/status` |
| Grafana restarts during start-up | 384 MB limit was too small | Limit is 768 MB with longer probes |
| Sonar quality gate never reaches Jenkins | Webhook blocked as a private address | `sonar.validateWebhooks=false` |
| Rollout stuck `Degraded` after a rejected release | The abort is sticky until Git changes | Push a fixed commit; the next release replaces the aborted revision |

## Known gaps

- A **from-scratch rebuild in one pass has not been rehearsed**. The steps above are the ones actually
  run, in order, but they were run incrementally.
- Credentials in `helm-values/` are local-only defaults. Change them before the repo is shared.
- No TLS anywhere (kind, local only).
- Maven and Trivy caches are `hostPath` volumes, so each worker warms its own copy.
