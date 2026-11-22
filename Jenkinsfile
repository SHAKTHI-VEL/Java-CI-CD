// CI pipeline: test -> static analysis -> build both architectures -> scan -> push.
// Runs in an ephemeral Kubernetes agent pod (label "cicd"; template defined in helm-values/jenkins.yaml).
pipeline {
  agent { label 'cicd' }

  parameters {
    booleanParam(name: 'FORCE_BUILD', defaultValue: false,
                 description: 'Run the full pipeline even when only non-app files changed')
  }

  options {
    timestamps()
    timeout(time: 45, unit: 'MINUTES')
    // Queue, don't abort: this pipeline's own deploy/ commit triggers a (skipped) build while it is
    // still running, and aborting the running one would kill it mid load test.
    disableConcurrentBuilds()
  }

  environment {
    REGISTRY   = 'harbor.local'
    IMAGE_REPO = 'harbor.local/library/demo'
    // Jib needs these to talk to Harbor, which serves plain HTTP on kind.
    JIB_HTTP   = '-Djib.allowInsecureRegistries=true -DsendCredentialsOverHttp=true'
    PREVIEW_HOST = 'demo-preview.demo.svc.cluster.local'
    ACTIVE_HOST  = 'demo-active.demo.svc.cluster.local'
    // Load-test gate: both must hold on the preview (new) version before it is promoted.
    MAX_ERROR_PCT = '1'
    MAX_P95_MS    = '500'
  }

  stages {
    stage('Prepare') {
      steps {
        script {
          env.GIT_SHORT = sh(returnStdout: true, script: 'git rev-parse --short=7 HEAD').trim()
          env.IMAGE_TAG = "${env.BUILD_NUMBER}-${env.GIT_SHORT}"

          // Git polling is ls-remote only, so it cannot filter by path. Decide here instead:
          // only app/ or the Jenkinsfile changing justifies a build; manifests, Helm values and
          // docs must not rebuild (or loop on the pipeline's own deploy/ commits).
          // Compare with the previous build's commit whatever its result. Using the last *successful*
          // build would re-run a failed commit whenever the pipeline's own deploy/ commit lands,
          // looping forever until something passes.
          def base = env.GIT_PREVIOUS_COMMIT ?: 'HEAD~1'
          echo "Change detection base: ${base}"
          def changed = sh(returnStdout: true, script: "git diff --name-only ${base} HEAD || true").trim()
          def relevant = changed.readLines().any { it.startsWith('app/') || it == 'Jenkinsfile' }
          // An empty diff means a manual re-run of an already-built commit: build it.
          env.SKIP_CI = (!params.FORCE_BUILD && changed && !relevant) ? 'true' : 'false'
          if (env.SKIP_CI == 'true') {
            currentBuild.result = 'NOT_BUILT'
            currentBuild.description = 'No app or pipeline changes, build skipped'
          }
        }
        echo "Image tag: ${env.IMAGE_TAG}"
      }
    }

    stage('CI') {
      when { expression { env.SKIP_CI != 'true' } }
      stages {
        stage('Build & unit test') {
          steps {
            container('maven') {
              dir('app') { sh 'mvn -B verify' }
            }
          }
          post {
            always {
              junit allowEmptyResults: true, testResults: 'app/target/surefire-reports/*.xml'
              recordCoverage tools: [[parser: 'JACOCO', pattern: 'app/target/site/jacoco/jacoco.xml']]
            }
          }
        }

        stage('SonarQube analysis') {
          steps {
            container('maven') {
              dir('app') {
                withSonarQubeEnv('sonarqube') {
                  sh 'mvn -B -DskipTests org.sonarsource.scanner.maven:sonar-maven-plugin:sonar -Dsonar.projectKey=demo -Dsonar.projectName=demo'
                }
              }
            }
          }
        }

        stage('Quality gate') {
          steps {
            // SonarQube calls back through the webhook configured in M4.
            timeout(time: 10, unit: 'MINUTES') { waitForQualityGate abortPipeline: true }
          }
        }

        // Build one tarball per architecture first so nothing vulnerable ever reaches Harbor.
        stage('Build images (amd64, arm64)') {
          steps {
            container('maven') {
              dir('app') {
                sh '''
                  for arch in amd64 arm64; do
                    mvn -B -q -DskipTests compile com.google.cloud.tools:jib-maven-plugin:3.4.5:buildTar \
                      -Djib.from.platforms=linux/${arch} \
                      -Djib.outputPaths.tar=target/image-${arch}.tar \
                      -Dimage.repo=${IMAGE_REPO} -Dimage.tag=${IMAGE_TAG}-${arch}
                  done
                '''
              }
            }
          }
        }

        stage('Trivy scan') {
          steps {
            container('trivy') {
              // One scan per architecture; the readable table is rendered from the JSON report.
              // Generous timeout: a node with a cold cache must fetch ~1 GB of vulnerability databases.
              sh '''
                rc=0
                for arch in amd64 arm64; do
                  trivy image --input app/target/image-${arch}.tar \
                    --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
                    --timeout 20m --no-progress --exit-code 1 \
                    --format json --output trivy-${arch}.json || rc=1
                  trivy convert --format table trivy-${arch}.json
                done
                exit $rc
              '''
            }
          }
          post { always { archiveArtifacts artifacts: 'trivy-*.json', allowEmptyArchive: true } }
        }

        stage('Push multi-arch image') {
          steps {
            container('maven') {
              withCredentials([usernamePassword(credentialsId: 'harbor-robot', usernameVariable: 'HARBOR_USER', passwordVariable: 'HARBOR_PASS')]) {
                dir('app') {
                  // Single manifest list (amd64 + arm64) so one tag serves kind today and Graviton later.
                  sh '''
                    mvn -B -q -DskipTests compile com.google.cloud.tools:jib-maven-plugin:3.4.5:build \
                      ${JIB_HTTP} \
                      -Djib.to.auth.username="$HARBOR_USER" -Djib.to.auth.password="$HARBOR_PASS" \
                      -Dimage.repo=${IMAGE_REPO} -Dimage.tag=${IMAGE_TAG}
                  '''
                }
              }
            }
            echo "Pushed ${env.IMAGE_REPO}:${env.IMAGE_TAG}"
          }
        }
        stage('Update deployment manifests') {
          steps {
            // Committing the new tag to deploy/ is what makes Argo CD create the blue-green preview.
            withCredentials([usernamePassword(credentialsId: 'github-write', usernameVariable: 'GH_USER', passwordVariable: 'GH_PASS')]) {
              sh '''
                set +x
                export GIT_TERMINAL_PROMPT=0
                export GIT_ASKPASS="$(mktemp)"
                printf '#!/bin/sh\ncase "$1" in Username*) echo "$GH_USER";; *) echo "$GH_PASS";; esac\n' > "$GIT_ASKPASS"
                chmod +x "$GIT_ASKPASS"
                set -e
                git config user.name  "jenkins-ci"
                git config user.email "jenkins-ci@local"
                git fetch -q origin main
                git checkout -q -B ci-deploy origin/main
                sed -i "s/newTag: .*/newTag: ${IMAGE_TAG}/" deploy/demo/kustomization.yaml
                sed -i '/name: APP_VERSION/{n;s/value: .*/value: "'"${IMAGE_TAG}"'"/}' deploy/demo/rollout.yaml
                git add deploy
                git commit -q -m "ci: deploy demo ${IMAGE_TAG}"
                git push -q origin HEAD:main
                rm -f "$GIT_ASKPASS"
              '''
            }
            script { env.DEPLOYED = 'true' }
          }
        }

        stage('Wait for preview') {
          steps {
            container('kubectl') {
              sh '''
                kubectl -n argocd annotate application demo argocd.argoproj.io/refresh=hard --overwrite
                for i in $(seq 1 60); do
                  v=$(curl -s -m 3 http://${PREVIEW_HOST}/api/hello | grep -o '"version":"[^"]*"' | cut -d'"' -f4 || true)
                  phase=$(kubectl -n demo get rollout demo -o jsonpath='{.status.phase}')
                  echo "preview version=${v:-none} rollout=${phase}"
                  if [ "$v" = "${IMAGE_TAG}" ] && [ "$phase" = "Paused" ]; then exit 0; fi
                  sleep 10
                done
                echo "Preview never served ${IMAGE_TAG}"; exit 1
              '''
            }
          }
        }

        stage('Load test (JMeter)') {
          steps {
            container('jmeter') {
              sh '''
                rm -rf jmeter-out && mkdir -p jmeter-out
                export JVM_ARGS="-Xms128m -Xmx512m"
                jmeter -n -t jmeter/load-test.jmx -l jmeter-out/results.jtl -e -o jmeter-out/report \
                  -Jhost=${PREVIEW_HOST} -Jthreads=20 -Jrampup=10 -Jduration=60
                sh scripts/jmeter-check.sh jmeter-out/results.jtl ${MAX_ERROR_PCT} ${MAX_P95_MS} compute
              '''
            }
          }
          post {
            always {
              archiveArtifacts artifacts: 'jmeter-out/results.jtl', allowEmptyArchive: true
              publishHTML(target: [reportDir: 'jmeter-out/report', reportFiles: 'index.html',
                                   reportName: 'JMeter report', keepAll: true, allowMissing: true, alwaysLinkToLastBuild: true])
            }
          }
        }

        stage('Promote') {
          steps {
            container('kubectl') {
              sh '''
                kubectl -n demo patch rollout demo --subresource=status --type merge -p '{"status":{"pauseConditions":null}}'
                for i in $(seq 1 30); do
                  v=$(curl -s -m 3 http://${ACTIVE_HOST}/api/hello | grep -o '"version":"[^"]*"' | cut -d'"' -f4 || true)
                  echo "active version=${v:-none}"
                  [ "$v" = "${IMAGE_TAG}" ] && exit 0
                  sleep 5
                done
                echo "Promotion did not complete"; exit 1
              '''
            }
            script { env.PROMOTED = 'true' }
          }
        }
      }
    }
  }

  post {
    failure {
      script {
        if (env.DEPLOYED == 'true' && env.PROMOTED != 'true') {
          // The new version failed its gate: keep serving the old one and tear the preview down.
          container('kubectl') {
            sh '''kubectl -n demo patch rollout demo --subresource=status --type merge -p '{"status":{"abort":true}}' || true'''
          }
        }
      }
    }
  }
}
