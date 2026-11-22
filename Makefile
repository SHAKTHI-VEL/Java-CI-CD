CLUSTER ?= cicd
# Always pin the context: this kubeconfig also holds real EKS clusters.
KUBECTL := kubectl --context kind-$(CLUSTER)

.PHONY: cluster-up cluster-down
cluster-up:
	kind create cluster --config kind/kind-config.yaml
	$(KUBECTL) apply -f https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml
	$(KUBECTL) -n ingress-nginx wait --for=condition=ready pod -l app.kubernetes.io/component=controller --timeout=180s

cluster-down:
	kind delete cluster --name $(CLUSTER)

.PHONY: harbor-up
harbor-up:
	helm repo add harbor https://helm.goharbor.io
	helm --kube-context kind-$(CLUSTER) upgrade --install harbor harbor/harbor -n harbor --create-namespace \
		-f helm-values/harbor.yaml --version 1.19.4 --wait --timeout 8m
	./scripts/harbor-wiring.sh

.PHONY: jenkins-up
jenkins-up:
	helm repo add jenkins https://charts.jenkins.io
	helm --kube-context kind-$(CLUSTER) upgrade --install jenkins jenkins/jenkins -n jenkins --create-namespace \
		-f helm-values/jenkins.yaml --version 5.13.3 --timeout 15m

.PHONY: sonarqube-up
sonarqube-up:
	helm repo add sonarqube https://SonarSource.github.io/helm-chart-sonarqube
	kubectl --context kind-$(CLUSTER) create ns sonarqube --dry-run=client -o yaml | kubectl --context kind-$(CLUSTER) apply -f -
	kubectl --context kind-$(CLUSTER) apply -f manifests/sonarqube-postgres.yaml
	helm --kube-context kind-$(CLUSTER) upgrade --install sonarqube sonarqube/sonarqube -n sonarqube \
		-f helm-values/sonarqube.yaml --version 2026.5.1007 --timeout 15m

.PHONY: argocd-app
argocd-app:
	kubectl --context kind-$(CLUSTER) apply -f deploy/argocd/application.yaml

.PHONY: jenkins-rbac
jenkins-rbac:
	kubectl --context kind-$(CLUSTER) apply -f manifests/jenkins-deploy-rbac.yaml

.PHONY: monitoring-up
monitoring-up:
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
	helm --kube-context kind-$(CLUSTER) upgrade --install monitoring prometheus-community/kube-prometheus-stack \
		-n monitoring --create-namespace -f helm-values/kube-prometheus-stack.yaml --version 93.7.0 --timeout 10m
	helm --kube-context kind-$(CLUSTER) upgrade argo-rollouts argo/argo-rollouts -n argo-rollouts \
		-f helm-values/argo-rollouts.yaml --version 2.43.12

.PHONY: warm-caches
warm-caches:
	./scripts/warm-caches.sh

.PHONY: argo-up
argo-up:
	helm repo add argo https://argoproj.github.io/argo-helm
	helm --kube-context kind-$(CLUSTER) upgrade --install argocd argo/argo-cd -n argocd --create-namespace \
		-f helm-values/argocd.yaml --version 10.18.2 --timeout 5m
	helm --kube-context kind-$(CLUSTER) upgrade --install argo-rollouts argo/argo-rollouts -n argo-rollouts --create-namespace \
		-f helm-values/argo-rollouts.yaml --version 2.43.12 --timeout 5m
