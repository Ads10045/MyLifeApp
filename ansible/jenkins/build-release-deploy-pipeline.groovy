// Pipeline Build / Release / Deploy centralisé (mono-service) — mylifeapp (local / colima)
// Mode Git prioritaire avec bascule automatique en local si pas de connexion.
pipeline {
    agent {
        node {
            label ''
            customWorkspace '/Users/younessabach/.jenkins/workspace/mylifeapp/build'
        }
    }

    parameters {
        booleanParam(name: 'DEPLOY', defaultValue: true, description: 'Permet de déployer en intégration (INT)')
        string(name: 'NEXT_SNAPSHOT_VERSION', defaultValue: '', description: 'Prochaine version de développement (ex: 1.0.1-SNAPSHOT). Optionnel.')
        string(name: 'CURRENT_RELEASE_VERSION', defaultValue: '1.0.0-SNAPSHOT', description: 'Version à builder/publier (format XX.YY.ZZ ou XX.YY.ZZ-SNAPSHOT).')
        choice(name: 'GIT_BRANCH', choices: ['main'], description: 'Branche Git à utiliser pour le build')
    }

    environment {
        PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${env.PATH}"
        APP_NAME = 'mylifeapp'
        TARGET_MODE = 'local'
        CLOUD_PROVIDER = 'colima'
        REGISTRY_TYPE = 'local'
        PUSH_IMAGES = 'false'
        CONTAINER_REGISTRY = ''
        IMAGE_REPO = 'mylifeapp'
        DOCKER_PLATFORM = ''
        PROJECT_GIT_URL = 'https://github.com/Ads10045/MyLifeApp.git'
        ANSIBLE_GIT_URL = 'https://github.com/Ads10045/MyLifeApp.git'
        ANSIBLE_GIT_BRANCH = 'main'
        ANSIBLE_SUBDIR = 'ansible'
        PROJECT_LOCAL_DIR = '/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp'
        ANSIBLE_LOCAL_DIR = '/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp/ansible'
        KUBECONFIG = '/Users/younessabach/.kube/config'
    }

    stages {
        stage('Check prerequisites') {
            steps {
                script {
                    env.APP_VERSION = params.CURRENT_RELEASE_VERSION?.trim() ?: '1.0.0-SNAPSHOT'
                    currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.APP_VERSION} [${env.CLOUD_PROVIDER}]"
                }
                sh '''
                    if [ "${TARGET_MODE}" = "local" ] && [ -S "/Users/younessabach/.colima/default/docker.sock" ]; then
                        export DOCKER_HOST="unix:///Users/younessabach/.colima/default/docker.sock"
                    fi
                    if [ -x "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh" ]; then
                        bash "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh"
                    else
                        kubectl get nodes
                    fi
                    docker info --format 'Docker {{.ServerVersion}} ({{.OperatingSystem}})'
                    helm version --short
                    python3 --version || true
                '''
            }
        }

        stage('Checkout') {
            steps {
                script {
                    def projectOnline = sh(
                        script: "GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --heads '${env.PROJECT_GIT_URL}' '${params.GIT_BRANCH}' >/dev/null 2>&1",
                        returnStatus: true
                    ) == 0

                    if (projectOnline) {
                        echo "✅ Connexion Git OK — Checkout depuis ${env.PROJECT_GIT_URL} (${params.GIT_BRANCH})"
                        env.ACTIVE_PROJECT_DIR = "${env.WORKSPACE}/src-${env.APP_NAME}"
                        sh """
                            rm -rf "${env.ACTIVE_PROJECT_DIR}"
                            GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch "${params.GIT_BRANCH}" "${env.PROJECT_GIT_URL}" "${env.ACTIVE_PROJECT_DIR}"
                            git -C "${env.ACTIVE_PROJECT_DIR}" log -1 --oneline
                        """
                    } else {
                        echo "⚠️ Pas de connexion Git (${env.PROJECT_GIT_URL}) — bascule automatique en LOCAL (${env.PROJECT_LOCAL_DIR})"
                        env.ACTIVE_PROJECT_DIR = env.PROJECT_LOCAL_DIR
                    }

                    def ansibleOnline = sh(
                        script: "GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --heads '${env.ANSIBLE_GIT_URL}' '${env.ANSIBLE_GIT_BRANCH}' >/dev/null 2>&1",
                        returnStatus: true
                    ) == 0

                    if (ansibleOnline) {
                        echo "✅ Connexion Git Ansible OK — Checkout depuis ${env.ANSIBLE_GIT_URL} (${env.ANSIBLE_GIT_BRANCH})"
                        def cloneBase = "${env.WORKSPACE}/ansible-config"
                        sh """
                            rm -rf "${cloneBase}"
                            GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch "${env.ANSIBLE_GIT_BRANCH}" "${env.ANSIBLE_GIT_URL}" "${cloneBase}"
                        """
                        env.ACTIVE_ANSIBLE_DIR = env.ANSIBLE_SUBDIR ? "${cloneBase}/${env.ANSIBLE_SUBDIR}" : cloneBase
                    } else {
                        echo "⚠️ Pas de connexion Git Ansible (${env.ANSIBLE_GIT_URL}) — bascule automatique en LOCAL (${env.ANSIBLE_LOCAL_DIR})"
                        env.ACTIVE_ANSIBLE_DIR = env.ANSIBLE_LOCAL_DIR
                    }
                }
            }
        }

        stage('Compile') {
            steps {
                sh '''
                    cd "${ACTIVE_PROJECT_DIR}"
                    if [ -f pom.xml ]; then
                        if command -v mvn >/dev/null 2>&1; then
                            mvn -B -DskipTests test-compile
                            echo "✅ Compilation Java Maven OK"
                        else
                            echo "ℹ️ Maven non installé localement — la compilation Java se fera dans le build Docker multi-stage."
                        fi
                    elif [ -f gradlew ]; then
                        ./gradlew compileJava -x test --no-daemon || echo "ℹ️ Compilation Gradle déléguée au build Docker."
                    elif [ -f server.py ]; then
                        python3 -m py_compile server.py
                        echo "✅ Vérification syntaxe Python OK"
                    elif [ -f package.json ]; then
                        node -e "JSON.parse(require('fs').readFileSync('package.json','utf8'))"
                        echo "✅ Vérification package.json (Node/React/Angular/Next.js) OK — build complet dans Docker multi-stage."
                    fi
                '''
            }
        }

        stage('Test') {
            steps {
                sh '''
                    helm lint "${ACTIVE_ANSIBLE_DIR}/helm/helm-main/${APP_NAME}" \
                        -f "${ACTIVE_ANSIBLE_DIR}/helm/helm-int/${APP_NAME}/values-int.yaml" \
                        -f "${ACTIVE_ANSIBLE_DIR}/helm/helm-secret-int/${APP_NAME}/secrets-int.yaml"
                '''
            }
        }

        stage('SonarQube analysis') {
            steps {
                sh '''
                    if curl -sf --max-time 2 http://127.0.0.1:9000/api/server/version >/dev/null 2>&1 \
                       && curl -sf --max-time 2 http://127.0.0.1:9000/api/system/status | grep -q '"status":"UP"' \
                       && command -v sonar-scanner >/dev/null 2>&1; then
                        sonar-scanner -Dsonar.projectKey=${APP_NAME} -Dsonar.sources="${ACTIVE_PROJECT_DIR}" -Dsonar.host.url=http://127.0.0.1:9000 \
                            || echo "⚠️ Analyse SonarQube en avertissement (vérifiez SONAR_TOKEN ou la config SonarQube)."
                    else
                        echo "ℹ️ SonarQube non démarré localement sur :9000 — analyse ignorée proprement."
                    fi
                '''
            }
        }

        stage('Package and Publish') {
            steps {
                sh '''
                    cd "${ACTIVE_PROJECT_DIR}"
                    if [ "${TARGET_MODE}" = "local" ] && [ -S "/Users/younessabach/.colima/default/docker.sock" ]; then
                        export DOCKER_HOST="unix:///Users/younessabach/.colima/default/docker.sock"
                    fi
                    PLATFORM_ARG=""
                    if [ -n "${DOCKER_PLATFORM}" ]; then
                        PLATFORM_ARG="--platform ${DOCKER_PLATFORM}"
                    fi
                    docker build ${PLATFORM_ARG} -t "${IMAGE_REPO}:${APP_VERSION}" -t "${IMAGE_REPO}:latest" .
                    if [ "${PUSH_IMAGES}" = "true" ] && [ -n "${CONTAINER_REGISTRY}" ]; then
                        echo ">>> Push de l'image vers le registre (${REGISTRY_TYPE} -> ${IMAGE_REPO})..."
                        docker push "${IMAGE_REPO}:${APP_VERSION}"
                        docker push "${IMAGE_REPO}:latest"
                    fi
                    docker images | grep "${APP_NAME}" || true
                '''
            }
        }

        stage('Deploy') {
            when {
                expression { params.DEPLOY == true }
            }
            steps {
                build job: 'mylifeapp-deploy-int',
                    parameters: [
                        string(name: 'APPLICATION_VERSION', value: env.APP_VERSION),
                        string(name: 'CHART_VERSION', value: ''),
                        string(name: 'BEHAVIOURS', value: '')
                    ],
                    wait: true
            }
        }
    }

    post {
        success {
            echo "✅ Build & Release ${env.APP_VERSION} (${env.CLOUD_PROVIDER}) terminé avec succès !"
        }
        failure {
            echo "❌ Échec du pipeline build-release-deploy pour ${env.APP_VERSION}"
        }
    }
}
