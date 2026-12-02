#!/bin/sh
# appeler <url> <NOM_DU_SECRET> : POST avec « Authorization: Bearer <secret> », trois tentatives.
# Le secret vient de l'agent chef (GET /agent/config avec AGENT_TOKEN, relu à chaque appel : un changement
# dans son tableau de bord vaut tout de suite) ; à défaut, de /root/.cron-env (ancien env/cron.env).
# Il n'est jamais journalisé.
url="$1"
nom="$2"
lire() { grep "^$1=" /root/.cron-env 2>/dev/null | head -1 | cut -d= -f2-; }
jeton=$(lire AGENT_TOKEN)
hub=$(lire HUB_URL)
secret=""
if [ -n "$jeton" ] && [ -n "$hub" ]; then
  for essai in 1 2 3; do
    secret=$(curl -sS --fail --connect-timeout 10 --max-time 20 -H "Authorization: Bearer $jeton" \
             "$hub/agent/config" 2>/dev/null | jq -r --arg n "$nom" '.valeurs[$n] // empty')
    [ -n "$secret" ] && break
    sleep 20
  done
fi
[ -z "$secret" ] && secret=$(lire "$nom")
if [ -z "$secret" ]; then
  echo "$(date '+%F %T') $url : $nom introuvable (configuration de l'agent chef ou env/cron.env)"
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
