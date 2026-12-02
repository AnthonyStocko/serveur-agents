#!/usr/bin/env bash
# Passe un agent à la configuration fournie par l'agent chef (coffre chiffré) :
#   ./migrer-configuration.sh agent-manager    # d'abord l'agent chef (CONFIG_MASTER_KEY doit être dans son .env)
#   ./migrer-configuration.sh agent-perso       # puis, dans n'importe quel ordre :
#   ./migrer-configuration.sh agent-emploi
#   ./migrer-configuration.sh agent-famille
#   ./migrer-configuration.sh agent-devops
#   ./migrer-configuration.sh cron              # en dernier : ses secrets sont déduits de ceux des agents
#   ./migrer-configuration.sh tout              # tout ce qui précède, dans cet ordre
#
# 1. importe les valeurs de env/<agent>.env dans le coffre de l'agent chef (chiffrées ; HUB_TOKEN n'est importé
#    que pour l'agent chef, qui le fournit aux autres ; rien pour cron, dont les secrets sont déduits) ;
# 2. pour un autre agent que l'agent chef, lui crée son jeton AGENT_TOKEN ;
# 3. réécrit env/<agent>.env avec le seul câblage, et range l'ancien fichier dans env/avant-coffre/ ;
# 4. redémarre l'agent, qui lit désormais sa configuration chez l'agent chef.
# Après vérification, supprime env/avant-coffre/ (il contient les anciens secrets en clair).
set -euo pipefail
cd "$(dirname "$0")"

service="${1:-}"
if [ "$service" = tout ]; then
  for s in agent-manager agent-perso agent-emploi agent-famille agent-devops cron; do
    "$0" "$s" || exit 1
  done
  exit 0
fi
case "$service" in
  agent-manager) cle=manager ;;
  agent-perso) cle=perso ;;
  agent-emploi) cle=emploi ;;
  agent-famille) cle=famille ;;
  agent-devops) cle=devops ;;
  cron) cle=cron ;;
  *) echo "Usage : $0 agent-manager|agent-perso|agent-emploi|agent-famille|agent-devops|cron|tout"; exit 2 ;;
esac
fichier="env/$service.env"
[ -s "$fichier" ] || { echo "$fichier introuvable."; exit 1; }
if [ "$service" = agent-manager ] && ! grep -qE "^CONFIG_MASTER_KEY=..+" "$fichier"; then
  echo "Ajoute d'abord CONFIG_MASTER_KEY dans $fichier :"
  echo "  docker compose run --rm --no-deps agent-manager python configuration.py cle"
  echo "puis : docker compose up -d agent-manager"
  exit 1
fi
if grep -qE "^AGENT_TOKEN=..+" "$fichier"; then
  echo "$service lit déjà sa configuration chez l'agent chef."
  exit 0
fi

if [ "$cle" = cron ]; then
  echo "== cron : rien à importer (ses secrets sont déduits du CRON_SECRET de chaque agent)"
elif [ "$cle" = manager ]; then
  echo "== Import de $fichier dans le coffre de l'agent chef"
  docker compose exec -T agent-manager python configuration.py importer "$cle" < "$fichier"
else
  echo "== Import de $fichier dans le coffre de l'agent chef"
  grep -v "^HUB_TOKEN=" "$fichier" | docker compose exec -T agent-manager python configuration.py importer "$cle"
fi

mkdir -p env/avant-coffre && chmod 700 env/avant-coffre
cp -p "$fichier" "env/avant-coffre/$service.env.$(date +%Y%m%d-%H%M%S)"

umask 077
if [ "$service" = agent-manager ]; then
  {
    echo "# Le reste de la configuration est dans le coffre (carte « Configuration » du tableau de bord)."
    grep -E "^(CONFIG_MASTER_KEY|DATABASE_URL)=" "$fichier"
  } > "$fichier.nouveau"
else
  jeton="$(docker compose exec -T agent-manager python configuration.py jeton "$cle" | tr -d '\r')"
  {
    echo "# Configuration fournie par l'agent chef (carte « Configuration » > $service)."
    echo "AGENT_TOKEN=$jeton"
  } > "$fichier.nouveau"
fi
mv "$fichier.nouveau" "$fichier"
chmod 600 "$fichier"

echo "== Redémarrage de $service"
docker compose up -d --force-recreate --no-deps "$service"
sleep 5
docker compose logs --tail 20 "$service" | grep -i "configuration" || true
echo
echo "Vérifie $service, puis supprime env/avant-coffre/ (anciens secrets en clair)."
