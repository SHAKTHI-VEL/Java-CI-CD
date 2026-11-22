// CI pipeline: test -> static analysis -> build both architectures -> scan -> push.
// Runs in an ephemeral Kubernetes agent pod (label "cicd"; template defined in helm-values/jenkins.yaml).
pipeline {
  agent { label 'cicd' }

  options {
    timestamps()
    timeout(time: 45, unit: 'MINUTES')
    disableConcurrentBuilds(abortPrevious: true)
  }

  environment {
    REGISTRY   = 'harbor.local'
    IMAGE_REPO = 'harbor.local/library/demo'
    // Jib needs these to talk to Harbor, which serves plain HTTP on kind.
    JIB_HTTP   = '-Djib.allowInsecureRegistries=true -DsendCredentialsOverHttp=true'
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
          def base = env.GIT_PREVIOUS_SUCCESSFUL_COMMIT ?: 'HEAD~1'
          def changed = sh(returnStdout: true, script: "git diff --name-only ${base} HEAD || true").trim()
          def relevant = changed.readLines().any { it.startsWith('app/') || it == 'Jenkinsfile' }
          // An empty diff means a manual re-run of an already-built commit: build it.
          env.SKIP_CI = (changed && !relevant) ? 'true' : 'false'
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
              sh '''
                for arch in amd64 arm64; do
                  trivy image --input app/target/image-${arch}.tar \
                    --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
                    --format json --output trivy-${arch}.json
                  trivy image --input app/target/image-${arch}.tar \
                    --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
                    --exit-code 1 --no-progress
                done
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
      }
    }
  }
}
