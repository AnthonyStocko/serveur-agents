#!/usr/bin/env python3
"""Tient l'état des déploiements lu par l'agent devops (donnees/etat/deploiements.json).

    python3 etat.py tentative <service> <commit> <en_cours|reussi|echec> [erreur]
    python3 etat.py ecrire
    python3 etat.py journaux

`tentative` enregistre le résultat d'une mise à jour d'un service (mettre-a-jour.sh, installer.sh) dans
donnees/etat/suivi.json, qui n'est lu que par ce script. `ecrire` y ajoute l'état et la santé des conteneurs
(docker compose ps) et publie donnees/etat/deploiements.json, monté en lecture seule dans l'agent chef et
l'agent devops. Aucun secret n'y figure : seulement des commits, des statuts et des dates.

`journaux` publie dans donnees/etat/journaux/<service>.log les lignes utiles au diagnostic des journaux de
chaque conteneur : erreurs, avertissements, traces d'exception et requêtes en échec (4xx, 5xx), les
JOURNAL_LIGNES dernières seulement. Elles sont masquées avant d'être écrites (masquage de l'agent devops :
jetons, mots de passe, URL avec identifiants…, plus les adresses e-mail). Lues par l'agent devops, qui les
sert en lecture à l'agent développeur pour enquêter sur une panne.
"""
import datetime
import json
import os
import re
import subprocess
import sys

ICI = os.path.dirname(os.path.abspath(__file__))
DOSSIER = os.path.join(ICI, "donnees", "etat")
SUIVI = os.path.join(DOSSIER, "suivi.json")
PUBLIE = os.path.join(DOSSIER, "deploiements.json")
SERVICES = ("agent-manager", "agent-emploi", "agent-perso", "agent-famille", "agent-devops")
STATUTS = ("en_cours", "reussi", "echec")
JOURNAUX = os.path.join(DOSSIER, "journaux")
JOURNAL_LU = 3000          # lignes lues par conteneur
JOURNAL_LIGNES = 150       # lignes utiles gardées
JOURNAL_LARGEUR = 300      # caractères par ligne
UTILE = re.compile(r"(?i)\b(?:error|erreur|exception|warning|avertissement|critical|fatal|echec|échec|impossible|"
                   r"refus[ée]*|timeout|timed out|killed|oom|unhealthy)\b|\" (?:4\d\d|5\d\d)\b")
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
SECRET_FR = re.compile(r"(?i)\b(mot de passe|mdp|jeton|secret|identifiants?)(\s*[:=]\s*)\S+")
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


def _masqueur():
    """Masquage de l'agent devops (src/agent-devops-perso), complété par les adresses e-mail. None s'il manque :
    rien n'est alors publié, plutôt qu'un journal non masqué."""
    sys.path.insert(0, os.path.join(ICI, "src", "agent-devops-perso"))
    try:
        from agent_devops.journaux import masquer
    except ImportError:
        return None
    return lambda ligne: SECRET_FR.sub(r"\1\2***", EMAIL.sub("***@***", masquer(ligne)))


def lignes_utiles(brut, masquer):
    """Erreurs, avertissements, traces d'exception complètes et requêtes en échec, masquées et coupées."""
    gardees, trace = [], False
    for ligne in brut.replace("\r", "").split("\n"):
        if ligne.startswith("Traceback (most recent call last)"):
            trace = True
        if trace or UTILE.search(ligne):
            gardees.append(masquer(ligne)[:JOURNAL_LARGEUR])
        if trace and ligne and not ligne.startswith((" ", "\t", "Traceback")):
            trace = False   # dernière ligne d'une trace : le message de l'exception
    return gardees[-JOURNAL_LIGNES:]


def journaux():
    masquer = _masqueur()
    if masquer is None:
        print("journaux : masquage de l'agent devops introuvable, rien n'est publié", file=sys.stderr)
        return
    for service in SERVICES:
        try:
            r = subprocess.run(["docker", "compose", "logs", "--no-color", "--no-log-prefix", "--timestamps",
                                "--tail", str(JOURNAL_LU), service], cwd=ICI, capture_output=True, text=True,
                               encoding="utf-8", errors="replace", timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if r.returncode != 0:
            continue
        lignes = lignes_utiles(r.stdout + r.stderr, masquer)
        ecrire_texte(os.path.join(JOURNAUX, service + ".log"),
                     f"# {service} : lignes utiles des {JOURNAL_LU} dernières lignes, relevées le {maintenant()}\n"
                     + "\n".join(lignes) + ("\n" if lignes else ""))


def ecrire_texte(chemin, texte):
    os.makedirs(os.path.dirname(chemin), exist_ok=True)
    temporaire = chemin + ".tmp"
    with open(temporaire, "w", encoding="utf-8") as f:
        f.write(texte)
    os.chmod(temporaire, 0o644)   # lu par l'utilisateur du conteneur de l'agent devops (dossier monté en lecture)
    os.replace(temporaire, chemin)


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
    elif sys.argv[1:] == ["journaux"]:
        journaux()
    else:
        sys.exit(__doc__)
