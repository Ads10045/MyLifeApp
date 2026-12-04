#!/usr/bin/env bash
# Orchestrateur Helm centralisé (mono-service) pour mylifeapp
# Supporte : Git prioritaire + fallback local, application.properties, .secret et certificats (certs/*)
set -euo pipefail

APP="${1:-mylifeapp}"
ENV_NAME="${2:?env requis (int|prod)}"
APP_VERSION="${3:?app_version requis}"
CHART_VERSION="${4:-}"
BEHAVIOURS="${5:-}"

ANSIBLE_GIT_URL="${ANSIBLE_GIT_URL:-https://github.com/Ads10045/MyLifeApp.git}"
ANSIBLE_GIT_BRANCH="${ANSIBLE_GIT_BRANCH:-main}"
ANSIBLE_SUBDIR="${ANSIBLE_SUBDIR:-ansible}"
ANSIBLE_LOCAL_DIR="${ANSIBLE_LOCAL_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
TARGET_MODE="${TARGET_MODE:-local}"
CLOUD_PROVIDER="${CLOUD_PROVIDER:-colima}"

if [[ "${SKIP_CLOUD_CONNECT:-false}" != "true" && -x "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh" ]]; then
  bash "${ANSIBLE_LOCAL_DIR}/scripts/cloud-connect.sh" --skip-docker-login
fi

TMP_CLONE_DIR=""
TMP_DYNAMIC_VALUES=""
cleanup() {
  if [[ -n "${TMP_CLONE_DIR}" && -d "${TMP_CLONE_DIR}" ]]; then
    rm -rf "${TMP_CLONE_DIR}"
  fi
  if [[ -n "${TMP_DYNAMIC_VALUES}" && -f "${TMP_DYNAMIC_VALUES}" ]]; then
    rm -f "${TMP_DYNAMIC_VALUES}"
  fi
}
trap cleanup EXIT

if [[ "${USE_LOCAL_ONLY:-false}" != "true" ]] && \
   GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --heads "${ANSIBLE_GIT_URL}" "${ANSIBLE_GIT_BRANCH}" >/dev/null 2>&1; then
  TMP_CLONE_DIR="$(mktemp -d)"
  echo ">>> Source Helm/Ansible : Git (${ANSIBLE_GIT_URL} @ ${ANSIBLE_GIT_BRANCH})"
  GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch "${ANSIBLE_GIT_BRANCH}" "${ANSIBLE_GIT_URL}" "${TMP_CLONE_DIR}" >/dev/null 2>&1
  ANSIBLE_DIR="${TMP_CLONE_DIR}${ANSIBLE_SUBDIR:+/${ANSIBLE_SUBDIR}}"
  CONFIG_SOURCE="GIT (${ANSIBLE_GIT_URL}${ANSIBLE_SUBDIR:+ / ${ANSIBLE_SUBDIR}})"
else
  echo ">>> ⚠️ Connexion Git indisponible pour ${ANSIBLE_GIT_URL} — bascule automatique en LOCAL (${ANSIBLE_LOCAL_DIR})"
  ANSIBLE_DIR="${ANSIBLE_LOCAL_DIR}"
  CONFIG_SOURCE="LOCAL (${ANSIBLE_LOCAL_DIR})"
fi

CHART_DIR="${ANSIBLE_DIR}/helm/helm-main/${APP}"
VALUES_ENV="${ANSIBLE_DIR}/helm/helm-${ENV_NAME}/${APP}/values-${ENV_NAME}.yaml"
VARS_PROP_FILE="${ANSIBLE_DIR}/helm/helm-${ENV_NAME}/${APP}/application-variable.properties"
SECRETS_ENV="${ANSIBLE_DIR}/helm/helm-secret-${ENV_NAME}/${APP}/secrets-${ENV_NAME}.yaml"
SECRET_KV_FILE="${ANSIBLE_DIR}/helm/helm-secret-${ENV_NAME}/${APP}/${APP}.secret"
CERTS_DIR="${ANSIBLE_DIR}/helm/helm-secret-${ENV_NAME}/${APP}/certs"
NAMESPACE="${APP}-${ENV_NAME}"
RELEASE="${APP}-${ENV_NAME}"

# Génération dynamique d'un fichier values temporaire depuis :
#   - helm-<env>/<app>/application-variable.properties (KEY: "VAL" ou KEY=VAL -> config:)
#   - helm-<env>/<app>/*.xml                           (fichiers XML         -> extraConfigFiles:)
#   - helm-secret-<env>/<app>/<app>.secret             (KEY=VAL              -> secrets:)
#   - helm-secret-<env>/<app>/certs/*                  (certificats          -> certificates:)
ENV_DIR="${ANSIBLE_DIR}/helm/helm-${ENV_NAME}/${APP}"
TMP_DYNAMIC_VALUES="$(mktemp -t helm-dyn-XXXXXX.yaml)"
python3 - "${VARS_PROP_FILE}" "${SECRET_KV_FILE}" "${CERTS_DIR}" "${ENV_DIR}" "${TMP_DYNAMIC_VALUES}" <<'PY'
import base64, os, re, sys
from pathlib import Path

vars_prop_file, secret_kv_file, certs_dir, env_dir, out_file = sys.argv[1:]
lines = []

def strip_quotes(v: str) -> str:
    v = v.strip()
    if len(v) >= 2 and ((v[0] == '"' and v[-1] == '"') or (v[0] == "'" and v[-1] == "'")):
        return v[1:-1]
    return v

# 1. Lecture de application-variable.properties (format Manpower KEY: "VALUE" ou KEY=VALUE)
cfg_vars = {}
if os.path.isfile(vars_prop_file):
    with open(vars_prop_file, "r", encoding="utf-8") as f:
        for raw in f:
            raw = raw.strip()
            if not raw or raw.startswith("#"):
                continue
            m = re.match(r"^([A-Za-z0-9_.\-]+)\s*[:=]\s*(.*)$", raw)
            if m:
                k, v = m.group(1).strip(), strip_quotes(m.group(2))
                if k:
                    cfg_vars[k] = v

if cfg_vars:
    lines.append("config:")
    for k, v in cfg_vars.items():
        safe = v.replace("\\", "\\\\").replace('"', '\\"')
        lines.append(f'  {k}: "{safe}"')

# 2. Lecture éventuelle du fichier <app>.secret (format Manpower KEY=VALUE)
kv_secrets = {}
if os.path.isfile(secret_kv_file):
    with open(secret_kv_file, "r", encoding="utf-8") as f:
        for raw in f:
            raw = raw.strip()
            if not raw or raw.startswith("#") or "=" not in raw:
                continue
            k, v = raw.split("=", 1)
            k, v = k.strip(), v.strip()
            if k and v:
                kv_secrets[k] = v

if kv_secrets:
    lines.append("secrets:")
    for k, v in kv_secrets.items():
        safe = v.replace("\\", "\\\\").replace('"', '\\"')
        lines.append(f'  {k}: "{safe}"')

# 3. Lecture éventuelle des certificats (*.crt, *.pem, *.key, *.p12, *.jks, *.cer)
cert_exts = {".crt", ".pem", ".key", ".p12", ".jks", ".cer", ".truststore", ".keystore"}
cert_files = {}
if os.path.isdir(certs_dir):
    for p in sorted(Path(certs_dir).iterdir()):
        if p.is_file() and p.suffix.lower() in cert_exts:
            cert_files[p.name] = base64.b64encode(p.read_bytes()).decode("ascii")

if cert_files:
    lines.append("certificates:")
    lines.append("  enabled: true")
    lines.append("  files:")
    for fname, b64 in cert_files.items():
        lines.append(f'    {fname}: "{b64}"')

# 4. Lecture éventuelle des fichiers XML dans helm-<env>/<app>/*.xml (-> extraConfigFiles:)
xml_files = {}
if os.path.isdir(env_dir):
    for p in sorted(Path(env_dir).glob("*.xml")):
        if p.is_file():
            xml_files[p.name] = p.read_text(encoding="utf-8")

if xml_files:
    lines.append("extraConfigFiles:")
    for fname, content in xml_files.items():
        lines.append(f"  {fname}: |")
        for ln in content.splitlines():
            lines.append(f"    {ln}")

Path(out_file).write_text("\n".join(lines) + "\n" if lines else "{}\n", encoding="utf-8")
PY

echo "=================================================="
echo "  App           : ${APP} (mono-service)"
echo "  Source Config : ${CONFIG_SOURCE}"
echo "  Environnement : ${ENV_NAME} (namespace: ${NAMESPACE})"
echo "  Version App   : ${APP_VERSION}"
echo "  Chart Version : ${CHART_VERSION:-dernière version (helm-main)}"
echo "  Behaviours    : ${BEHAVIOURS:-aucun}"
echo "=================================================="

has_behaviour() { [[ " ${BEHAVIOURS} " == *" $1 "* ]]; }

EXTRA_FLAGS=()
if [[ "${FORCE_LOCAL_PULL_POLICY:-false}" == "true" || "${TARGET_MODE}" == "local" ]]; then
  EXTRA_FLAGS+=(--set "image.pullPolicy=IfNotPresent")
fi
if has_behaviour "debug"; then
  EXTRA_FLAGS+=(--debug)
fi
if has_behaviour "dry-run"; then
  EXTRA_FLAGS+=(--dry-run)
fi

if has_behaviour "uninstall-existing-chart" && ! has_behaviour "dry-run"; then
  echo ">>> Behaviour uninstall-existing-chart actif : suppression de la release ${RELEASE}..."
  helm uninstall "${RELEASE}" -n "${NAMESPACE}" 2>/dev/null || true
elif ! has_behaviour "dry-run"; then
  REL_STATUS="$(helm status "${RELEASE}" -n "${NAMESPACE}" -o json 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('info',{}).get('status',''))" 2>/dev/null || true)"
  if [[ "${REL_STATUS}" == pending-* ]]; then
    echo ">>> Release ${RELEASE} bloquée (${REL_STATUS}) : nettoyage automatique..."
    helm uninstall "${RELEASE}" -n "${NAMESPACE}" 2>/dev/null || true
  fi
fi

helm lint "${CHART_DIR}" -f "${VALUES_ENV}" -f "${SECRETS_ENV}" -f "${TMP_DYNAMIC_VALUES}"

helm upgrade --install "${RELEASE}" "${CHART_DIR}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  -f "${VALUES_ENV}" \
  -f "${SECRETS_ENV}" \
  -f "${TMP_DYNAMIC_VALUES}" \
  --set "fullnameOverride=${APP}" \
  --set "image.tag=${APP_VERSION}" \
  --wait --timeout=180s \
  ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}

if ! has_behaviour "dry-run" && ! has_behaviour "no-force-redeploy-pod"; then
  echo ">>> Rollout restart du pod pour charger l'image fraîche..."
  kubectl rollout restart "deploy/${APP}" -n "${NAMESPACE}"
  kubectl rollout status "deploy/${APP}" -n "${NAMESPACE}" --timeout=120s
fi

echo ">>> Déploiement terminé sur ${NAMESPACE}."
echo ""
echo "🌐 URLs d'accès à l'application (${APP} / ${ENV_NAME}) :"
ING_HOSTS="$(kubectl get ingress -n "${NAMESPACE}" -o jsonpath='{range .items[*]}{range .spec.rules[*]}{.host}{"\n"}{end}{end}' 2>/dev/null || true)"
if [[ -n "${ING_HOSTS}" ]]; then
  while read -r h; do [[ -n "$h" ]] && echo "   → https://${h}"; done <<< "${ING_HOSTS}"
fi
SVC_NP="$(kubectl get svc "${APP}" -n "${NAMESPACE}" -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || true)"
SVC_LB="$(kubectl get svc "${APP}" -n "${NAMESPACE}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
if [[ -n "${SVC_LB}" ]]; then
  echo "   → http://${SVC_LB}"
elif [[ -n "${SVC_NP}" ]]; then
  echo "   → http://localhost:${SVC_NP}"
fi
