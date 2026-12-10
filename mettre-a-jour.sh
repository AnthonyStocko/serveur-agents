#!/usr/bin/env bash
# Remplace le déploiement automatique de Render : récupère les nouveaux commits de main, reconstruit
# seulement les agents qui ont changé, puis publie l'état lu par l'agent devops (etat.py).
# Lancé toutes les 5 minutes par la crontab de u2.
# Tout le script est dans main(), lu en entier avant de s'exécuter : le git pull ci-dessous peut modifier
# ce fichier pendant qu'il tourne.
main() {
  set -uo pipefail
  cd "$(dirname "$0")"
  exec 9>/tmp/mettre-a-jour-agents.lock
  flock -n 9 || exit 0   # une mise à jour déjà en cours

  horodatage() { date '+%F %T'; }
  # Créés ici, avant tout docker compose : sinon Docker les créerait au nom de root
  mkdir -p donnees/etat donnees/demandes/entrantes donnees/demandes/traitees donnees/agent-famille

  # Ce dépôt lui-même (docker-compose.yml, crontab…)
  avant=$(git rev-parse HEAD)
  git pull --ff-only -q || echo "$(horodatage) serveur-agents : git pull impossible"
  infra_change=0 cron_change=0
  [ "$(git rev-parse HEAD)" != "$avant" ] && infra_change=1
  # cron/crontab est monté seul dans le conteneur cron : git pull le remplace par un nouveau fichier, que le
  # conteneur ne voit qu'après un redémarrage
  [ "$infra_change" = 1 ] && ! git diff --quiet "$avant" HEAD -- cron/ && cron_change=1

  mettre_a_jour() {   # mettre_a_jour <service> <commit> : construit puis remplace le conteneur
    local service=$1 commit=$2 sortie
    python3 etat.py tentative "$service" "$commit" en_cours
    # Jeton de gh (déjà utilisé par git pull) pour les dépendances privées : seulement le temps de la construction
    if sortie=$(GITHUB_TOKEN=$(gh auth token 2>/dev/null) docker compose build "$service" 2>&1) && sortie=$(docker compose up -d --no-deps "$service" 2>&1); then
      python3 etat.py tentative "$service" "$commit" reussi
      echo "$(horodatage) $service : ${commit:0:7} en service"
    else
      # Seules les dernières lignes sont gardées (pas de secret dans une construction d'image)
      python3 etat.py tentative "$service" "$commit" echec "$(printf '%s' "$sortie" | tail -n 3)"
      echo "$(horodatage) $service : échec de la mise à jour vers ${commit:0:7}"
      printf '%s\n' "$sortie" | tail -n 20
    fi
  }

  for paire in agent-manager:agent-manager agent-emploi:agent-emploi agent-perso:agent-perso \
               agent-famille:agent-famille agent-devops-perso:agent-devops; do
    depot=${paire%%:*}; service=${paire##*:}
    avant=$(git -C "src/$depot" rev-parse HEAD)
    if ! git -C "src/$depot" pull --ff-only -q; then
      echo "$(horodatage) $depot : git pull impossible"
      continue
    fi
    apres=$(git -C "src/$depot" rev-parse HEAD)
    if [ "$avant" != "$apres" ]; then
      echo "$(horodatage) $depot : ${avant:0:7} -> ${apres:0:7}"
      mettre_a_jour "$service" "$apres"
    fi
  done

  if [ "$infra_change" = 1 ]; then
    echo "$(horodatage) serveur-agents modifié : docker compose up -d"
    GITHUB_TOKEN=$(gh auth token 2>/dev/null) docker compose up -d --remove-orphans
    if [ "$cron_change" = 1 ]; then
      echo "$(horodatage) cron/ modifié : redémarrage du conteneur cron"
      docker compose restart cron
    fi
    # Les crontabs du serveur peuvent avoir changé
    ./installer-crontab.sh
  fi

  python3 etat.py ecrire
  python3 etat.py journaux   # lignes utiles et masquées des journaux, lues par l'agent devops
}
main "$@"
exit
