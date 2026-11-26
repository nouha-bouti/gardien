// Configuration du site. En local : connexion simplifiée (mode dev).
// Sur AWS, Terraform remplace ce fichier dans S3 par la version Cognito.
window.GARDIEN = { api: "/api", auth: "dev" };
