# Ansible, Helm & CI/CD — mylifeapp (single | LOCAL / COLIMA)

Généré automatiquement par `cloud-scaffolder`.

| Paramètre | Valeur |
|---|---|
| **Cible / Provider** | `local` / `colima` |
| **Cluster / Région** | `colima` / `local` |
| **Registre Docker** | `Local Docker (Colima)` |
| **Application (Git / Local)** | `https://github.com/Ads10045/MyLifeApp.git` (`main`) / `/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp` |
| **Config DevOps (Git / Local)** | `https://github.com/Ads10045/MyLifeApp.git` (`main`) / `/Users/younessabach/Documents/dev/workspace-Ads10045/MyLifeApp/ansible` |
| **Workspace Jenkins & `@tmp`** | `/Users/younessabach/.jenkins/workspace/mylifeapp` |

| Environnement | Namespace | URL |
|---|---|---|
| **INT** | `mylifeapp-int` | `http://localhost:30087` |
| **PROD** | `mylifeapp-prod` | `http://localhost:30088` |

## Connexion Cloud rapide
1. Copie `cloud/cloud-connection.env.example` → `cloud/cloud-connection.env` et renseigne tes identifiants.
2. Lance `./scripts/cloud-connect.sh` (voir tous les détails dans `cloud/CLOUD_SETUP.md`).
3. Déploie : `./scripts/deploy-helm.sh mylifeapp int 1.0.0` (ou utilise Jenkins / `ci-cd/github-actions-deploy.yml`).
