#!/usr/bin/env python3
"""Applique les demandes de variables déposées par l'agent devops (après ta confirmation dans l'agent chef).

Lancé chaque minute par la crontab de u2. Pour chaque fichier de donnees/demandes/entrantes/ :
1. il refait toutes les vérifications de l'agent devops, sans lui faire confiance (agent autorisé, nom de
   réglage, jamais un secret ni une variable réservée, valeur d'une ligne) ;
2. il écrit la variable dans env/<service>.env (créée, ou valeur remplacée) ;
3. il redémarre ce seul service (docker compose up -d --force-recreate --no-deps <service>) ;
4. il range la demande dans donnees/demandes/traitees/ avec son résultat.

Seul le dossier entrantes/ est monté dans l'agent chef : il ne voit ni env/ ni les résultats.
Les valeurs ne sont jamais écrites dans le journal.
"""
import datetime
import json
import os
import re
import stat
import subprocess
import sys

ICI = os.path.dirname(os.path.abspath(__file__))
ENTRANTES = os.path.join(ICI, "donnees", "demandes", "entrantes")
TRAITEES = os.path.join(ICI, "donnees", "demandes", "traitees")
ENV_DIR = os.path.join(ICI, "env")

# Mêmes règles que agent_devops/taches/variables.py (dépôt agent-devops-perso)
AGENTS = {"manager": "agent-manager", "emploi": "agent-emploi", "perso": "agent-perso"}
NOM_VALIDE = re.compile(r"[A-Z][A-Z0-9_]{1,63}")
MOTS_SECRETS = ("PASSWORD", "PASSWD", "SECRET", "TOKEN", "KEY", "CREDENTIAL", "OAUTH", "PRIVATE", "DATABASE_URL")
RESERVEES = ("PORT", "HOST", "DATA_DIR", "HUB_URL", "EMPLOI_URL", "PERSO_URL", "TZ", "FORWARDED_ALLOW_IPS",
             "RENDER", "PATH", "HOME", "PYTHONPATH")
VALEUR_MAX = 2000
TAILLE_MAX = 10_000
PAR_PASSAGE = 20


def journal(message):
    print(f"{datetime.datetime.now():%Y-%m-%d %H:%M:%S} {message}", flush=True)


def verifier(d):
    """Renvoie (service, nom, valeur) ou lève ValueError avec la raison du refus."""
    if not isinstance(d, dict):
        raise ValueError("demande illisible")
    agent, nom = str(d.get("agent") or ""), str(d.get("nom") or "")
    valeur = str(d.get("valeur") or "").strip()
    if agent not in AGENTS or d.get("service") != AGENTS[agent]:
        raise ValueError("agent non autorisé")
    if not NOM_VALIDE.fullmatch(nom):
        raise ValueError("nom invalide")
    if any(mot in nom for mot in MOTS_SECRETS):
        raise ValueError("nom de secret refusé")
    if nom in RESERVEES or nom.startswith("RENDER_"):
        raise ValueError("variable réservée")
    if not valeur or len(valeur) > VALEUR_MAX or any(ord(c) < 32 for c in valeur):
        raise ValueError("valeur refusée")
    return AGENTS[agent], nom, valeur


def ligne(nom, valeur):
    """NOM='valeur' : guillemets simples, aucune interprétation par Docker Compose."""
    if "'" not in valeur:
        return f"{nom}='{valeur}'"
    return f'{nom}="' + valeur.replace("\\", "\\\\").replace('"', '\\"').replace("$", "$$") + '"'


def ecrire_variable(service, nom, valeur):
    chemin = os.path.join(ENV_DIR, service + ".env")
    with open(chemin, encoding="utf-8") as f:
        lignes = f.read().splitlines()
    nouvelle = ligne(nom, valeur)
    motif = re.compile(rf"^\s*(export\s+)?{re.escape(nom)}\s*=")
    remplacee = False
    for i, l in enumerate(lignes):
        if motif.match(l):
            lignes[i], remplacee = nouvelle, True
    if not remplacee:
        lignes.append(nouvelle)
    temporaire = chemin + ".tmp"
    fd = os.open(temporaire, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(lignes) + "\n")
    os.replace(temporaire, chemin)
    return "remplacée" if remplacee else "créée"


def redemarrer(service):
    r = subprocess.run(["docker", "compose", "up", "-d", "--force-recreate", "--no-deps", service], cwd=ICI,
                       capture_output=True, text=True, timeout=600)
    if r.returncode != 0:
        raise RuntimeError(" ".join((r.stderr or r.stdout).split())[-300:] or "docker compose a échoué")


def ranger(nom_fichier, demande, statut, message):
    os.makedirs(TRAITEES, exist_ok=True)
    resultat = {k: demande.get(k) for k in ("id", "agent", "service", "nom", "demande_le")} \
        if isinstance(demande, dict) else {}
    resultat.update(statut=statut, message=message,
                    traitee_le=datetime.datetime.now().astimezone().isoformat(timespec="seconds"))
    # La valeur n'est pas recopiée : elle reste seulement dans env/
    with open(os.path.join(TRAITEES, nom_fichier), "w", encoding="utf-8") as f:
        json.dump(resultat, f, ensure_ascii=False, indent=1)


def traiter(nom_fichier):
    chemin = os.path.join(ENTRANTES, nom_fichier)
    demande = None
    try:
        infos = os.lstat(chemin)
        if not stat.S_ISREG(infos.st_mode) or infos.st_size > TAILLE_MAX:   # ni lien, ni dossier, ni fichier énorme
            raise ValueError("fichier refusé")
        with open(chemin, encoding="utf-8") as f:
            demande = json.load(f)
        service, nom, valeur = verifier(demande)
    except (OSError, ValueError) as e:
        journal(f"{nom_fichier} : refusée ({e})")
        ranger(nom_fichier, demande, "refusee", str(e))
    else:
        try:
            action = ecrire_variable(service, nom, valeur)
            redemarrer(service)
            journal(f"{nom_fichier} : {nom} {action} pour {service}, service redémarré")
            ranger(nom_fichier, demande, "appliquee", f"{nom} {action}, {service} redémarré")
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as e:
            journal(f"{nom_fichier} : {nom} pour {service} : échec ({e})")
            ranger(nom_fichier, demande, "echec", str(e)[:300])
    try:
        os.unlink(chemin)
    except OSError:
        pass


def main():
    if not os.path.isdir(ENTRANTES):
        return
    fichiers = sorted(f for f in os.listdir(ENTRANTES) if f.endswith(".json") and not f.startswith("."))
    for nom_fichier in fichiers[:PAR_PASSAGE]:
        traiter(nom_fichier)


if __name__ == "__main__":
    import fcntl
    with open("/tmp/appliquer-demandes-agents.lock", "w") as verrou:
        try:
            fcntl.flock(verrou, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            sys.exit(0)
        main()
