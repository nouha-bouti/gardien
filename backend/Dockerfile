# Image unique pour l'API et le worker (seule la commande change)
FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app

# Correctifs de sécurité du système (moins d'alertes Trivy)
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY . .
RUN useradd --create-home gardien && chown -R gardien /app
USER gardien

# 8000 = API (et /api/metrics) ; 9100 = métriques du worker
EXPOSE 8000 9100
# API par défaut ; le worker est lancé avec :  python worker.py
CMD ["uvicorn", "api:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
