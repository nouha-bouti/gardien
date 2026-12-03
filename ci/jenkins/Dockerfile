# Image Jenkins de Gardien : LA MÊME sur le PC (docker-compose.yml de ce dossier)
# et sur l'EC2 Jenkins d'AWS (Terraform la recopie dans le script de démarrage).
# Contient : Jenkins LTS + client Docker + AWS CLI v2 + kubectl + Helm + les plugins utiles.
# Jenkins n'a pas son propre Docker : il utilise celui de la machine (docker.sock).
FROM docker:27-cli AS docker

FROM jenkins/jenkins:lts-jdk21
USER root

COPY --from=docker /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker /usr/local/libexec/docker/cli-plugins /usr/local/libexec/docker/cli-plugins

RUN apt-get update && apt-get install -y --no-install-recommends unzip curl \
 && curl -fsSL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/aws.zip \
 && unzip -q /tmp/aws.zip -d /tmp && /tmp/aws/install && rm -rf /tmp/aws /tmp/aws.zip \
 && curl -fsSL -o /usr/local/bin/kubectl \
      "https://dl.k8s.io/release/$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" \
 && chmod +x /usr/local/bin/kubectl \
 && curl -fsSL https://get.helm.sh/helm-v3.16.2-linux-amd64.tar.gz | tar xz -C /tmp \
 && mv /tmp/linux-amd64/helm /usr/local/bin/helm && rm -rf /tmp/linux-amd64 \
 && rm -rf /var/lib/apt/lists/*

# le dépôt monté depuis Windows (/depot) n'a pas le même propriétaire : Git doit l'accepter
RUN git config --system --add safe.directory '*'

COPY plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt
