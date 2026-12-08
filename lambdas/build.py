"""Construit un .zip par fonction Lambda dans lambdas/build/  (Windows, Mac, Linux).

    python lambdas/build.py

Chaque zip contient : handler.py + commun/outils.py + les dépendances de requirements.txt,
téléchargées pour Linux x86_64 / Python 3.12 (l'environnement des Lambda).
"""

import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ICI = Path(__file__).parent
BUILD = ICI / "build"
FONCTIONS = ["notifications", "import_catalogue", "expiration", "rapport", "incident", "budget"]


def construire(nom):
    dossier = BUILD / nom
    shutil.rmtree(dossier, ignore_errors=True)
    dossier.mkdir(parents=True)
    shutil.copy(ICI / nom / "handler.py", dossier)
    shutil.copy(ICI / "commun" / "outils.py", dossier)
    exigences = ICI / nom / "requirements.txt"
    if exigences.exists():
        subprocess.run([sys.executable, "-m", "pip", "install", "-q", "-r", str(exigences), "-t", str(dossier),
                        "--platform", "manylinux2014_x86_64", "--python-version", "3.12",
                        "--implementation", "cp", "--only-binary=:all:", "--upgrade"], check=True)
    archive = BUILD / f"{nom}.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(dossier.rglob("*")):
            if f.is_file() and "__pycache__" not in f.parts:
                z.write(f, f.relative_to(dossier))
    print(f"{archive.relative_to(ICI.parent)}  ({archive.stat().st_size // 1024} Ko)")


if __name__ == "__main__":
    for nom in sys.argv[1:] or FONCTIONS:
        construire(nom)
