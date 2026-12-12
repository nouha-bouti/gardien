// Pipeline CI/CD de Gardien
//
// LANCEMENT AUTOMATIQUE : Jenkins vérifie Git toutes les 2 minutes (triggers / pollSCM).
// Chaque nouveau commit poussé sur la branche surveillée relance le pipeline, sans clic.
//
//   CIBLE = auto  : (par défaut, et pour les lancements automatiques)
//                   aws sur l'EC2 Jenkins d'AWS (variable CIBLE_PAR_DEFAUT=aws), local sur le PC
//   CIBLE = local : Tests -> Construction des images -> Scan Trivy
//                   (les images restent dans Docker Desktop avec le tag « local » ;
//                    puis  .\scripts\deployer-local.ps1 -SansBuild  les envoie dans Minikube)
//   CIBLE = aws   : la même chose + envoi dans Amazon ECR -> DÉPLOIEMENT de l'application sur EKS
//                   (kubectl apply -k k8s/overlays/aws) -> vérification
//                   -> retour arrière automatique si le déploiement échoue
//
// La plateforme (namespace, Secrets du .env, StorageClass, droits de Jenkins) est préparée une fois
// par session par  bash scripts/aws-demarrer.sh  ; tout le reste est fait ici.
//
// La machine Jenkins a seulement besoin de : git, docker (et, pour aws : aws cli + kubectl).
// Les tests tournent dans un conteneur, avec une vraie base PostgreSQL à côté.
// Aucune clé AWS ici : sur l'EC2 Jenkins, les droits viennent de LabRole (LabInstanceProfile).

pipeline {
    agent any

    parameters {
        choice(name: 'CIBLE', choices: ['auto', 'local', 'aws'],
               description: 'auto = aws sur le Jenkins d\'AWS, local sur le PC ; local = PC (Minikube) ; aws = Amazon EKS')
        booleanParam(name: 'BLOQUER_SI_FAILLE', defaultValue: true,
                     description: 'Arrêter le pipeline si Trivy trouve une faille CRITIQUE corrigeable')
    }

    // Relance automatique : Git vérifié toutes les 2 minutes, build seulement s'il y a un nouveau commit.
    // (pas de webhook : le Jenkins du Learner Lab n'est ouvert qu'à votre IP et change d'adresse
    //  à chaque session, GitHub ne pourrait pas le joindre)
    triggers {
        pollSCM('H/2 * * * *')
    }

    environment {
        REGION      = 'us-east-1'
        CLUSTER     = 'gardien-eks'
        NAMESPACE   = 'gardien'
        // build + commit : unique même si Jenkins est recréé à chaque session (ECR refuse d'écraser un tag)
        VERSION     = "${env.BUILD_NUMBER}-${(env.GIT_COMMIT ?: 'sanscommit').substring(0, 7)}"
        TRIVY_IMAGE = 'aquasec/trivy:0.65.0'
        RESEAU_CI   = "gardien-ci-${env.BUILD_NUMBER}"
        BASE_CI     = "gardien-ci-pg-${env.BUILD_NUMBER}"
    }

    options {
        timestamps()
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '15'))
        timeout(time: 60, unit: 'MINUTES')
    }

    stages {
        stage('Code') {
            steps {
                script {
                    // « auto » : aws sur l'EC2 Jenkins (CIBLE_PAR_DEFAUT=aws, mis par Terraform), local ailleurs
                    def choix = params.CIBLE ?: 'auto'
                    if (choix == 'auto') {
                        choix = sh(script: 'echo "${CIBLE_PAR_DEFAUT:-local}"', returnStdout: true).trim()
                    }
                    env.CIBLE_EFFECTIVE = choix
                    def cause = currentBuild.getBuildCauses('hudson.triggers.SCMTrigger$SCMTriggerCause') ? 'nouveau commit (automatique)' : 'lancé à la main'
                    echo "Cible : ${choix}   (paramètre CIBLE = ${params.CIBLE ?: 'auto'}, ${cause})"
                }
                sh '''
                    echo "Commit : $(git rev-parse --short HEAD) - $(git log -1 --pretty=%s)"
                    docker version --format 'Docker {{.Server.Version}}'
                '''
            }
        }

        stage('Tests') {
            steps {
                sh '''
                    docker network create "$RESEAU_CI"
                    docker run -d --name "$BASE_CI" --network "$RESEAU_CI" \
                        -e POSTGRES_USER=gardien -e POSTGRES_PASSWORD=gardien -e POSTGRES_DB=gardien_test \
                        postgres:16-alpine
                    docker build -q -f ci/Dockerfile.tests -t gardien-tests:$VERSION .

                    # attendre que PostgreSQL soit prêt (60 s max)
                    for i in $(seq 1 30); do
                        docker exec "$BASE_CI" pg_isready -U gardien -q && break
                        sleep 2
                    done

                    docker run --name "gardien-tests-$VERSION" --network "$RESEAU_CI" \
                        -e TEST_DATABASE_URL="host=$BASE_CI port=5432 dbname=gardien_test user=gardien password=gardien" \
                        gardien-tests:$VERSION
                '''
            }
            post {
                always {
                    sh '''
                        rm -rf rapports
                        docker cp "gardien-tests-$VERSION:/depot/rapports" rapports || true
                        docker rm -f "gardien-tests-$VERSION" "$BASE_CI" || true
                        docker network rm "$RESEAU_CI" || true
                    '''
                    junit allowEmptyResults: true, testResults: 'rapports/*.xml'
                }
            }
        }

        stage('Construction des images') {
            steps {
                sh '''
                    docker build --pull -t gardien-backend:$VERSION ./backend
                    docker build --pull -t gardien-web:$VERSION ./frontend
                    # tag « local » : celui qu'utilise l'overlay Minikube
                    docker tag gardien-backend:$VERSION gardien-backend:local
                    docker tag gardien-web:$VERSION gardien-web:local
                    docker images --format '{{.Repository}}:{{.Tag}}  {{.Size}}' | grep '^gardien-' | grep -v tests
                '''
            }
        }

        stage('Scan de sécurité (Trivy)') {
            steps {
                script {
                    def code = params.BLOQUER_SI_FAILLE ? '1' : '0'
                    for (img in ['gardien-backend', 'gardien-web']) {
                        // Trivy lit l'image directement dans Docker ; le cache évite de retélécharger sa base
                        sh """
                            docker run --rm \
                                -v /var/run/docker.sock:/var/run/docker.sock \
                                -v gardien-trivy-cache:/root/.cache/ \
                                ${env.TRIVY_IMAGE} image --quiet --scanners vuln \
                                --severity HIGH,CRITICAL --ignore-unfixed --exit-code 0 \
                                ${img}:${env.VERSION}
                            docker run --rm \
                                -v /var/run/docker.sock:/var/run/docker.sock \
                                -v gardien-trivy-cache:/root/.cache/ \
                                ${env.TRIVY_IMAGE} image --quiet --scanners vuln --skip-db-update \
                                --severity CRITICAL --ignore-unfixed --exit-code ${code} \
                                ${img}:${env.VERSION}
                        """
                    }
                }
            }
        }

        stage('Envoi dans Amazon ECR') {
            when { expression { env.CIBLE_EFFECTIVE == 'aws' } }
            steps {
                sh '''
                    COMPTE=$(aws sts get-caller-identity --query Account --output text)
                    REGISTRE="$COMPTE.dkr.ecr.$REGION.amazonaws.com"
                    aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRE"
                    for img in gardien-backend gardien-web; do
                        # dépôts ECR « IMMUTABLE » : si cette version existe déjà, on ne la renvoie pas
                        if aws ecr describe-images --region "$REGION" --repository-name $img --image-ids imageTag=$VERSION > /dev/null 2>&1; then
                            echo "$img:$VERSION déjà dans ECR"
                            continue
                        fi
                        docker tag $img:$VERSION "$REGISTRE/$img:$VERSION"
                        docker push "$REGISTRE/$img:$VERSION"
                    done
                    echo "$REGISTRE" > registre.txt
                '''
            }
        }

        stage('Déploiement sur EKS') {
            when { expression { env.CIBLE_EFFECTIVE == 'aws' } }
            steps {
                sh '''
                    REGISTRE=$(cat registre.txt)
                    COMPTE=${REGISTRE%%.*}
                    aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" --kubeconfig ./kubeconfig
                    export KUBECONFIG=./kubeconfig

                    # La plateforme (namespace, Secrets du .env, droits de Jenkins) vient de scripts/aws-demarrer.sh
                    if [ "$(kubectl -n "$NAMESPACE" auth can-i create deployments 2> /dev/null)" != "yes" ]; then
                        echo "Plateforme pas prête dans EKS (namespace, Secrets, droits de Jenkins) : bash scripts/aws-demarrer.sh"
                        exit 1
                    fi

                    # Overlay aws rempli dans une copie (k8s/ ne change pas) : compte, version, adresse du Load Balancer
                    LB=$(kubectl -n "$NAMESPACE" get svc web -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2> /dev/null || true)
                    rm -rf rendu-k8s && cp -R k8s rendu-k8s
                    sed -i -e "s/COMPTE/$COMPTE/g" -e "s/\\"VERSION\\"/\\"$VERSION\\"/g" -e "s/ADRESSE-DU-LB/${LB:-ADRESSE-DU-LB}/g" \
                        rendu-k8s/overlays/aws/kustomization.yaml

                    # Crée l'application au premier passage, la met à jour ensuite (nouvelle version des images)
                    kubectl apply -k rendu-k8s/overlays/aws

                    # Mise à jour progressive : si un pod ne démarre pas, on revient à la version d'avant
                    kubectl -n "$NAMESPACE" rollout status statefulset/postgres --timeout=300s
                    for d in api worker web; do
                        if ! kubectl -n "$NAMESPACE" rollout status deployment/$d --timeout=420s; then
                            echo "Échec du déploiement de $d : retour à la version précédente"
                            kubectl -n "$NAMESPACE" get pods
                            for r in api worker web; do kubectl -n "$NAMESPACE" rollout undo deployment/$r || true; done
                            exit 1
                        fi
                    done
                    echo "Version $VERSION déployée sur EKS"
                '''
            }
        }

        stage('Vérification') {
            when { expression { env.CIBLE_EFFECTIVE == 'aws' } }
            steps {
                sh '''
                    export KUBECONFIG=./kubeconfig
                    kubectl -n "$NAMESPACE" get deployment api > /dev/null 2>&1 || exit 0
                    LB=$(kubectl -n "$NAMESPACE" get svc web -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
                    echo "Adresse publique : http://$LB"
                    # premier déploiement : le DNS du Load Balancer peut prendre 2 à 5 minutes
                    for i in $(seq 1 60); do
                        curl -fsS --max-time 5 "http://$LB/api/sante" && exit 0
                        sleep 10
                    done
                    echo "L'application ne répond pas sur http://$LB/api/sante"
                    exit 1
                '''
            }
        }
    }

    post {
        success {
            script {
                if (env.CIBLE_EFFECTIVE == 'local') {
                    echo 'Images prêtes. Pour Minikube :  .\\scripts\\deployer-local.ps1 -SansBuild'
                }
            }
        }
        always {
            sh 'rm -rf kubeconfig registre.txt rendu-k8s; docker image prune -f > /dev/null || true'
        }
    }
}
