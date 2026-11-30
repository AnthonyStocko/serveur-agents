#!/usr/bin/env bash
# Publie les agents en HTTPS sur ton réseau Tailscale uniquement (pas sur Internet) :
#   https://serveur-agents.<ton-réseau>.ts.net          -> agent perso (appli du téléphone, notifications)
#   https://serveur-agents.<ton-réseau>.ts.net:8443     -> agent chef
#   https://serveur-agents.<ton-réseau>.ts.net:9443     -> agent emploi
# Le HTTPS est nécessaire aux notifications et à l'installation de l'appli sur le téléphone.
# Prérequis, une seule fois : console Tailscale > DNS > activer MagicDNS et « HTTPS Certificates ».
set -euo pipefail

sudo tailscale serve --bg --https=443  http://127.0.0.1:8000
sudo tailscale serve --bg --https=8443 http://127.0.0.1:8770
sudo tailscale serve --bg --https=9443 http://127.0.0.1:8765
sudo tailscale serve --bg --https=10443 http://127.0.0.1:8790
# API en lecture de l'agent devops (jeton exigé), pour l'agent développeur pendant une demande
sudo tailscale serve --bg --https=11443 http://127.0.0.1:8796
tailscale serve status
