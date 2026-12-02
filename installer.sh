#!/usr/bin/env bash
# Installation (ou réinstallation) des agents sur le serveur. Relançable sans risque.
#   ./installer.sh
set -euo pipefail
cd "$(dirname "$0")"

DEPOTS="agent-manager agent-emploi agent-perso agent-famille agent-devops-perso"

echo "== Sources des agents (src/)"
mkdir -p src
for d in $DEPOTS; do
  if [ -d "src/$d/.git" ]; then
    git -C "src/$d" pull --ff-only -q && echo "  $d : à jour"
  else
    git clone -q "https://github.com/AnthonyStocko/$d.git" "src/$d" && echo "  $d : cloné"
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

echo "== Secrets (env/)"
manque=0
for f in agent-manager agent-emploi agent-perso agent-famille agent-devops cron; do
  if [ ! -s "env/$f.env" ]; then
    echo "  ! env/$f.env manquant"
    manque=1
  fi
done
for f in agent-manager agent-emploi agent-perso agent-famille; do
  # Agent passé à la configuration de l'agent chef : APP_PASSWORD est dans le coffre (carte « Configuration »),
  # son fichier ne garde que le câblage (CONFIG_MASTER_KEY pour l'agent chef, AGENT_TOKEN pour les autres).
  if grep -qE "^(AGENT_TOKEN|CONFIG_MASTER_KEY)=..*" "env/$f.env" 2>/dev/null; then
    continue
  fi
  if [ -s "env/$f.env" ] && ! grep -q "^APP_PASSWORD=..*" "env/$f.env"; then
    echo "  ! APP_PASSWORD manquant dans env/$f.env : obligatoire, sinon l'agent serait ouvert à tous"
    manque=1
  fi
done
if [ "$manque" = 1 ]; then
  echo
  echo "Lance d'abord : RENDER_API_KEY=rnd_xxx python3 recuperer-variables-render.py"
  echo "(ou copie env-exemple/*.env dans env/ et remplis-les), puis relance ./installer.sh"
  exit 1
fi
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
