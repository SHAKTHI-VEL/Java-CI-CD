# Java CI/CD on Kubernetes: from commit to zero-downtime release

A complete delivery platform running on a local Kubernetes cluster. Every push to a Spring Boot service
is tested, statically analysed, built for **amd64 and arm64**, vulnerability-scanned, load-tested on a
live preview environment, and promoted with a **blue/green** switch only if every gate passes. A change
that fails any gate never reaches users.

It is built to be lifted onto AWS EKS next, for a like-for-like **Graviton (arm64) vs x86** performance
comparison (see [Roadmap](#roadmap)).

![Grafana during a blue/green release: two image versions side by side while JMeter loads the preview](docs/images/grafana-during-release.png)

*The Grafana dashboard during a real release. The preview (new image) is taking JMeter load while the live
version keeps serving; the rollout phase panel records Completed → Paused → Progressing.*

## At a glance

- **Four automated gates stand between a commit and production**: unit tests and a SonarQube quality gate,
  a Trivy scan of both architectures, and a JMeter load test (error rate < 1 %, p95 < 500 ms) against the
  preview.
- **Zero-downtime promotion, measured**: 166 requests sent while the live service was switched to a new
  version, none failed, and clients saw exactly one version change.
- **Bad changes are rejected, with evidence**: three deliberately broken commits (a vulnerable dependency,
  untested code, a latency regression) were each stopped at the right gate while the live version never
  changed. See [Proof it works](#proof-it-works).
- **Scales by construction**: the Jenkins controller runs no builds. Each build is an ephemeral pod with
  its own Maven, Trivy, kubectl and JMeter containers, capped at 10 concurrent builds.
- **GitOps end to end**: the pipeline commits the new image tag; Argo CD deploys it. The Grafana
  dashboard and Prometheus scrape config live in Git and are deployed the same way.
- **Reproducible images**: built with Jib, so identical source gives a byte-identical image (three
  different release tags in Harbor share one digest).

## How a change flows

```mermaid
flowchart LR
    A[Push to main] --> B{app/ or Jenkinsfile<br/>changed?}
    B -- no --> Z[Build marked NOT_BUILT]
    B -- yes --> C[Unit tests<br/>+ coverage]
    C --> D[SonarQube analysis<br/>+ quality gate]
    D --> E[Build amd64 + arm64<br/>images with Jib]
    E --> F[Trivy scan<br/>both images]
    F --> G[Push multi-arch<br/>image to Harbor]
    G --> H[Commit new tag<br/>to deploy/]
    H --> I[Argo CD creates<br/>green preview]
    I --> J[JMeter load test<br/>on the preview]
    J -- pass --> K[Promote:<br/>green goes live]
    J -- fail --> L[Abort: blue<br/>keeps serving]
```

| Stage | What it protects against |
|---|---|
| Change guard | Wasted builds. Manifest-only commits, including the pipeline's own tag commits, are skipped |
| Unit tests + JaCoCo | Functional regressions |
| SonarQube quality gate | Untested new code (≥ 80 % coverage), new issues, duplication |
| Jib build, amd64 + arm64 | Architecture-specific breakage, found before the Graviton phase |
| Trivy (HIGH/CRITICAL, fixable) | Known vulnerabilities. Images are scanned **before** the push, so a vulnerable image never enters the registry |
| Preview + JMeter | Performance regressions, tested on the exact image about to go live |
| Promote / abort | Releasing something that failed. Abort leaves the previous version untouched |

## Architecture

```mermaid
flowchart TB
    GH[(GitHub<br/>private repo)]
    subgraph kind["kind cluster (1 control plane + 2 workers)"]
        direction TB
        J[Jenkins controller] -->|spawns| AG["Agent pod per build<br/>maven · trivy · kubectl · jmeter"]
        AG --> SQ[SonarQube<br/>+ PostgreSQL]
        AG --> H[(Harbor registry)]
        AG -->|commits tag| GH
        ACD[Argo CD] -->|syncs deploy/| APP
        subgraph APP["demo namespace"]
            R[Argo Rollouts<br/>blue/green] --> BLUE[active Service]
            R --> GREEN[preview Service]
        end
        H -->|pull| APP
        PROM[Prometheus] -->|scrapes both versions| APP
        GRAF[Grafana] --> PROM
    end
    GH -. polled every ~5 min .-> J
    GH -. polled .-> ACD
```

| Component | Role |
|---|---|
| Jenkins (Kubernetes plugin) | Orchestrates the pipeline; one ephemeral pod per build |
| SonarQube Community + PostgreSQL | Static analysis and quality gate, wired back through a webhook |
| Harbor | Private registry holding the multi-arch images |
| Argo CD | Keeps the cluster in sync with `deploy/` in Git |
| Argo Rollouts | Blue/green strategy with a paused preview and manual-or-pipeline promotion |
| Prometheus + Grafana | Metrics for the app (both versions) and for the rollout itself |
| Spring Boot 4 / Java 21 | Sample service with a CPU-bound endpoint for meaningful benchmarks |

## Screenshots

### Pipeline: Jenkins
Stage timings, test and coverage trends, and the build history. Red builds are #8 (a missing permission I
fixed) and #11 (the injected latency regression); grey ones are skipped manifest-only commits. The dip in the
coverage trend at #3 is the untested-code commit being caught.

![Jenkins pipeline stage view](docs/images/jenkins-pipeline.png)

### Release: Argo Rollouts
Mid-release: revision 9 is the preview, revision 8 is live, the rollout is paused for the load test, and
**Promote** is available by hand as well as from the pipeline.

![Argo Rollouts showing a paused blue/green release](docs/images/argo-rollouts-preview.png)

### Deployment state: Argo CD
Everything the app needs (Rollout, both Services, both Ingresses, PodMonitor, the Grafana dashboard) is
synced from Git and healthy.

![Argo CD application tree](docs/images/argocd-app.png)

### Registry: Harbor
Each release tag is one **image index** that holds both architectures. Only `linux/amd64` runs on kind;
the `linux/arm64` image is built and scanned on every commit, ready for the Graviton phase.

![Harbor image index with linux/amd64 and linux/arm64 children](docs/images/harbor-multiarch.png)

Because Jib builds are reproducible, identical source produces an identical image: these eight release
tags, from build 1 to build 21, all resolve to a single digest. (Images are scanned by Trivy in the pipeline
before they are pushed, so Harbor's own scanner columns are not shown.)

![Eight release tags pointing at one image digest](docs/images/harbor-tags.png)

### Quality gate: SonarQube
![SonarQube quality gate passed](docs/images/sonarqube.png)

### Steady state: Grafana
JVM, HTTP, and rollout panels once the release has completed.

![Grafana Spring Boot dashboard](docs/images/grafana-dashboard.png)

## Proof it works

Passing builds prove little. These runs show the gates **stopping** bad changes, taken from real builds in
this repository's history.

| Build | Deliberately broken change | Stopped at | Evidence | Reached users? |
|---|---|---|---|---|
| #2 | Pinned a vulnerable Tomcat | **Trivy** | 14 findings (8 CRITICAL, 6 HIGH); push stage skipped | No |
| #3 | Added an untested class | **Sonar gate** | New-code coverage 44.7 % against the required 80 % | No |
| #11 | Added 800 ms to the heavy endpoint | **JMeter gate** | p95 806 ms against the 500 ms limit; Rollout aborted | No, live version kept serving |

And the happy path, measured:

- **Zero-downtime switch**: continuous requests to the live URL during a promotion: 166 sent, 0 failed,
  one version transition (`1-199b919 → 4-ead14e3`).
- **Load test on a healthy release** (build #9): 21,033 requests, 0 errors, p95 = 5 ms, with 20 concurrent
  users for 60 seconds across two endpoints.
- **Unit tests**: 7 passing; SonarQube new-code coverage 91.7 %.
- **Recovery**: after the failed release, the next good commit replaced the aborted revision and the
  rollout returned to Healthy without manual cleanup.
- **Multi-arch**: Harbor holds each tag as an image index containing both `linux/amd64` and `linux/arm64`;
  only amd64 runs on kind.

End-to-end, a full release takes about **6 minutes** with warm node-local caches (build #21: 6 min 6 s) and
about **11 minutes** cold (build #17: 11 min 25 s). The difference is Maven dependencies (80 s → 26 s) and
Trivy's databases and layer cache (196 s → 2 s); the two image builds (about 2.5 minutes) are the largest
remaining cost. The warm figure assumes unchanged base layers, so a change that alters many layers will
scan more slowly.

## Design decisions

- **Jib instead of Dockerfiles.** No Docker daemon or privileged pod is needed inside the cluster, both
  architectures build from an x86 agent without emulation, and the output is reproducible.
- **Scan before publishing.** Trivy and `crane` cannot talk to a plain-HTTP registry token endpoint, so
  rather than add TLS just to scan, the pipeline builds one tarball per architecture, scans those, and
  pushes only if both are clean. It is also the better security posture.
- **Spring Boot 4 for the sample app.** Boot 3.5 still carried two unfixed CRITICAL `spring-webmvc` CVEs
  at the time of the scan, and the fix only exists in Spring Framework 7. Trivy forced the upgrade.
- **GitOps through the same repo.** `deploy/` holds the manifests and the pipeline commits the tag there.
  Simple to run; a separate manifests repo would be cleaner at scale.
- **Gate in the pipeline, not in the cluster.** The load test runs from the Jenkins agent against the
  preview Service, so the verdict, the HTML report and the promote/abort decision live in one place.
- **Least privilege for the pipeline.** Agents may read Rollouts and patch only their status, refresh one
  Argo CD application, and cannot read secrets or change specs. The write-capable GitHub token is used by
  a single stage.
- **Polling, not webhooks.** A laptop cluster has no inbound address, so Jenkins polls about every five
  minutes. It is the first thing I would change in a shared environment.

## Problems I hit and fixed

The interesting failures were in the pipeline's own logic, not in the tools.

- **Rebuild loops, twice.** Jenkins polling uses `git ls-remote`, which cannot filter by path, so my
  "ignore `deploy/`" rule did nothing and the pipeline's own tag commit retriggered a build. I moved the
  decision into the Jenkinsfile. That first version compared against the last *successful* build, so a
  failed release retriggered itself indefinitely; it now compares against the previous build's commit.
- **A promote that silently lacked permission.** `kubectl patch --subresource` needs `get` as well as
  `patch`; the failure only appeared on the first real promotion.
- **Concurrent builds after a config reload**, which could have raced two deploy commits. Found, stopped,
  and documented in the runbook.
- **Cold caches.** A build landed on a node with an empty Trivy cache and timed out downloading ~1 GB of
  databases. Fixed with a longer timeout, one scan per image instead of two, and a warm-up script.
- **Grafana OOM-killed on start-up** and a blank error-rate panel when there were no errors (a division by
  an empty series). Both fixed and verified by running every panel's query against live traffic.

## Run it yourself

You need Docker, `kind`, `kubectl` and `helm`, about 16 GB of RAM for Docker, and a private GitHub repo
with two fine-grained tokens. The full ordered procedure, including the manual bootstrap steps
(Harbor robot account, SonarQube token and webhook, Kubernetes secrets), is in
**[docs/RUNBOOK.md](docs/RUNBOOK.md)**.

```bash
make cluster-up harbor-up sonarqube-up argo-up     # platform
# create the Harbor robot account, Sonar token/webhook and the four secrets (runbook §2)
make jenkins-up jenkins-rbac warm-caches           # CI
make argocd-app monitoring-up                      # delivery + observability
```

Add the `*.local` names to `/etc/hosts` (the runbook has the line), then open
`jenkins.local`, `argocd.local`, `rollouts.local`, `grafana.local`, `sonar.local` and `harbor.local`.
The app is at `demo.local` (live) and `demo-preview.local` (preview).

## Repository layout

```
Jenkinsfile              the pipeline
app/                     Spring Boot 4 sample service (Jib config in pom.xml)
deploy/demo/             Rollout, Services, Ingresses, PodMonitor, Grafana dashboard (synced by Argo CD)
deploy/argocd/           Argo CD Application
helm-values/             Jenkins, SonarQube, Harbor, Argo CD/Rollouts, kube-prometheus-stack
manifests/               SonarQube PostgreSQL, pipeline RBAC
jmeter/                  load-test plan
scripts/                 threshold checker, Harbor name wiring, cache warm-up
kind/                    cluster definition
docs/                    runbook and screenshots
```

## Roadmap

**Phase 2 (planned, not yet built): Graviton vs x86 on EKS.** The pipeline already produces an arm64 image
for every commit, so the comparison needs infrastructure rather than new build work:

1. EKS with two managed node groups of the same size (x86 and Graviton) and node autoscaling.
2. Port the platform, with native arm64 build agents on the Graviton nodes.
3. Run an identical Rollout and the same JMeter profile on each architecture, repeated for variance.
4. Compare throughput, p50/p95/p99 latency, CPU, start-up time and cost per million requests, using the
   Grafana dashboard already in this repo.

**Hardening I would do next**: webhooks instead of polling, TLS, image signing and Harbor-side scanning, an
external secret store, a separate GitOps repository, and shared build caches in place of node-local ones.

## Known limitations

This is a single-developer lab on a laptop. Credentials in `helm-values/` are local-only defaults, there is
no TLS, the caches are node-local, and a clean rebuild from an empty machine in one pass has not been
rehearsed (the runbook lists the steps in the order they were actually run).

---

Built by SHAKTHI-VEL.
