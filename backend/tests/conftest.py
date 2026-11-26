"""Configuration des tests : base PostgreSQL de test + faux AWS (moto).

La base est donnée par TEST_DATABASE_URL (par défaut : PostgreSQL local, base gardien_test).
"""

import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent))

os.environ.update({
    "DATABASE_URL": os.getenv("TEST_DATABASE_URL",
                              "host=127.0.0.1 port=5432 dbname=gardien_test user=gardien password=gardien"),
    "MOCK": "1", "PAUSE_ENTRE_ACTIONS": "0", "AUTH_MODE": "dev", "QUEUE_MODE": "sqs",
    "AWS_DEFAULT_REGION": "us-east-1", "AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
    "DYNAMODB_TABLE": "gardien-audit-test", "DYNAMODB_ENDPOINT": "", "METRICS_PORT": "0",
    "INTERNE_TOKEN": "jeton-interne-test", "EMAIL_MANAGER": "manager@exemple.com",
    "UTILISATEURS_INITIAUX": "ines@exemple.com=1,nouha@exemple.com=2",
    "PUBLIC_URL": "https://exemple.cloudfront.net", "SERVIR_FRONTEND": "0",
})
