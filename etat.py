#!/usr/bin/env python3
"""Tient l'état des déploiements lu par l'agent devops (donnees/etat/deploiements.json).

    python3 etat.py tentative <service> <commit> <en_cours|reussi|echec> [erreur]
    python3 etat.py ecrire

`tentative` enregistre le résultat d'une mise à jour d'un service (mettre-a-jour.sh, installer.sh) dans
donnees/etat/suivi.json, qui n'est lu que par ce script. `ecrire` y ajoute l'état et la santé des conteneurs
(docker compose ps) et publie donnees/etat/deploiements.json, monté en lecture seule dans l'agent chef et
l'agent devops. Aucun secret n'y figure : seulement des commits, des statuts et des dates.
"""
import datetime
import json
import os
import subprocess
import sys

ICI = os.path.dirname(os.path.abspath(__file__))
DOSSIER = os.path.join(ICI, "donnees", "etat")
SUIVI = os.path.join(DOSSIER, "suivi.json")
PUBLIE = os.path.join(DOSSIER, "deploiements.json")
SERVICES = ("agent-manager", "agent-emploi", "agent-perso", "agent-famille", "agent-devops")
STATUTS = ("en_cours", "reussi", "echec")
ERREUR_MAX = 300


def maintenant():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def lire(chemin, defaut):
    try:
        with open(chemin, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return defaut


def ecrire_atomique(chemin, contenu):
    os.makedirs(os.path.dirname(chemin), exist_ok=True)
    temporaire = chemin + ".tmp"
    with open(temporaire, "w", encoding="utf-8") as f:
        json.dump(contenu, f, ensure_ascii=False, indent=1)
    os.replace(temporaire, chemin)


def tentative(service, commit, statut, erreur=""):
    if service not in SERVICES or statut not in STATUTS:
        sys.exit(f"usage : etat.py tentative <{'|'.join(SERVICES)}> <commit> <{'|'.join(STATUTS)}> [erreur]")
    suivi = lire(SUIVI, {})
    entree = suivi.setdefault(service, {})
    erreur = " ".join(str(erreur).split())[:ERREUR_MAX]
    entree["derniere_tentative"] = {"commit": commit, "statut": statut, "date": maintenant(), "erreur": erreur}
    if statut == "reussi":
        entree["commit_en_service"] = commit
    ecrire_atomique(SUIVI, suivi)


def conteneurs():
    """Service -> {etat, sante}, d'après docker compose ps (sortie JSON ligne par ligne ou en tableau)."""
    try:
        sortie = subprocess.run(["docker", "compose", "ps", "-a", "--format", "json"], cwd=ICI, capture_output=True,
                                text=True, timeout=60).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return {}
    lignes = []
    if sortie.startswith("["):
        try:
            lignes = json.loads(sortie)
        except ValueError:
            lignes = []
    else:
        for ligne in sortie.splitlines():
            try:
                lignes.append(json.loads(ligne))
            except ValueError:
                pass
    return {c.get("Service"): {"etat": c.get("State") or "", "sante": c.get("Health") or ""}
            for c in lignes if isinstance(c, dict) and c.get("Service")}


def publier():
    suivi, etats = lire(SUIVI, {}), conteneurs()
    services = {}
    for service in SERVICES:
        entree = suivi.get(service, {})
        services[service] = {"commit_en_service": entree.get("commit_en_service") or "",
                             "derniere_tentative": entree.get("derniere_tentative") or {},
                             "conteneur": etats.get(service) or {"etat": "absent", "sante": ""}}
    ecrire_atomique(PUBLIE, {"genere_le": maintenant(), "services": services})


if __name__ == "__main__":
    if len(sys.argv) >= 5 and sys.argv[1] == "tentative":
        tentative(sys.argv[2], sys.argv[3], sys.argv[4], " ".join(sys.argv[5:]))
    elif sys.argv[1:] == ["ecrire"]:
        publier()
    else:
        sys.exit(__doc__)
