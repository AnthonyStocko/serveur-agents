#!/usr/bin/env bash
# Remplace le déploiement automatique de Render : récupère les nouveaux commits de main et
# reconstruit seulement les agents qui ont changé. Lancé toutes les 5 minutes par la crontab de u2.
set -uo pipefail
cd "$(dirname "$0")"
exec 9>/tmp/mettre-a-jour-agents.lock
flock -n 9 || exit 0   # une mise à jour déjà en cours

# Ce dépôt lui-même (docker-compose.yml, crontab…)
avant=$(git rev-parse HEAD)
git pull --ff-only -q || echo "$(date '+%F %T') serveur-agents : git pull impossible"
infra_change=0
[ "$(git rev-parse HEAD)" != "$avant" ] && infra_change=1

a_reconstruire=()
for paire in agent-manager:agent-manager agent-emploi:agent-emploi agent-perso:agent-perso \
             agent-devops-perso:agent-devops; do
  depot=${paire%%:*}; service=${paire##*:}
  avant=$(git -C "src/$depot" rev-parse HEAD)
  if ! git -C "src/$depot" pull --ff-only -q; then
    echo "$(date '+%F %T') $depot : git pull impossible"
    continue
  fi
  apres=$(git -C "src/$depot" rev-parse HEAD)
  if [ "$avant" != "$apres" ]; then
    echo "$(date '+%F %T') $depot : ${avant:0:7} -> ${apres:0:7}"
    a_reconstruire+=("$service")
  fi
done

# L'agent chef installe agent-devops-perso depuis requirements.txt : il est reconstruit avec son dépôt.
if [ ${#a_reconstruire[@]} -gt 0 ]; then
  docker compose up -d --build "${a_reconstruire[@]}"
fi
if [ "$infra_change" = 1 ]; then
  echo "$(date '+%F %T') serveur-agents modifié : docker compose up -d"
  docker compose up -d --remove-orphans
fi
