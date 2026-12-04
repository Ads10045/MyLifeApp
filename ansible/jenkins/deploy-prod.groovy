// Pipeline Deploy PROD (mono-service) — mylifeapp (local / colima)
pipeline {
    agent {
        node {
            label ''
            customWorkspace '/Users/younessabach/.jenkins/workspace/mylifeapp/deploy-prod'
        }
    }

    parameters {
        string(name: 'APPLICATION_VERSION', defaultValue: '1.0.0-SNAPSHOT', description: 'Version de l\'application à déployer (format XX.YY.ZZ, XX.YY.ZZ-SNAPSHOT ou latest).')
        string(name: 'CHART_VERSION', defaultValue: '', description: 'Version de chart à déployer. Laisser vide pour utiliser la dernière version du chart dans ansible/helm/helm-main.')
        string(name: 'BEHAVIOURS', defaultValue: '', description: 'Comportements Helm séparés par un espace : no-force-redeploy-pod, uninstall-existing-chart, debug, dry-run')
    }

    environment {
        PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${env.PATH}"
        APP_NAME = 'mylifeapp'
        TARGET_ENV = 'prod'
        TARGET_MODE = 'local'
        CLOUD_PROVIDER = 'colima'
        REGISTRY_TYPE = 'local'
        PUSH_IMAGES = 'false'
        IMAGE_REPO = 'mylifeapp'
        FRONTEND_PORT = '30088'
        TARGET_DOMAIN = ''
        ANSIBLE_GIT_URL = 'https://github.com/Ads10045/MyLifeApp.git'
        ANSIBLE_GIT_BRANCH = 'main'
        ANSIBLE_SUBDIR = 'ansible'
        ANSIBLE_LOCAL_DIR = '/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp/ansible'
        KUBECONFIG = '/Users/younessabach/.kube/config'
    }

    stages {
        stage('Prerequisites') {
            steps {
                script {
                    def ver = params.APPLICATION_VERSION?.trim()
                    if (!ver || !(ver ==~ /^(\d+\.\d+\.\d+(-SNAPSHOT)?|latest)$/)) {
                        error("Format APPLICATION_VERSION invalide ('${ver}'). Attendu : XX.YY.ZZ, XX.YY.ZZ-SNAPSHOT ou latest.")
                    }
                    env.RESOLVED_VERSION = ver
                    currentBuild.displayName = "#${env.BUILD_NUMBER} ${ver} (${env.TARGET_ENV.toUpperCase()} / ${env.CLOUD_PROVIDER})"
                }
                sh '''
                    if [ "${TARGET_MODE}" = "local" ] && [ -S "/Users/younessabach/.colima/default/docker.sock" ]; then
                        export DOCKER_HOST="unix:///Users/younessabach/.colima/default/docker.sock"
                    fi
                    if [ -x "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh" ]; then
                        bash "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh" --skip-docker-login
                    else
                        kubectl get nodes
                    fi
                '''
            }
        }

        stage('Promotion') {
            steps {
                sh '''
                    if [ "${PUSH_IMAGES}" = "true" ]; then
                        echo "📦 Registre distant (${REGISTRY_TYPE}) — Utilisation de l'image ${IMAGE_REPO}:${RESOLVED_VERSION}"
                        exit 0
                    fi
                    if [ -S "/Users/younessabach/.colima/default/docker.sock" ]; then
                        export DOCKER_HOST="unix:///Users/younessabach/.colima/default/docker.sock"
                    fi
                    IMG="${IMAGE_REPO}:${RESOLVED_VERSION}"
                    if ! docker image inspect "${IMG}" >/dev/null 2>&1; then
                        if docker image inspect "${IMAGE_REPO}:latest" >/dev/null 2>&1; then
                            echo "Tagging ${IMAGE_REPO}:latest -> ${IMG}"
                            docker tag "${IMAGE_REPO}:latest" "${IMG}"
                        else
                            echo "ERREUR: Image ${IMG} introuvable. Lancez d'abord ${APP_NAME}-build-release-deploy-pipeline."
                            exit 1
                        fi
                    fi
                    docker images | grep "${APP_NAME}" || true
                '''
            }
        }

        stage('Checkout and Deploy') {
            steps {
                script {
                    def ansibleOnline = sh(
                        script: "GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --heads '${env.ANSIBLE_GIT_URL}' '${env.ANSIBLE_GIT_BRANCH}' >/dev/null 2>&1",
                        returnStatus: true
                    ) == 0

                    if (ansibleOnline) {
                        echo "✅ Connexion Git OK — Checkout config Ansible depuis ${env.ANSIBLE_GIT_URL} (${env.ANSIBLE_GIT_BRANCH})"
                        def cloneBase = "${env.WORKSPACE}/ansible-config"
                        sh """
                            rm -rf "${cloneBase}"
                            GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch "${env.ANSIBLE_GIT_BRANCH}" "${env.ANSIBLE_GIT_URL}" "${cloneBase}"
                        """
                        env.ACTIVE_ANSIBLE_DIR = env.ANSIBLE_SUBDIR ? "${cloneBase}/${env.ANSIBLE_SUBDIR}" : cloneBase
                    } else {
                        echo "⚠️ Pas de connexion Git (${env.ANSIBLE_GIT_URL}) — bascule automatique en LOCAL (${env.ANSIBLE_LOCAL_DIR})"
                        env.ACTIVE_ANSIBLE_DIR = env.ANSIBLE_LOCAL_DIR
                    }
                }
                sh '''
                    if command -v ansible-playbook >/dev/null 2>&1; then
                        ansible-playbook "${ACTIVE_ANSIBLE_DIR}/playbooks/deploy-helm.yml" \
                            -e "app=${APP_NAME}" \
                            -e "env=${TARGET_ENV}" \
                            -e "app_version=${RESOLVED_VERSION}" \
                            -e "chart_version=${CHART_VERSION}" \
                            -e "behaviours=${BEHAVIOURS}" \
                            -e "skip_cloud_connect=true" \
                            -e "ansible_git_url=${ANSIBLE_GIT_URL}" \
                            -e "ansible_git_branch=${ANSIBLE_GIT_BRANCH}" \
                            -e "ansible_local_dir=${ACTIVE_ANSIBLE_DIR}"
                    else
                        SKIP_CLOUD_CONNECT=true USE_LOCAL_ONLY=true ANSIBLE_LOCAL_DIR="${ACTIVE_ANSIBLE_DIR}" \
                        bash "${ACTIVE_ANSIBLE_DIR}/scripts/deploy-helm.sh" \
                            "${APP_NAME}" "${TARGET_ENV}" "${RESOLVED_VERSION}" "${CHART_VERSION}" "${BEHAVIOURS}"
                    fi
                '''
            }
        }

        stage('Run test') {
            when {
                expression { !(" ${params.BEHAVIOURS} ".contains(' dry-run ')) }
            }
            steps {
                sh '''
                    NS="${APP_NAME}-${TARGET_ENV}"
                    kubectl get pods,svc,ingress -n "${NS}"
                    if [ "${TARGET_MODE}" = "local" ]; then
                        curl -sf -o /dev/null -w "App (${TARGET_ENV}) HTTP %{http_code}\\n" "http://127.0.0.1:${FRONTEND_PORT}/"
                    else
                        if [ -n "${TARGET_DOMAIN}" ]; then
                            echo "🌐 Endpoint Ingress (${CLOUD_PROVIDER}) : https://${TARGET_DOMAIN}"
                            curl -skf -o /dev/null -w "HTTPS Check: %{http_code}\\n" "https://${TARGET_DOMAIN}/" || echo "ℹ️ DNS/TLS non encore propagé."
                        else
                            EXT_EP="$(kubectl get svc "${APP_NAME}" -n "${NS}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
                            echo "🌐 Endpoint LoadBalancer (${CLOUD_PROVIDER}) : ${EXT_EP:-en cours d attribution}"
                        fi
                    fi
                '''
            }
        }
    }

    post {
        success {
            echo "✅ ${env.APP_NAME} (${env.RESOLVED_VERSION}) déployée sur ${env.TARGET_ENV.toUpperCase()} (${env.CLOUD_PROVIDER})"
        }
        failure {
            echo "❌ Échec du déploiement ${env.APP_NAME} sur ${env.TARGET_ENV.toUpperCase()}"
        }
    }
}
