"""Lambda « budget » : surveille la consommation des 50 $ du Learner Lab et prévient par email.

Pourquoi une Lambda ? Dans le Learner Lab, AWS Budgets, Cost Explorer et les alarmes de facturation
(EstimatedCharges) ne sont en général pas accessibles. Cette Lambda ESTIME donc elle-même le coût :

  toutes les heures (EventBridge), elle regarde ce qui tourne dans le compte (région us-east-1) :
    clusters EKS, instances EC2 en marche, Load Balancers, disques EBS, NAT, IP publiques,
  calcule le coût de l'heure écoulée avec les prix publics d'AWS, l'ajoute au total gardé dans DynamoDB,
  et envoie un email (topic SNS) à chaque palier franchi : 5 $, 10 $, 15 $... jusqu'à 50 $.

Elle envoie aussi un RAPPEL si des ressources payantes tournent depuis longtemps (session oubliée).

C'est une estimation : le chiffre officiel reste celui du panneau du Learner Lab (« Used $... »).
Pour partir du bon point, mettez la somme déjà consommée dans DEJA_DEPENSE (variable Terraform deja_depense).

Variables : BUDGET_TABLE, TOPIC_ARN, PALIER (5), BUDGET_TOTAL (50), DEJA_DEPENSE (0), RAPPEL_HEURES (4).
Appel manuel :  {"action": "etat"}  -> renvoie l'estimation sans rien modifier.
"""

import datetime
import json
import math
import os
from decimal import Decimal

import boto3

TABLE = os.getenv("BUDGET_TABLE", "gardien-budget")
TOPIC = os.getenv("TOPIC_ARN", "")
PALIER = float(os.getenv("PALIER", "5"))
TOTAL = float(os.getenv("BUDGET_TOTAL", "50"))
DEJA = float(os.getenv("DEJA_DEPENSE", "0"))
RAPPEL_HEURES = float(os.getenv("RAPPEL_HEURES", "4"))
CLE = "estimation"

# Prix publics us-east-1, à la demande, en $ par heure (décembre 2026)
PRIX_EC2 = {
    "t3.nano": 0.0052, "t3.micro": 0.0104, "t3.small": 0.0208, "t3.medium": 0.0416, "t3.large": 0.0832,
    "t3a.micro": 0.0094, "t3a.small": 0.0188, "t3a.medium": 0.0376, "t3a.large": 0.0752,
    "t2.micro": 0.0116, "t2.small": 0.023, "t2.medium": 0.0464, "t2.large": 0.0928,
    "m5.large": 0.096, "c5.large": 0.085,
}
PRIX_EC2_INCONNU = 0.10          # type absent du tableau : on surestime plutôt que de sous-estimer
PRIX_EKS = 0.10                  # plan de contrôle EKS (support standard)
PRIX_IPV4 = 0.005                # chaque adresse IPv4 publique
PRIX_CLB = 0.025                 # Classic Load Balancer (créé par un Service Kubernetes LoadBalancer)
PRIX_ALB_NLB = 0.0225
PRIX_NAT = 0.045
PRIX_EBS_GO_MOIS = {"gp3": 0.08, "gp2": 0.10, "io1": 0.125, "st1": 0.045, "sc1": 0.015, "standard": 0.05}
HEURES_PAR_MOIS = 730
SOCLE_PAR_HEURE = 0.001          # ECR, S3, DynamoDB, alarmes CloudWatch : quelques centimes par mois


def maintenant():
    return datetime.datetime.now(datetime.timezone.utc)


def taux_horaire(ec2=None, eks=None, elb=None, elbv2=None):
    """Coût par heure de tout ce qui tourne maintenant, avec le détail (liste de lignes lisibles)."""
    ec2 = ec2 or boto3.client("ec2")
    eks = eks or boto3.client("eks")
    elb = elb or boto3.client("elb")
    elbv2 = elbv2 or boto3.client("elbv2")
    lignes = []

    for nom in eks.list_clusters().get("clusters", []):
        lignes.append((f"Cluster EKS {nom}", PRIX_EKS))

    pages = ec2.get_paginator("describe_instances").paginate(
        Filters=[{"Name": "instance-state-name", "Values": ["pending", "running"]}])
    for page in pages:
        for reservation in page.get("Reservations", []):
            for inst in reservation.get("Instances", []):
                type_ = inst.get("InstanceType", "?")
                nom = next((t["Value"] for t in inst.get("Tags", []) if t["Key"] == "Name"), inst["InstanceId"])
                lignes.append((f"EC2 {type_} ({nom})", PRIX_EC2.get(type_, PRIX_EC2_INCONNU)))
                if inst.get("PublicIpAddress"):
                    lignes.append((f"IP publique de {nom}", PRIX_IPV4))

    for lb in elb.describe_load_balancers().get("LoadBalancerDescriptions", []):
        zones = max(1, len(lb.get("AvailabilityZones", [])))
        lignes.append((f"Load Balancer {lb['LoadBalancerName']}", PRIX_CLB + zones * PRIX_IPV4))
    for lb in elbv2.describe_load_balancers().get("LoadBalancers", []):
        lignes.append((f"Load Balancer {lb['LoadBalancerName']}", PRIX_ALB_NLB))

    for page in ec2.get_paginator("describe_volumes").paginate():
        for vol in page.get("Volumes", []):
            prix = PRIX_EBS_GO_MOIS.get(vol.get("VolumeType"), 0.10) * vol.get("Size", 0) / HEURES_PAR_MOIS
            lignes.append((f"Disque EBS {vol['Size']} Go ({vol.get('State')})", prix))

    for nat in ec2.describe_nat_gateways(
            Filters=[{"Name": "state", "Values": ["available", "pending"]}]).get("NatGateways", []):
        lignes.append((f"NAT Gateway {nat['NatGatewayId']}", PRIX_NAT))
    for adresse in ec2.describe_addresses().get("Addresses", []):
        if not adresse.get("AssociationId"):
            lignes.append((f"IP fixe non utilisée {adresse.get('PublicIp')}", PRIX_IPV4))

    lignes.append(("Socle (ECR, S3, DynamoDB, alarmes)", SOCLE_PAR_HEURE))
    return round(sum(p for _, p in lignes), 4), lignes


def lire(table):
    item = table.get_item(Key={"id": CLE}).get("Item")
    if not item:
        return {"total": DEJA, "dernier_passage": None, "palier_envoye": math.floor(DEJA / PALIER),
                "actif_depuis": None, "dernier_rappel": None}
    return {
        "total": float(item.get("total", 0)),
        "dernier_passage": item.get("dernier_passage"),
        "palier_envoye": int(item.get("palier_envoye", 0)),
        "actif_depuis": item.get("actif_depuis"),
        "dernier_rappel": item.get("dernier_rappel"),
    }


def ecrire(table, etat, taux):
    table.put_item(Item={
        "id": CLE,
        "total": Decimal(str(round(etat["total"], 4))),
        "taux_horaire": Decimal(str(taux)),
        "dernier_passage": etat["dernier_passage"],
        "palier_envoye": etat["palier_envoye"],
        **({"actif_depuis": etat["actif_depuis"]} if etat.get("actif_depuis") else {}),
        **({"dernier_rappel": etat["dernier_rappel"]} if etat.get("dernier_rappel") else {}),
    })


def heures_depuis(iso, instant):
    if not iso:
        return 0.0
    return (instant - datetime.datetime.fromisoformat(iso)).total_seconds() / 3600


def avancer(etat, taux, instant):
    """Ajoute le coût depuis le dernier passage (au plus 3 h, si des passages ont été manqués)."""
    ecoule = min(heures_depuis(etat["dernier_passage"], instant), 3.0) if etat["dernier_passage"] else 0.0
    etat["total"] += taux * ecoule
    etat["dernier_passage"] = instant.isoformat()
    # « Session active » : quelque chose de payant tourne (plus que le socle)
    if taux > 0.02:
        etat["actif_depuis"] = etat.get("actif_depuis") or instant.isoformat()
    else:
        etat["actif_depuis"] = None
        etat["dernier_rappel"] = None
    return ecoule


def detail_texte(taux, lignes, total):
    reste = max(TOTAL - total, 0)
    heures = f"{reste / taux:.0f} h" if taux > 0.02 else "illimité (rien de payant ne tourne)"
    texte = [f"Consommation estimée : {total:.2f} $ sur {TOTAL:.0f} $  (reste {reste:.2f} $)",
             f"Coût actuel : {taux:.3f} $ par heure  ->  au rythme actuel, il reste {heures}", "",
             "Ce qui tourne maintenant :"]
    texte += [f"  - {nom} : {prix:.4f} $/h" for nom, prix in sorted(lignes, key=lambda l: -l[1]) if prix >= 0.0005]
    texte += ["", "Pour tout arrêter (garder le socle gratuit) :  bash scripts/aws-arreter.sh",
              "Chiffre officiel : panneau du Learner Lab (« Used $ »). Ceci est une estimation."]
    return "\n".join(texte)


def abonnes_confirmes():
    """Adresses abonnées aux alertes (celles qui n'ont pas cliqué le lien sont « en attente »)."""
    if not TOPIC:
        return []
    try:
        abos = boto3.client("sns").list_subscriptions_by_topic(TopicArn=TOPIC)["Subscriptions"]
    except Exception:  # droit manquant : pas grave, ce n'est qu'une information
        return []
    return [f"{a['Endpoint']} ({'confirmé' if a['SubscriptionArn'].startswith('arn:') else 'EN ATTENTE : cliquer le lien reçu'})"
            for a in abos]


def publier(sujet, message):
    if TOPIC:
        import unicodedata  # SNS : sujet en ASCII seulement (pas d'accents)
        sujet_sns = unicodedata.normalize("NFKD", sujet).encode("ascii", "ignore").decode()[:99]
        boto3.client("sns").publish(TopicArn=TOPIC, Subject=sujet_sns, Message=message)
    print(json.dumps({"sujet": sujet}))


def handler(event, context=None):
    event = event or {}
    table = boto3.resource("dynamodb").Table(TABLE)
    instant = maintenant()
    taux, lignes = taux_horaire()
    etat = lire(table)

    if event.get("action") == "etat":
        en_cours = etat["total"] + taux * min(heures_depuis(etat["dernier_passage"], instant), 3.0)
        return {"total_estime": round(en_cours, 2), "budget": TOTAL, "taux_horaire": taux,
                "emails_confirmes": abonnes_confirmes(),
                "detail": [{"ressource": n, "dollars_par_heure": round(p, 4)} for n, p in lignes]}

    if event.get("action") == "corriger":
        # Recaler l'estimation sur le chiffre officiel du Learner Lab (« Used $ »)
        etat["total"] = float(event["total"])
        etat["palier_envoye"] = math.floor(etat["total"] / PALIER)
        etat["dernier_passage"] = instant.isoformat()
        ecrire(table, etat, taux)
        return {"total_estime": round(etat["total"], 2), "budget": TOTAL, "taux_horaire": taux, "corrige": True,
                "detail": [{"ressource": n, "dollars_par_heure": round(p, 4)} for n, p in lignes]}

    if event.get("action") == "test":
        publier("Gardien AWS : email de test des alertes budget",
                "Les alertes budget fonctionnent : vous recevrez un email tous les "
                f"{PALIER:.0f} $ consommés.\n\n" + detail_texte(taux, lignes, etat["total"]))
        return {"total_estime": round(etat["total"], 2), "budget": TOTAL, "taux_horaire": taux, "emails": ["test"],
                "detail": [{"ressource": n, "dollars_par_heure": round(p, 4)} for n, p in lignes]}

    avancer(etat, taux, instant)
    envoyes = []

    palier = math.floor(etat["total"] / PALIER)
    if palier > etat["palier_envoye"]:
        seuil = palier * PALIER
        publier(f"Gardien AWS : {seuil:.0f} $ consommés sur {TOTAL:.0f} $",
                f"Le palier de {seuil:.0f} $ est franchi.\n\n" + detail_texte(taux, lignes, etat["total"]))
        etat["palier_envoye"] = palier
        envoyes.append("palier")

    if etat.get("actif_depuis") and heures_depuis(etat["actif_depuis"], instant) >= RAPPEL_HEURES:
        if heures_depuis(etat.get("dernier_rappel"), instant) >= RAPPEL_HEURES or not etat.get("dernier_rappel"):
            duree = heures_depuis(etat["actif_depuis"], instant)
            publier(f"Gardien AWS : des ressources payantes tournent depuis {duree:.0f} h",
                    "Avez-vous oublié d'arrêter la session ?\n\n" + detail_texte(taux, lignes, etat["total"]))
            etat["dernier_rappel"] = instant.isoformat()
            envoyes.append("rappel")

    ecrire(table, etat, taux)
    return {"total_estime": round(etat["total"], 2), "taux_horaire": taux, "emails": envoyes}
