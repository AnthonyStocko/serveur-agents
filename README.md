# serveur-agents

Hébergement des agents personnels sur le serveur **P2** (Dell OptiPlex, Windows 10 + WSL2 Ubuntu 24.04 +
Docker), à la place de Render.

| Agent | Dépôt | Port local | Adresse Tailscale (HTTPS) |
|---|---|---|---|
| Agent perso | `agent-perso` (privé) | 8000 | `https://serveur-agents.<réseau>.ts.net` |
| Agent chef | `agent-manager` | 8770 | `https://serveur-agents.<réseau>.ts.net:8443` |
| Agent emploi | `agent-emploi` | 8765 | `https://serveur-agents.<réseau>.ts.net:9443` |
| Agent devops (GET seul) | `agent-devops-perso` | 8796 | réseau interne seulement |
| Tâches planifiées | ce dépôt (`cron/`) | — | — |

Restent hors de ce serveur : **agent-dev** (GitHub Actions), **l'agent Instagram** de Mon guide
(Supabase + GitHub Actions), la **sauvegarde** de la mémoire de l'agent chef (workflow
`sauvegarde.yml`, qui lit directement la base Neon) et les **agents Savoye** (poste de travail).

## Principes

- **Aucun code d'agent ici** : chaque agent est construit depuis son propre dépôt, cloné dans `src/`.
- **Secrets** dans `env/*.env` sur le serveur uniquement (droits 600, jamais commités).
- **Données** dans `donnees/` (bases SQLite, `token.json`…) : elles survivent aux mises à jour.
- **Pas d'ouverture sur Internet** : les ports écoutent sur `127.0.0.1`, l'accès distant passe par
  Tailscale. `APP_PASSWORD` reste obligatoire pour chaque agent (`installer.sh` le vérifie).
- **Déploiement automatique** : `mettre-a-jour.sh` (toutes les 5 minutes) récupère les nouveaux commits
  de `main` et reconstruit les agents modifiés, comme le faisait Render. Les fusions automatiques
  d'agent-dev arrivent donc en production en quelques minutes.
- **Tâches planifiées** : le conteneur `cron` appelle `/cron/matin` (agent chef, agent perso) et
  `/cron/actions` (agent chef) à l'heure de Paris, à la place des workflows GitHub Actions, qui ne
  peuvent pas joindre un serveur privé.
- La variable `RENDER` n'est pas définie : sans HTTPS de bout en bout, les cookies ne sont pas marqués
  `Secure` ; Tailscale chiffre la connexion de toute façon.

## Installation (une fois)

Dans Ubuntu sur P2 :

```bash
sudo apt install -y gh
gh auth login            # GitHub.com > HTTPS > navigateur ; nécessaire pour agent-perso (privé)
gh auth setup-git
gh repo clone AnthonyStocko/serveur-agents ~/agents
cd ~/agents

# Recopie les variables des services Render dans env/ (lecture seule sur Render)
RENDER_API_KEY=rnd_xxx python3 recuperer-variables-render.py

./installer.sh           # clone les agents, construit les images, démarre tout, active la mise à jour
./tailscale-serve.sh     # HTTPS sur le réseau Tailscale
```

Pour `tailscale-serve.sh`, active d'abord dans la console Tailscale, onglet **DNS** : MagicDNS et
**HTTPS Certificates**.

## Bascule depuis Render

1. Installer et démarrer ici ; vérifier chaque agent par son adresse Tailscale (connexion, une action
   simple). La base de l'agent chef (Neon) est partagée : le point du matin ne se lance qu'une fois par
   jour, même si Render et P2 tournent ensemble.
2. **agent-emploi** reprend sa base depuis la copie gardée par l'agent chef (coffre) au premier démarrage.
3. **agent-perso** : réinstaller l'appli sur le téléphone depuis la nouvelle adresse et réactiver les
   notifications. La connexion Google est reprise par `GOOGLE_REFRESH_TOKEN`. Pour se reconnecter à
   Google plus tard, ajouter `https://serveur-agents.<réseau>.ts.net/oauth2callback` (même chemin que
   l'adresse Render actuelle) aux URI de redirection du client OAuth dans la console Google Cloud.
4. Une fois validé : **suspendre** les services Render (Settings > Suspend), puis **désactiver** les
   workflows `matin.yml` et `surveillance-actions.yml` d'agent-manager et `matin.yml` d'agent-perso
   (onglet Actions > workflow > « … » > Disable workflow). Garder `sauvegarde.yml`.

## Au quotidien

```bash
cd ~/agents
docker compose ps                    # état des agents
docker compose logs -f agent-perso   # journaux d'un agent
docker compose restart agent-manager # redémarrer un agent (nom du service)
tail -f mise-a-jour.log              # mises à jour automatiques
docker compose logs cron             # tâches planifiées
```

Modifier un secret : éditer `env/<agent>.env`, puis `docker compose up -d <service>`.

## Reste à faire

- **Agent devops** : il surveille encore les déploiements **Render** (`RENDER_API_KEY`). Après la
  bascule, il faudra lui apprendre à suivre les conteneurs de ce serveur et à régler les variables dans
  `env/` plutôt que sur Render (changement de cadrage, dans son `CLAUDE.md`).
- **Sauvegarde des données locales** (`donnees/`) : la mémoire de l'agent chef est sur Neon et
  sauvegardée chaque nuit ; les bases SQLite locales ne le sont pas encore.
