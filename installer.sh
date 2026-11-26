#!/usr/bin/env bash
# Installation (ou réinstallation) des agents sur le serveur. Relançable sans risque.
#   ./installer.sh
set -euo pipefail
cd "$(dirname "$0")"

DEPOTS="agent-manager agent-emploi agent-perso agent-devops-perso"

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
mkdir -p donnees/agent-manager donnees/agent-emploi donnees/agent-perso
# Les conteneurs tournent avec l'utilisateur « app » (uid 1000), comme u2 sur ce serveur
if [ "$(id -u)" != "1000" ]; then
  sudo chown -R 1000:1000 donnees
fi

echo "== Secrets (env/)"
manque=0
for f in agent-manager agent-emploi agent-perso agent-devops cron; do
  if [ ! -s "env/$f.env" ]; then
    echo "  ! env/$f.env manquant"
    manque=1
  fi
done
for f in agent-manager agent-emploi agent-perso; do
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

echo "== Mise à jour automatique (toutes les 5 minutes)"
ligne="*/5 * * * * $(pwd)/mettre-a-jour.sh >> $(pwd)/mise-a-jour.log 2>&1"
{ crontab -l 2>/dev/null | grep -v "mettre-a-jour.sh" || true; echo "$ligne"; } | crontab -
echo "  ok"

echo
echo "Terminé. Pour l'accès depuis le téléphone ou un autre PC : ./tailscale-serve.sh"
