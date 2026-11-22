# Java CI/CD on Kubernetes (kind)

Jenkins, SonarQube, Harbor and Argo on a local kind cluster, with a sample Spring Boot app in `app/`.

## Jenkins access to the private GitHub repo

Create a fine-grained personal access token (Repository access: only `Java-CI-CD`,
permission: Contents = Read-only), then store it as a secret **before** upgrading Jenkins:

    kubectl --context kind-cicd -n jenkins create secret generic github-pat \
      --from-literal=username=SHAKTHI-VEL --from-literal=password='<token>'
    make jenkins-up

## Make targets
`cluster-up`, `harbor-up`, `jenkins-up`, `sonarqube-up`, `cluster-down`.
