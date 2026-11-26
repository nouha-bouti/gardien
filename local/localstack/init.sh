#!/bin/bash
# Exécuté automatiquement par LocalStack quand il est prêt (dossier ready.d).
# Crée dans le « faux AWS » les mêmes ressources que Terraform créera sur le vrai AWS :
#   DynamoDB  gardien-audit       journal d'audit de l'application (magasin + horodatage)
#   DynamoDB  gardien-incidents   incidents écrits par la Lambda « incident »
#   S3        gardien-rapports    rapports JSON des incidents
#   SNS       gardien-alertes     topic qui reçoit les alarmes
#   Lambda    gardien-incident    abonnée au topic SNS
#
# Tester la chaîne depuis votre PC :
#   aws --profile localstack sns publish --topic-arn arn:aws:sns:us-east-1:000000000000:gardien-alertes --message "CPU 92 %"
#   aws --profile localstack dynamodb scan --table-name gardien-incidents

echo "[init] Création des ressources Gardien dans LocalStack"

awslocal dynamodb create-table --table-name gardien-audit \
  --attribute-definitions AttributeName=magasin,AttributeType=S AttributeName=horodatage,AttributeType=S \
  --key-schema AttributeName=magasin,KeyType=HASH AttributeName=horodatage,KeyType=RANGE \
  --billing-mode PAY_PER_REQUEST > /dev/null && echo "[init] Table gardien-audit"

awslocal dynamodb create-table --table-name gardien-incidents \
  --attribute-definitions AttributeName=id,AttributeType=S \
  --key-schema AttributeName=id,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST > /dev/null && echo "[init] Table gardien-incidents"

awslocal s3 mb s3://gardien-rapports > /dev/null && echo "[init] Bucket gardien-rapports"

TOPIC=$(awslocal sns create-topic --name gardien-alertes --query TopicArn --output text)
echo "[init] Topic $TOPIC"

# Paquet de la Lambda : handler.py à la racine du zip
python3 -m zipfile -c /tmp/incident.zip /opt/gardien/lambdas/incident/handler.py

awslocal lambda create-function --function-name gardien-incident \
  --runtime python3.12 --handler handler.handler --timeout 30 \
  --role arn:aws:iam::000000000000:role/LabRole \
  --zip-file fileb:///tmp/incident.zip \
  --environment "Variables={INCIDENTS_TABLE=gardien-incidents,RAPPORTS_BUCKET=gardien-rapports}" > /dev/null
awslocal lambda wait function-active-v2 --function-name gardien-incident

LAMBDA_ARN=$(awslocal lambda get-function --function-name gardien-incident --query Configuration.FunctionArn --output text)
awslocal sns subscribe --topic-arn "$TOPIC" --protocol lambda --notification-endpoint "$LAMBDA_ARN" > /dev/null
echo "[init] Lambda gardien-incident abonnée au topic"

echo "[init] Prêt"
