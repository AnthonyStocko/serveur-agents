#!/bin/sh
# appeler <url> <NOM_DU_SECRET> : POST avec « Authorization: Bearer <secret> », trois tentatives.
# Le secret est lu dans /root/.cron-env (rempli au démarrage du conteneur) et n'est jamais journalisé.
url="$1"
nom="$2"
secret=$(grep "^$nom=" /root/.cron-env 2>/dev/null | head -1 | cut -d= -f2-)
if [ -z "$secret" ]; then
  echo "$(date '+%F %T') $url : $nom absent de env/cron.env"
  exit 1
fi
for tentative in 1 2 3; do
  code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 20 --max-time 120 -X POST \
         -H "Authorization: Bearer $secret" "$url" || true)
  echo "$(date '+%F %T') $url : tentative $tentative, HTTP $code"
  case "$code" in 200|202) exit 0 ;; esac
  sleep 60
done
exit 1
