# Certificats (PROD) — mylifeapp

Déposez ici vos certificats ou keystores (`*.crt`, `*.pem`, `*.key`, `*.p12`, `*.jks`).
Lors du déploiement (`deploy-helm.sh`), tout fichier certificat présent dans ce dossier
est automatiquement injecté en Secret Kubernetes (`mylifeapp-certs`) et monté
en lecture seule dans `/app/certs/` à l'intérieur du pod.
