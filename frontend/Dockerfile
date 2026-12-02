# Image « gardien-web » : nginx + les pages du site + la configuration du proxy.
# La même image tourne dans docker compose, dans Minikube et dans EKS.
#   docker build -t gardien-web:local frontend
# « stable-alpine » suit la version stable de nginx (corrigée régulièrement)
FROM nginx:stable-alpine
RUN apk upgrade --no-cache

# Seulement les fichiers du site (ni le Dockerfile ni nginx.conf ne sont servis aux visiteurs)
COPY index.html telephone.html auth.js config.js /usr/share/nginx/html/
COPY nginx.conf /etc/nginx/conf.d/default.conf

EXPOSE 80
