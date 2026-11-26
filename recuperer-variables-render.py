#!/usr/bin/env python3
"""Recopie les variables d'environnement des services Render dans env/*.env, sur ce serveur seulement.

    RENDER_API_KEY=rnd_... python3 recuperer-variables-render.py

Lecture seule sur Render (GET). Les fichiers sont créés avec les droits 600 et ne sont jamais commités
(.gitignore). Aucune valeur n'est affichée : seulement le nom des variables recopiées.
Les variables propres à Render ou réglées par docker-compose.yml (PORT, HOST, DATA_DIR, adresses des
autres agents…) ne sont pas recopiées. Un fichier env/ qui existe déjà n'est pas écrasé, sauf avec --force.
"""
import json
import os
import sys
import urllib.parse
import urllib.request

API = "https://api.render.com/v1"
ICI = os.path.dirname(os.path.abspath(__file__))
ENV_DIR = os.path.join(ICI, "env")

# Réglées par docker-compose.yml, ou sans objet hors de Render
IGNOREES = {"PORT", "HOST", "DATA_DIR", "RENDER", "EMPLOI_URL", "PERSO_URL", "HUB_URL",
            "CONFIG_FILE", "TOKEN_FILE", "MICROSOFT_TOKEN_FILE", "PROCESSED_DB_FILE", "STYLE_MAILS_FILE",
            "PYTHON_VERSION", "NODE_VERSION"}

# Variables de l'agent chef reprises par l'agent devops autonome
DEVOPS = ("RENDER_API_KEY", "DEV_GITHUB_TOKEN", "DEVOPS_ACTIONS_TOKEN", "HUB_TOKEN")


def get(chemin, cle):
    req = urllib.request.Request(API + chemin, headers={"Authorization": "Bearer " + cle,
                                                        "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def tout(chemin, cle, champ):
    """Parcourt les pages (curseur) d'une liste Render."""
    elements, curseur = [], None
    while True:
        sep = "&" if "?" in chemin else "?"
        page = get(chemin + sep + "limit=100" + (f"&cursor={urllib.parse.quote(curseur)}" if curseur else ""), cle)
        if not page:
            return elements
        elements += [e[champ] for e in page]
        curseur = page[-1].get("cursor")
        if len(page) < 100 or not curseur:
            return elements


def ligne(cle, valeur):
    """KEY='valeur' (guillemets simples : aucune interprétation par Docker Compose)."""
    if "'" not in valeur and "\n" not in valeur:
        return f"{cle}='{valeur}'"
    echappee = (valeur.replace("\\", "\\\\").replace('"', '\\"').replace("$", "$$").replace("\n", "\\n"))
    return f'{cle}="{echappee}"'


def ecrire(nom, variables, force):
    chemin = os.path.join(ENV_DIR, nom + ".env")
    if os.path.exists(chemin) and not force:
        print(f"  {nom}.env existe déjà : conservé (--force pour le remplacer)")
        return
    fd = os.open(chemin, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(f"# Recopié depuis Render par recuperer-variables-render.py\n")
        for cle in sorted(variables):
            f.write(ligne(cle, variables[cle]) + "\n")
    print(f"  {nom}.env : {', '.join(sorted(variables)) or '(vide)'}")


def main():
    cle = (os.getenv("RENDER_API_KEY") or "").strip()
    if not cle:
        sys.exit("Définis RENDER_API_KEY (Render > Account Settings > API Keys), par exemple :\n"
                 "  RENDER_API_KEY=rnd_xxx python3 recuperer-variables-render.py")
    force = "--force" in sys.argv
    os.makedirs(ENV_DIR, mode=0o700, exist_ok=True)

    services = tout("/services", cle, "service")
    trouves = {}
    for agent in ("agent-manager", "agent-emploi", "agent-perso"):
        candidats = [s for s in services if s["name"].startswith(agent)]
        if not candidats:
            print(f"! Aucun service Render nommé {agent}* : env/{agent}.env à remplir à la main")
            continue
        # Plusieurs services possibles (ex. agent-perso et agent-perso-1) : celui qui a le plus de variables
        meilleur = None
        for s in candidats:
            variables = {v["key"]: v["value"] for v in tout(f"/services/{s['id']}/env-vars", cle, "envVar")}
            if len(candidats) > 1:
                print(f"  candidat « {s['name']} » : {len(variables)} variables")
            if meilleur is None or len(variables) > len(meilleur[1]):
                meilleur = (s, variables)
        s, variables = meilleur
        trouves[agent] = {k: v for k, v in variables.items() if k not in IGNOREES}
        print(f"{agent} <- service Render « {s['name']} » ({len(trouves[agent])} variables)")

    for agent, variables in trouves.items():
        ecrire(agent, variables, force)

    chef = trouves.get("agent-manager", {})
    perso = trouves.get("agent-perso", {})
    ecrire("agent-devops", {k: chef[k] for k in DEVOPS if chef.get(k)}, force)
    cron = {}
    if chef.get("CRON_SECRET"):
        cron["CRON_SECRET_MANAGER"] = chef["CRON_SECRET"]
    if perso.get("CRON_SECRET"):
        cron["CRON_SECRET_PERSO"] = perso["CRON_SECRET"]
    ecrire("cron", cron, force)

    manquants = [a for a in ("agent-manager", "agent-emploi", "agent-perso")
                 if not trouves.get(a, {}).get("APP_PASSWORD")]
    if manquants:
        print("! APP_PASSWORD absent pour : " + ", ".join(manquants) + " (obligatoire, à ajouter dans env/)")


if __name__ == "__main__":
    main()
