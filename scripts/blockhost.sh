#!/usr/bin/env bash
#
# blockhost.sh — bloque un ou plusieurs hostnames en entrée ET sortie,
#                sur tous les ports (macOS). Combine /etc/hosts + pf.
#
# Usage :
#   sudo ./blockhost.sh block   hostname.com [1.2.3.4] [10.0.0.0/24] ...
#   sudo ./blockhost.sh unblock
#   sudo ./blockhost.sh status
#
# On peut mélanger hostnames, IP (v4/v6) et CIDR dans les arguments :
#   - un hostname  -> ajouté à /etc/hosts (coupe la résolution) ET à la table pf
#   - une IP/CIDR  -> ajoutée seulement à la table pf (hosts ne gère que des noms)
#
# Notes :
#   - pf résout les hostnames AU CHARGEMENT. Si les IP changent, relance "block".
#   - Une app tapant une IP en dur contourne /etc/hosts mais reste bloquée par pf
#     tant que c'est une des IP résolues/listées au dernier "block".
#   - "block" purge aussi les connexions DÉJÀ ouvertes (pfctl -k) : sinon pf laisse
#     vivre les états existants et ne bloquerait que le nouveau trafic.
#
set -euo pipefail

ANCHOR_NAME="blockhost"
ANCHOR_FILE="/etc/pf.anchors/blockhost"
PF_CONF="/etc/pf.conf"
HOSTS="/etc/hosts"
STORE="/etc/blockhost.hosts"          # mémorise les hostnames bloqués
BEGIN="# >>> blockhost >>>"
END="# <<< blockhost <<<"

die()  { echo "Erreur : $*" >&2; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "à lancer avec sudo."; }

# Vrai si l'argument est une IP (v4/v6) ou un CIDR, faux si c'est un hostname.
is_ip() {
  case "$1" in
    *:*)       return 0 ;;   # IPv6 (contient ":")
    */*)       return 0 ;;   # CIDR (contient "/")
    *[!0-9.]*) return 1 ;;   # contient une lettre => hostname
    *.*.*.*)   return 0 ;;   # IPv4
    *)         return 1 ;;
  esac
}

# Supprime le bloc entre les marqueurs dans un fichier (BSD sed).
strip_markers() {
  local file="$1"
  [ -f "$file" ] || return 0
  sed -i '' "/^${BEGIN}\$/,/^${END}\$/d" "$file"
}

flush_dns() {
  dscacheutil -flushcache 2>/dev/null || true
  killall -HUP mDNSResponder 2>/dev/null || true
}

# Coupe les connexions DÉJÀ établies vers/depuis les IP bloquées.
# Sans ça, pf laisse vivre les états existants (seul le nouveau trafic est bloqué).
kill_states() {
  local ips ip anysrc n=0
  ips="$(pfctl -a "$ANCHOR_NAME" -t "$ANCHOR_NAME" -T show 2>/dev/null | awk '{print $1}')"
  [ -n "$ips" ] || return 0
  for ip in $ips; do
    case "$ip" in *:*) anysrc="::/0" ;; *) anysrc="0.0.0.0/0" ;; esac
    pfctl -k "$ip"            >/dev/null 2>&1 || true   # états venant de l'IP (entrant)
    pfctl -k "$anysrc" -k "$ip" >/dev/null 2>&1 || true # états allant vers l'IP (sortant)
    n=$((n+1))
  done
  echo "États pf purgés pour $n adresse(s)."
}

cmd_block() {
  need_root
  shift || true
  [ "$#" -ge 1 ] || die "donne au moins un hostname. Ex : sudo $0 block hostname.com"
  local hosts=("$@")

  # 1) /etc/hosts — coupe la résolution (seulement pour les hostnames)
  strip_markers "$HOSTS"
  {
    echo "$BEGIN"
    for h in "${hosts[@]}"; do
      if is_ip "$h"; then continue; fi   # une IP/CIDR n'a rien à faire dans /etc/hosts
      echo "0.0.0.0 $h"
      echo ":: $h"
    done
    echo "$END"
  } >> "$HOSTS"

  # 2) Anchor pf — filtre paquet, in + out, tous ports
  {
    echo "table <${ANCHOR_NAME}> persist { ${hosts[*]} }"
    echo "block drop quick from any to <${ANCHOR_NAME}>"
    echo "block drop quick from <${ANCHOR_NAME}> to any"
  } > "$ANCHOR_FILE"

  # Référence l'anchor dans pf.conf (en fin de fichier : après nat/rdr, OK)
  strip_markers "$PF_CONF"
  {
    echo "$BEGIN"
    echo "anchor \"${ANCHOR_NAME}\""
    echo "load anchor \"${ANCHOR_NAME}\" from \"${ANCHOR_FILE}\""
    echo "$END"
  } >> "$PF_CONF"

  # Mémorise pour "status"
  printf '%s\n' "${hosts[@]}" > "$STORE"

  # (Re)charge et active pf
  pfctl -f "$PF_CONF"
  pfctl -e 2>/dev/null || true   # déjà activé => pas grave

  kill_states   # coupe aussi les connexions déjà ouvertes
  flush_dns

  echo "Bloqués : ${hosts[*]}"
  echo "IP résolues et bloquées par pf :"
  pfctl -a "$ANCHOR_NAME" -t "$ANCHOR_NAME" -T show 2>/dev/null || echo "  (aucune IP résolue)"
}

cmd_unblock() {
  need_root
  strip_markers "$HOSTS"
  strip_markers "$PF_CONF"
  rm -f "$ANCHOR_FILE" "$STORE"

  # Recharge pf sans notre anchor ; vide la table par sécurité
  pfctl -a "$ANCHOR_NAME" -T flush 2>/dev/null || true
  pfctl -f "$PF_CONF"

  flush_dns
  echo "Déblocage effectué."
}

cmd_status() {
  echo "== /etc/hosts =="
  sed -n "/^${BEGIN}\$/,/^${END}\$/p" "$HOSTS" 2>/dev/null || true
  echo
  echo "== hostnames bloqués =="
  [ -f "$STORE" ] && cat "$STORE" || echo "(aucun)"
  echo
  echo "== règles pf (anchor ${ANCHOR_NAME}) =="
  pfctl -a "$ANCHOR_NAME" -s rules 2>/dev/null || echo "(anchor absent)"
  echo
  echo "== IP bloquées =="
  pfctl -a "$ANCHOR_NAME" -t "$ANCHOR_NAME" -T show 2>/dev/null || echo "(aucune)"
  echo
  echo "== pf actif ? =="
  pfctl -s info 2>/dev/null | head -1 || true
}

case "${1:-}" in
  block)   cmd_block "$@" ;;
  unblock) cmd_unblock ;;
  status)  cmd_status ;;
  *) echo "Usage: sudo $0 {block <hostname...>|unblock|status}"; exit 1 ;;
esac
