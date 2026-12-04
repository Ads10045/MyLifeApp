# ☁️ Guide de Connexion & Déploiement — `mylifeapp` (`COLIMA`)

Ce dossier contient **tout le nécessaire** pour connecter ton poste (ou ta CI/CD) au cluster Kubernetes cible (`colima`) et déployer `mylifeapp` en **INT** et **PROD**.

## 1. Installer les outils requis (macOS)
```bash
brew install colima docker kubernetes-cli helm
```

## 2. Configurer tes identifiants (1 seule fois)
```bash
cp cloud/cloud-connection.env.example cloud/cloud-connection.env
# Édite ensuite cloud/cloud-connection.env (ce fichier est ignoré par .gitignore)
```

## 3. Tester la connexion au cluster + Container Registry
```bash
./scripts/cloud-connect.sh
```
*(Pour vérifier uniquement l'accès Kubernetes sans toucher à Docker : `./scripts/cloud-connect.sh --check-only`)*


## 4. Build, Push & Déploiement manuel (sans Jenkins)
```bash
# 1. Se connecter au cloud + registre Docker
./scripts/cloud-connect.sh

# 2. Builder (et pusher en mode cloud) l'image Docker
cd "/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp"
docker build -t mylifeapp:1.0.0 .

# 3. Déployer avec Ansible / Helm en INT puis en PROD
cd "/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp/ansible"
./scripts/deploy-helm.sh mylifeapp int 1.0.0
./scripts/deploy-helm.sh mylifeapp prod 1.0.0
```

## 5. Déploiement automatique via GitHub Actions
Un workflow prêt à l'emploi est généré dans `ci-cd/github-actions-deploy.yml` :
copie-le dans `.github/workflows/deploy.yml` de ton dépôt applicatif et ajoute les secrets GitHub correspondants.
