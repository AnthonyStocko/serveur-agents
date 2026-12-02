# serveur-agents

Hébergement des agents personnels sur le serveur **P2** (Dell OptiPlex, Windows 10 + WSL2 Ubuntu 24.04 +
Docker), à la place de Render.

| Agent | Dépôt | Port local | Adresse Tailscale (HTTPS) |
|---|---|---|---|
| Agent perso | `agent-perso` (privé) | 8000 | `https://serveur-agents.<réseau>.ts.net` |
| Agent chef | `agent-manager` | 8770 | `https://serveur-agents.<réseau>.ts.net:8443` |
| Agent emploi | `agent-emploi` | 8765 | `https://serveur-agents.<réseau>.ts.net:9443` |
| Agent famille | `agent-famille` (privé) | 8790 | `https://serveur-agents.<réseau>.ts.net:10443` |
| Agent devops (GET seul) | `agent-devops-perso` | 8796 | réseau interne seulement |
| Tâches planifiées | ce dépôt (`cron/`) | — | — |

Restent hors de ce serveur : **agent-dev** (GitHub Actions), **l'agent Instagram** de Mon guide
(Supabase + GitHub Actions), la **sauvegarde** de la mémoire de l'agent chef (workflow
`sauvegarde.yml`, qui lit directement la base Neon) et les **agents Savoye** (poste de travail).

## Principes

- **Aucun code d'agent ici** : chaque agent est construit depuis son propre dépôt, cloné dans `src/`.
- **Configuration chez l'agent chef** (décidé le 2 décembre 2026) : la configuration de chaque agent est gardée
  **chiffrée** par l'agent chef et se saisit dans son tableau de bord (carte « Configuration »). Chaque agent la
  lit à son démarrage avec son propre jeton. `env/*.env` ne garde que le câblage : `CONFIG_MASTER_KEY` et
  `DATABASE_URL` pour l'agent chef, `AGENT_TOKEN` pour les autres agents et le conteneur `cron` (dont les
  secrets des réveils sont déduits par l'agent chef). Voir « Configuration » plus bas.
- **Secrets restants** dans `env/*.env` sur le serveur uniquement (droits 600, jamais commités).
- **Données** dans `donnees/` (bases SQLite, `token.json`…) : elles survivent aux mises à jour.
- **Pas d'ouverture sur Internet** : les ports écoutent sur `127.0.0.1`, l'accès distant passe par
  Tailscale. `APP_PASSWORD` reste obligatoire pour chaque agent (`installer.sh` le vérifie).
- **Déploiement automatique** : `mettre-a-jour.sh` (toutes les 5 minutes) récupère les nouveaux commits
  de `main` et reconstruit les agents modifiés, un par un, comme le faisait Render. Les fusions
  automatiques d'agent-dev arrivent donc en production en quelques minutes. Une construction ratée laisse
  l'ancienne version en service.
- **Tâches planifiées** : le conteneur `cron` appelle `/cron/matin` (agent chef, agent perso) et
  `/cron/actions` (agent chef) à l'heure de Paris, à la place des workflows GitHub Actions, qui ne
  peuvent pas joindre un serveur privé.
- La variable `RENDER` n'est pas définie : sans HTTPS de bout en bout, les cookies ne sont pas marqués
  `Secure` ; Tailscale chiffre la connexion de toute façon.

## Installation (une fois)

Dans Ubuntu sur le serveur (Docker et Tailscale installés) :

```bash
sudo apt install -y gh
gh auth login            # GitHub.com > HTTPS > navigateur ; nécessaire pour les dépôts privés
gh auth setup-git
gh repo clone AnthonyStocko/serveur-agents ~/agents
cd ~/agents
./installer.sh           # crée la clé du coffre et les jetons, construit et démarre tout
./tailscale-serve.sh     # HTTPS sur le réseau Tailscale
```

Rien à préparer à la main : `installer.sh` crée `env/agent-manager.env` (clé du coffre `CONFIG_MASTER_KEY`), le
jeton `AGENT_TOKEN` de chaque agent et les secrets internes (`HUB_TOKEN`, `CRON_SECRET`). Ensuite :

1. **Recopie `CONFIG_MASTER_KEY`** dans ton gestionnaire de mots de passe : sans elle, la configuration ne se
   déchiffre plus.
2. **Ouvre l'agent chef** : à la première visite, il demande un **code d'installation**
   (`docker compose logs agent-manager | grep "code d'installation"`) et ton mot de passe (au choix, le même pour
   les agents perso, emploi et famille).
3. **Remplis la carte « Configuration »** du tableau de bord : jetons Claude Code, clé Gemini, messagerie…
   Chaque agent redémarre seul quand sa configuration change.

Pour `tailscale-serve.sh`, active d'abord dans la console Tailscale, onglet **DNS** : MagicDNS et
**HTTPS Certificates**. Avec des copies des dépôts sous un autre compte GitHub : `DEPOTS_DE=<compte> ./installer.sh`.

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

## Agent devops

L'agent devops n'a **aucun accès à Docker ni à `env/`**. Le serveur lui ouvre deux dossiers :

| Dossier du serveur | Monté dans | Rôle |
|---|---|---|
| `donnees/etat/` | agent chef et agent devops, **lecture seule** | `deploiements.json` : commit en service, dernière mise à jour (réussie, en cours, en échec) et santé de chaque conteneur ; réécrit par `etat.py` à chaque passage de `mettre-a-jour.sh` |
| `donnees/demandes/entrantes/` | agent chef seulement | demandes de variables déposées par l'agent devops après ton « oui » |

`appliquer-demandes.py` (chaque minute) refait toutes les vérifications de l'agent devops (agent autorisé,
jamais un secret ni une variable réservée, valeur d'une ligne), écrit la variable dans `env/<agent>.env`,
redémarre ce seul agent et range la demande dans `donnees/demandes/traitees/` avec son résultat (sans la
valeur). Journal : `demandes.log`.

## Configuration (coffre de l'agent chef)

Une fois, pour l'agent chef :

```bash
docker compose run --rm --no-deps agent-manager python configuration.py cle   # → ajoute CONFIG_MASTER_KEY=… à env/agent-manager.env
docker compose up -d agent-manager
./migrer-configuration.sh tout   # agent chef, perso, emploi, famille, devops, puis cron
```

Pour chaque agent, le script importe son `.env` dans le coffre, lui crée son jeton `AGENT_TOKEN`, réécrit son
`.env` avec ce seul jeton et le redémarre (on peut aussi le lancer agent par agent :
`./migrer-configuration.sh agent-emploi`). Le conteneur `cron` passe en dernier : il n'a rien à importer, l'agent
chef lui donne le `CRON_SECRET` de chaque agent, relu à chaque réveil.

**Garde une copie de `CONFIG_MASTER_KEY` hors du serveur** (gestionnaire de mots de passe) : sans elle, la
configuration ne se déchiffre plus. Les anciens fichiers sont rangés dans `env/avant-coffre/` : supprime-le une
fois les agents vérifiés.

Ensuite, toute modification se fait dans le tableau de bord de l'agent chef, carte « Configuration » :
les agents perso, emploi et famille redémarrent seuls, l'agent devops la relit toutes les 5 minutes, le cron à
chaque réveil. Une variable réglée par l'agent devops va, elle aussi, dans le coffre : la file de demandes
(`appliquer-demandes.py`) ne sert plus qu'à un agent qui n'y serait pas encore passé.

## Au quotidien

```bash
cd ~/agents
docker compose ps                    # état des agents
docker compose logs -f agent-perso   # journaux d'un agent
docker compose restart agent-manager # redémarrer un agent (nom du service)
tail -f mise-a-jour.log              # mises à jour automatiques
tail demandes.log                    # variables appliquées à la demande de l'agent devops
cat donnees/etat/deploiements.json   # état vu par l'agent devops
docker compose logs cron             # tâches planifiées
```

Modifier un réglage : tableau de bord de l'agent chef, carte « Configuration ». Seuls `CONFIG_MASTER_KEY`,
`DATABASE_URL` et les jetons `AGENT_TOKEN` restent dans `env/`.

## Reste à faire

- **Sauvegarde des données locales** (`donnees/`) : la mémoire de l'agent chef est sur Neon et
  sauvegardée chaque nuit ; les bases SQLite locales ne le sont pas encore.
