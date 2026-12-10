#!/usr/bin/env bash
# Installation (ou réinstallation) des agents sur le serveur. Relançable sans risque.
#   ./installer.sh
# Nouvelle installation : rien à préparer. La clé du coffre, les jetons des agents et les secrets internes sont
# créés ici ; le reste se saisit dans le tableau de bord de l'agent chef. DEPOTS_DE=<compte GitHub> pour cloner
# des copies des dépôts des agents (par défaut ceux d'AnthonyStocko).
set -euo pipefail
cd "$(dirname "$0")"

DEPOTS="agent-manager agent-emploi agent-perso agent-famille agent-devops-perso"

echo "== Sources des agents (src/)"
mkdir -p src
for d in $DEPOTS; do
  if [ -d "src/$d/.git" ]; then
    git -C "src/$d" pull --ff-only -q && echo "  $d : à jour"
  else
    git clone -q "https://github.com/${DEPOTS_DE:-AnthonyStocko}/$d.git" "src/$d" && echo "  $d : cloné"
  fi
done

echo "== Dossiers de données (donnees/)"
# Les conteneurs tournent avec l'utilisateur « app » (uid 1000), comme u2 sur ce serveur. Un dossier
# créé par Docker (au nom de root) avant cette installation est d'abord rendu à uid 1000.
if [ -d donnees ] && [ -n "$(find donnees ! -uid 1000 -print -quit 2>/dev/null)" ]; then
  sudo chown -R 1000:1000 donnees
fi
mkdir -p donnees/agent-manager donnees/agent-emploi donnees/agent-perso donnees/agent-famille donnees/etat \
         donnees/demandes/entrantes donnees/demandes/traitees
if [ "$(id -u)" != "1000" ]; then
  sudo chown -R 1000:1000 donnees
fi

echo "== Configuration (env/)"
# Nouvelle installation : la clé du coffre est créée ici, les jetons des agents par l'agent chef. Toute la
# configuration se saisit ensuite dans son tableau de bord (page /installation, puis carte « Configuration »).
mkdir -p env && chmod 700 env
umask 077
nouvelle_cle=0
if [ ! -s env/agent-manager.env ]; then
  cle=$(python3 -c "import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).decode().rstrip('='))")
  {
    echo "# Toute la configuration est dans le coffre de l'agent chef (tableau de bord, carte « Configuration »)."
    echo "# CONFIG_MASTER_KEY : garde-en une copie hors du serveur (gestionnaire de mots de passe)."
    echo "CONFIG_MASTER_KEY=$cle"
    echo "# Vide : base SQLite locale dans donnees/agent-manager. Sinon l'adresse d'une base Postgres (Neon…)."
    echo "DATABASE_URL="
  } > env/agent-manager.env
  unset cle
  nouvelle_cle=1
  echo "  clé du coffre créée dans env/agent-manager.env"
fi
manquants=""
for f in agent-emploi agent-perso agent-famille agent-devops cron; do
  if [ ! -s "env/$f.env" ]; then
    manquants="$manquants $f"
    : > "env/$f.env"          # docker compose exige que le fichier existe
  fi
done
chmod 600 env/*.env
# Jeton GitHub pour les dépendances privées de l'agent chef (secret de construction github_token)
GITHUB_TOKEN="$(gh auth token 2>/dev/null || true)"
export GITHUB_TOKEN
if [ -n "$manquants" ]; then
  if ! grep -qE "^CONFIG_MASTER_KEY=..+" env/agent-manager.env; then
    echo "  ! env/agent-manager.env n'a pas de CONFIG_MASTER_KEY : impossible de créer les jetons de :$manquants"
    exit 1
  fi
  echo "  démarrage de l'agent chef pour créer les jetons de :$manquants"
  docker compose up -d --build agent-manager
  for i in $(seq 1 30); do
    docker compose exec -T agent-manager python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8770/healthz', timeout=3)" \
      >/dev/null 2>&1 && break
    sleep 2
  done
  docker compose exec -T agent-manager python configuration.py initialiser
  for f in $manquants; do
    case "$f" in agent-emploi) cle=emploi ;; agent-perso) cle=perso ;; agent-famille) cle=famille ;;
                 agent-devops) cle=devops ;; cron) cle=cron ;; esac
    jeton="$(docker compose exec -T agent-manager python configuration.py jeton "$cle" | tr -d '\r')"
    {
      echo "# Configuration fournie par l'agent chef (carte « Configuration »)."
      echo "AGENT_TOKEN=$jeton"
    } > "env/$f.env"
    echo "  jeton créé pour $f"
  done
  unset jeton
fi

manque=0
for f in agent-manager agent-emploi agent-perso agent-famille; do
  # Agent passé à la configuration de l'agent chef : APP_PASSWORD est dans le coffre (page /installation, carte
  # « Configuration »), son fichier ne garde que le câblage (CONFIG_MASTER_KEY pour l'agent chef, AGENT_TOKEN sinon).
  if grep -qE "^(AGENT_TOKEN|CONFIG_MASTER_KEY)=..*" "env/$f.env" 2>/dev/null; then
    continue
  fi
  if ! grep -q "^APP_PASSWORD=..*" "env/$f.env"; then
    echo "  ! APP_PASSWORD manquant dans env/$f.env : obligatoire, sinon l'agent serait ouvert à tous"
    manque=1
  fi
done
if [ "$manque" = 1 ]; then
  exit 1
fi
umask 022
chmod 700 env && chmod 600 env/*.env

echo "== Construction et démarrage"
docker compose up -d --build
docker compose ps

echo "== État des déploiements (lu par l'agent devops)"
for paire in agent-manager:agent-manager agent-emploi:agent-emploi agent-perso:agent-perso \
             agent-famille:agent-famille agent-devops-perso:agent-devops; do
  python3 etat.py tentative "${paire##*:}" "$(git -C "src/${paire%%:*}" rev-parse HEAD)" reussi
done
python3 etat.py ecrire
echo "  ok"

echo "== Tâches planifiées de u2 (mise à jour toutes les 5 minutes, demandes de variables chaque minute)"
./installer-crontab.sh
echo "  ok"

echo
echo "Terminé. Pour l'accès depuis le téléphone ou un autre PC : ./tailscale-serve.sh"
if [ "$nouvelle_cle" = 1 ]; then
  echo
  echo "Nouvelle installation :"
  echo "  1. Recopie CONFIG_MASTER_KEY (env/agent-manager.env) dans ton gestionnaire de mots de passe."
  echo "  2. Ouvre l'agent chef (http://127.0.0.1:8770 ou son adresse Tailscale) : il demande un code d'installation,"
  echo "     à lire avec : docker compose logs agent-manager | grep \"code d'installation\""
  echo "  3. Remplis ensuite la carte « Configuration » du tableau de bord (clés d'API, jetons Claude Code…)."
fi
