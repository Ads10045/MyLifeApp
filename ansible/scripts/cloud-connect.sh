#!/usr/bin/env bash
# ==============================================================================
# Connecteur Multi-Cloud automatique (Kubernetes + Container Registry)
# Projet : mylifeapp | Mode : local | Cloud : colima
# ==============================================================================
# Usage :
#   ./scripts/cloud-connect.sh                       # Connexion K8s + Docker Registry
#   ./scripts/cloud-connect.sh --skip-docker-login   # Connexion K8s uniquement
#   ./scripts/cloud-connect.sh --check-only          # Vérifie CLIs + accès cluster
#   ./scripts/cloud-connect.sh --create-pull-secret <namespace>
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${CLOUD_ENV_FILE:-${ROOT_DIR}/cloud/cloud-connection.env}"

SKIP_DOCKER_LOGIN="false"
CHECK_ONLY="false"
CREATE_PULL_SECRET_NS=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-docker-login) SKIP_DOCKER_LOGIN="true"; shift ;;
    --check-only)        CHECK_ONLY="true"; shift ;;
    --create-pull-secret) CREATE_PULL_SECRET_NS="${2:?namespace requis}"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      echo "Option inconnue : $1" >&2
      exit 1
      ;;
  esac
done

# Charge les variables de connexion locales (fichier ignoré par Git)
if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

TARGET_MODE="${TARGET_MODE:-local}"
CLOUD_PROVIDER="${CLOUD_PROVIDER:-colima}"
REGISTRY_TYPE="${REGISTRY_TYPE:-local}"
CLOUD_REGION="${CLOUD_REGION:-local}"
CLOUD_CLUSTER="${CLOUD_CLUSTER:-colima}"
CLOUD_RESOURCE_GROUP="${CLOUD_RESOURCE_GROUP:-local}"
KUBE_CONTEXT="${KUBE_CONTEXT:-colima}"
CONTAINER_REGISTRY="${CONTAINER_REGISTRY:-}"
IMAGE_PULL_SECRET="${IMAGE_PULL_SECRET:-}"

require_cli() {
  local bin="$1"
  local install_hint="$2"
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "❌ CLI manquante : '${bin}'" >&2
    echo "   Installation recommandée : ${install_hint}" >&2
    exit 1
  fi
}

echo "============================================================"
echo "  ☁️  Cloud Connect — mylifeapp"
echo "  Mode     : ${TARGET_MODE} | Provider : ${CLOUD_PROVIDER}"
echo "  Cluster  : ${CLOUD_CLUSTER:-auto} | Région : ${CLOUD_REGION:-local}"
echo "  Registry : ${REGISTRY_TYPE}${CONTAINER_REGISTRY:+ (${CONTAINER_REGISTRY})}"
echo "============================================================"

require_cli kubectl "brew install kubernetes-cli"
require_cli helm    "brew install helm"

if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${CHECK_ONLY}" != "true" ]]; then
  require_cli docker "brew install docker"
fi

if [[ "${CHECK_ONLY}" == "true" ]]; then
  echo ">>> Vérification de la connectivité Kubernetes..."
  if [[ -n "${KUBE_CONTEXT}" ]]; then
    kubectl config use-context "${KUBE_CONTEXT}"
  fi
  kubectl cluster-info
  kubectl get nodes
  echo "✅ Connexion cluster OK."
  exit 0
fi

case "${CLOUD_PROVIDER}" in
  colima|local)
    require_cli colima "brew install colima"
    export DOCKER_HOST="${DOCKER_HOST:-unix://${HOME}/.colima/default/docker.sock}"
    colima status >/dev/null 2>&1 || colima start --kubernetes
    kubectl config use-context "${KUBE_CONTEXT:-colima}"
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${REGISTRY_TYPE}" != "local" && -n "${CONTAINER_REGISTRY}" ]]; then
      REG_HOST="${CONTAINER_REGISTRY%%/*}"
      if [[ -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
        echo ">>> Connexion Docker Registry externe (${REGISTRY_TYPE} -> ${REG_HOST})..."
        printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
      else
        echo "ℹ️ Registre externe configuré (${CONTAINER_REGISTRY}) — renseignez REGISTRY_USERNAME et REGISTRY_TOKEN dans cloud/cloud-connection.env si un login est requis."
      fi
    fi
    ;;

  ibm)
    require_cli ibmcloud "curl -fsSL https://clis.cloud.ibm.com/install/osx | sh && ibmcloud plugin install container-service container-registry"
    if [[ -n "${IBMCLOUD_API_KEY:-}" ]]; then
      echo ">>> Authentification IBM Cloud via API Key (région: ${CLOUD_REGION})..."
      ibmcloud login --apikey "${IBMCLOUD_API_KEY}" -r "${CLOUD_REGION}" ${CLOUD_RESOURCE_GROUP:+-g "${CLOUD_RESOURCE_GROUP}"}
    else
      echo ">>> Vérification session IBM Cloud existante (définissez IBMCLOUD_API_KEY dans cloud/cloud-connection.env pour l'auto-login)..."
      ibmcloud target -r "${CLOUD_REGION}" ${CLOUD_RESOURCE_GROUP:+-g "${CLOUD_RESOURCE_GROUP}"}
    fi
    if [[ -n "${CLOUD_CLUSTER}" ]]; then
      echo ">>> Chargement kubeconfig IBM Cloud IKS/OpenShift (${CLOUD_CLUSTER})..."
      ibmcloud ks cluster config --cluster "${CLOUD_CLUSTER}"
    fi
    if [[ -n "${KUBE_CONTEXT}" ]]; then
      kubectl config use-context "${KUBE_CONTEXT}"
    fi
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${REGISTRY_TYPE}" != "local" && -n "${CONTAINER_REGISTRY}" ]]; then
      if [[ "${REGISTRY_TYPE}" == "cloud" ]]; then
        echo ">>> Connexion IBM Container Registry (ICR)..."
        ibmcloud cr region-set "${CLOUD_REGION}" || true
        ibmcloud cr login
      elif [[ -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
        REG_HOST="${CONTAINER_REGISTRY%%/*}"
        echo ">>> Connexion Docker Registry externe (${REGISTRY_TYPE} -> ${REG_HOST})..."
        printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
      fi
    fi
    ;;

  azure)
    require_cli az "brew install azure-cli"
    if [[ -n "${AZURE_CLIENT_ID:-}" && -n "${AZURE_CLIENT_SECRET:-}" && -n "${AZURE_TENANT_ID:-}" ]]; then
      echo ">>> Authentification Azure Service Principal..."
      az login --service-principal -u "${AZURE_CLIENT_ID}" -p "${AZURE_CLIENT_SECRET}" --tenant "${AZURE_TENANT_ID}" >/dev/null
    else
      az account show >/dev/null 2>&1 || az login
    fi
    if [[ -n "${AZURE_SUBSCRIPTION_ID:-}" ]]; then
      az account set --subscription "${AZURE_SUBSCRIPTION_ID}"
    fi
    if [[ -n "${CLOUD_RESOURCE_GROUP}" && -n "${CLOUD_CLUSTER}" ]]; then
      echo ">>> Chargement kubeconfig Azure AKS (${CLOUD_CLUSTER} / RG: ${CLOUD_RESOURCE_GROUP})..."
      az aks get-credentials --resource-group "${CLOUD_RESOURCE_GROUP}" --name "${CLOUD_CLUSTER}" --overwrite-existing
    fi
    if [[ -n "${KUBE_CONTEXT}" ]]; then
      kubectl config use-context "${KUBE_CONTEXT}"
    fi
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${REGISTRY_TYPE}" != "local" && -n "${CONTAINER_REGISTRY}" ]]; then
      if [[ "${REGISTRY_TYPE}" == "cloud" && -n "${AZURE_ACR_NAME:-}" ]]; then
        echo ">>> Connexion Azure Container Registry (${AZURE_ACR_NAME})..."
        az acr login --name "${AZURE_ACR_NAME}"
      elif [[ -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
        REG_HOST="${CONTAINER_REGISTRY%%/*}"
        echo ">>> Connexion Docker Registry externe (${REGISTRY_TYPE} -> ${REG_HOST})..."
        printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
      fi
    fi
    ;;

  aws)
    require_cli aws "brew install awscli"
    if [[ -n "${AWS_PROFILE:-}" ]]; then
      export AWS_PROFILE
    fi
    echo ">>> Vérification identité AWS..."
    aws sts get-caller-identity >/dev/null
    if [[ -n "${CLOUD_CLUSTER}" ]]; then
      echo ">>> Chargement kubeconfig AWS EKS (${CLOUD_CLUSTER} / ${CLOUD_REGION})..."
      aws eks update-kubeconfig --region "${CLOUD_REGION}" --name "${CLOUD_CLUSTER}"
    fi
    if [[ -n "${KUBE_CONTEXT}" ]]; then
      kubectl config use-context "${KUBE_CONTEXT}"
    fi
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${REGISTRY_TYPE}" != "local" && -n "${CONTAINER_REGISTRY}" ]]; then
      REG_HOST="${CONTAINER_REGISTRY%%/*}"
      if [[ "${REGISTRY_TYPE}" == "cloud" ]]; then
        echo ">>> Connexion AWS ECR (${REG_HOST})..."
        aws ecr get-login-password --region "${CLOUD_REGION}" | docker login --username AWS --password-stdin "${REG_HOST}"
      elif [[ -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
        echo ">>> Connexion Docker Registry externe (${REGISTRY_TYPE} -> ${REG_HOST})..."
        printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
      fi
    fi
    ;;

  gcp)
    require_cli gcloud "brew install --cask google-cloud-sdk"
    if [[ -n "${GCP_SA_KEY_FILE:-}" && -f "${GCP_SA_KEY_FILE}" ]]; then
      echo ">>> Authentification GCP via Service Account (${GCP_SA_KEY_FILE})..."
      gcloud auth activate-service-account --key-file="${GCP_SA_KEY_FILE}"
    fi
    if [[ -n "${CLOUD_RESOURCE_GROUP}" ]]; then
      gcloud config set project "${CLOUD_RESOURCE_GROUP}" >/dev/null
    fi
    if [[ -n "${CLOUD_CLUSTER}" ]]; then
      echo ">>> Chargement kubeconfig Google Cloud GKE (${CLOUD_CLUSTER} / ${CLOUD_REGION})..."
      gcloud container clusters get-credentials "${CLOUD_CLUSTER}" --region "${CLOUD_REGION}" ${CLOUD_RESOURCE_GROUP:+--project "${CLOUD_RESOURCE_GROUP}"}
    fi
    if [[ -n "${KUBE_CONTEXT}" ]]; then
      kubectl config use-context "${KUBE_CONTEXT}"
    fi
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && "${REGISTRY_TYPE}" != "local" && -n "${CONTAINER_REGISTRY}" ]]; then
      REG_HOST="${CONTAINER_REGISTRY%%/*}"
      if [[ "${REGISTRY_TYPE}" == "cloud" ]]; then
        echo ">>> Configuration Docker pour Google Artifact Registry (${REG_HOST})..."
        gcloud auth configure-docker "${REG_HOST}" --quiet
      elif [[ -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
        echo ">>> Connexion Docker Registry externe (${REGISTRY_TYPE} -> ${REG_HOST})..."
        printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
      fi
    fi
    ;;

  ovh|generic|*)
    if [[ -n "${KUBECONFIG_PATH:-}" && -f "${KUBECONFIG_PATH}" ]]; then
      export KUBECONFIG="${KUBECONFIG_PATH}"
    fi
    if [[ -n "${KUBE_CONTEXT}" ]]; then
      echo ">>> Sélection du contexte Kubernetes (${KUBE_CONTEXT})..."
      kubectl config use-context "${KUBE_CONTEXT}"
    fi
    if [[ "${SKIP_DOCKER_LOGIN}" != "true" && -n "${CONTAINER_REGISTRY}" && -n "${REGISTRY_USERNAME:-}" && -n "${REGISTRY_TOKEN:-}" ]]; then
      REG_HOST="${CONTAINER_REGISTRY%%/*}"
      echo ">>> Connexion Container Registry (${REG_HOST})..."
      printf '%s' "${REGISTRY_TOKEN}" | docker login "${REG_HOST}" --username "${REGISTRY_USERNAME}" --password-stdin
    fi
    ;;
esac

if [[ -n "${CREATE_PULL_SECRET_NS}" ]]; then
  if [[ -z "${IMAGE_PULL_SECRET}" ]]; then
    echo "ℹ️ Aucun IMAGE_PULL_SECRET configuré."
    exit 0
  fi
  REG_SERVER="${CONTAINER_REGISTRY%%/*}"
  REG_USER="${REGISTRY_USERNAME:-}"
  REG_PASS="${REGISTRY_TOKEN:-}"
  if [[ "${CLOUD_PROVIDER}" == "ibm" && -z "${REG_USER}" && -n "${IBMCLOUD_API_KEY:-}" ]]; then
    REG_USER="iamapikey"
    REG_PASS="${IBMCLOUD_API_KEY}"
  fi
  if [[ -z "${REG_SERVER}" || -z "${REG_USER}" || -z "${REG_PASS}" ]]; then
    echo "❌ Renseignez CONTAINER_REGISTRY, REGISTRY_USERNAME et REGISTRY_TOKEN (ou IBMCLOUD_API_KEY) dans ${ENV_FILE}." >&2
    exit 1
  fi
  echo ">>> Création/mise à jour du secret Kubernetes '${IMAGE_PULL_SECRET}' dans le namespace '${CREATE_PULL_SECRET_NS}'..."
  kubectl create namespace "${CREATE_PULL_SECRET_NS}" --dry-run=client -o yaml | kubectl apply -f -
  kubectl create secret docker-registry "${IMAGE_PULL_SECRET}" \
    --namespace "${CREATE_PULL_SECRET_NS}" \
    --docker-server="${REG_SERVER}" \
    --docker-username="${REG_USER}" \
    --docker-password="${REG_PASS}" \
    --dry-run=client -o yaml | kubectl apply -f -
  echo "✅ Secret '${IMAGE_PULL_SECRET}' prêt dans '${CREATE_PULL_SECRET_NS}'."
fi

echo ">>> Vérification des nœuds Kubernetes actifs :"
kubectl get nodes
echo "✅ Connecté au cluster (${CLOUD_PROVIDER})."
