# Image unique pour l'API et le worker (seule la commande change)
FROM python:3.12-slim

# pip : delai long, essais multiples, et REPRISE des telechargements coupes (connexion lente)
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PIP_DEFAULT_TIMEOUT=120 PIP_RETRIES=10 PIP_RESUME_RETRIES=30 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app

# Correctifs de securite du systeme (moins d'alertes Trivy)
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*

# Cache pip garde entre deux constructions : un essai rate ne retelecharge pas tout
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip pip install --upgrade pip && pip install -r requirements.txt

COPY . .
RUN useradd --create-home gardien && chown -R gardien /app
USER gardien

# 8000 = API (et /api/metrics) ; 9100 = metriques du worker
EXPOSE 8000 9100
# API par defaut ; le worker est lance avec :  python worker.py
CMD ["uvicorn", "api:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
