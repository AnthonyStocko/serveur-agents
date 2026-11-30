#!/usr/bin/env bash
# Tâches de u2 sur le serveur (relançable : remplace seulement les lignes de ce dépôt).
#   toutes les 5 minutes : mettre-a-jour.sh (nouveaux commits, état des déploiements)
#   chaque minute        : appliquer-demandes.py (variables demandées par l'agent devops)
set -euo pipefail
cd "$(dirname "$0")"
ici=$(pwd)
{
  crontab -l 2>/dev/null | grep -v -F -e "$ici/mettre-a-jour.sh" -e "cd $ici && python3 appliquer-demandes.py" || true
  echo "*/5 * * * * $ici/mettre-a-jour.sh >> $ici/mise-a-jour.log 2>&1"
  echo "* * * * * cd $ici && python3 appliquer-demandes.py >> $ici/demandes.log 2>&1"
} | crontab -
