#!/usr/bin/env bash
#
# blockhost.sh — bloque un ou plusieurs hostnames en entrée ET sortie,
#                sur tous les ports (macOS). Combine /etc/hosts + pf.
#
# Usage :
#   sudo ./blockhost.sh block   hostname.com [1.2.3.4] [10.0.0.0/24] ...
#   sudo ./blockhost.sh unblock
#   sudo ./blockhost.sh status              # liste indexée + état pf
#   sudo ./blockhost.sh inspect <N>         # ce qui se passe pour la cible n°N
#
# On peut mélanger hostnames, IP (v4/v6) et CIDR dans les arguments :
#   - un hostname  -> ajouté à /etc/hosts (coupe la résolution) ET à la table pf
#   - une IP/CIDR  -> ajoutée seulement à la table pf (hosts ne gère que des noms)
#
# Notes :
#   - Les hostnames sont résolus en IP par dig au moment du "block" (dig ignore
#     /etc/hosts ; sinon pf lirait notre propre entrée hosts et récupérerait
#     0.0.0.0 -> table vide). Si les IP changent, relance "block".
#   - Une app tapant une IP en dur contourne /etc/hosts mais reste bloquée par pf
#     tant que c'est une des IP résolues/listées au dernier "block".
#   - "block" purge aussi les connexions DÉJÀ ouvertes (pfctl -k) : sinon pf laisse
#     vivre les états existants et ne bloquerait que le nouveau trafic.
#   - Les règles utilisent "block drop log" : chaque paquet bloqué part sur pflog0,
#     ce que "inspect" lit en direct via tcpdump.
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

# Renvoie les IP d'une cible : elle-même si IP/CIDR, sinon résolution DNS live
# (A + AAAA). Les lignes CNAME de dig se terminent par un point, on les jette.
ips_for_target() {
  local t="$1"
  if is_ip "$t"; then
    printf '%s\n' "$t"
  else
    { dig +short "$t" A; dig +short "$t" AAAA; } 2>/dev/null | grep -Ev '[.]$'
  fi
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
  # Résout chaque hostname en IP via dig. IMPORTANT : dig ignore /etc/hosts, alors
  # que pf (getaddrinfo au chargement) le lit et récupérerait 0.0.0.0 à cause de
  # NOTRE propre entrée hosts -> table vide. On met donc des IP dans la table.
  local ip_entries="" hostnames="" resolved t ip
  for t in "$@"; do
    if is_ip "$t"; then
      ip_entries="$ip_entries $t"
    else
      hostnames="$hostnames $t"
      resolved="$(ips_for_target "$t")"
      [ -n "$resolved" ] || echo "AVERTISSEMENT : '$t' ne résout vers aucune IP (bloqué via /etc/hosts uniquement)."
      for ip in $resolved; do ip_entries="$ip_entries $ip"; done
    fi
  done

  # 1) /etc/hosts — coupe la résolution par nom (hostnames uniquement)
  strip_markers "$HOSTS"
  {
    echo "$BEGIN"
    for h in $hostnames; do
      echo "0.0.0.0 $h"
      echo ":: $h"
    done
    echo "$END"
  } >> "$HOSTS"

  # 2) Anchor pf — table d'IP RÉSOLUES ; règles in + out, tous ports/protocoles.
  #    "log" => les paquets bloqués sont journalisés sur pflog0 (lu par "inspect").
  {
    echo "table <${ANCHOR_NAME}> persist {$ip_entries }"
    echo "block drop log quick from any to <${ANCHOR_NAME}>"
    echo "block drop log quick from <${ANCHOR_NAME}> to any"
  } > "$ANCHOR_FILE"

  # Référence l'anchor dans pf.conf (en fin de fichier : après nat/rdr, OK)
  strip_markers "$PF_CONF"
  {
    echo "$BEGIN"
    echo "anchor \"${ANCHOR_NAME}\""
    echo "load anchor \"${ANCHOR_NAME}\" from \"${ANCHOR_FILE}\""
    echo "$END"
  } >> "$PF_CONF"

  # Mémorise les cibles d'origine pour "status"/"inspect"
  printf '%s\n' "$@" > "$STORE"

  # (Re)charge et active pf
  pfctl -f "$PF_CONF"
  pfctl -e 2>/dev/null || true   # déjà activé => pas grave

  kill_states   # coupe aussi les connexions déjà ouvertes
  flush_dns

  echo "Bloqués : $*"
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
  echo "== cibles bloquées (index) =="
  [ -f "$STORE" ] && [ -s "$STORE" ] && nl -ba -w2 -s'. ' "$STORE" || echo "(aucune)"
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

# inspect <N> — ce qui se passe réellement pour la cible n°N de la liste :
# IP actuelles, présence dans la table pf, compteurs de paquets bloqués,
# sockets ouverts vers ces IP, puis les tentatives bloquées en direct (pflog0).
cmd_inspect() {
  need_root
  shift || true
  local idx="${1:-}"
  [ -f "$STORE" ] && [ -s "$STORE" ] || die "aucune cible enregistrée. Lance 'block' d'abord."
  if [ -z "$idx" ]; then
    echo "Précise un index. Cibles :"; nl -ba -w2 -s'. ' "$STORE"; exit 1
  fi
  case "$idx" in *[!0-9]*|'') die "index invalide : '$idx' (attendu un nombre)." ;; esac

  local target; target="$(awk -v n="$idx" 'NR==n' "$STORE")"
  [ -n "$target" ] || die "index $idx hors liste (voir 'blockhost status')."

  echo "== cible #$idx =="
  echo "$target"
  echo

  local ips; ips="$(ips_for_target "$target")"
  echo "== IP actuelles (résolution live) =="
  [ -n "$ips" ] && echo "$ips" || echo "(aucune résolution)"
  echo

  echo "== présence dans la table pf =="
  if [ -n "$ips" ]; then
    for ip in $ips; do
      if pfctl -a "$ANCHOR_NAME" -t "$ANCHOR_NAME" -T test "$ip" >/dev/null 2>&1; then
        echo "$ip : dans la table (bloquée)"
      else
        echo "$ip : PAS dans la table — relance 'block' pour re-résoudre"
      fi
    done
  else
    echo "(rien à tester)"
  fi
  echo

  echo "== compteurs pf, paquets/octets bloqués (toute la table) =="
  pfctl -a "$ANCHOR_NAME" -t "$ANCHOR_NAME" -T show -v 2>/dev/null || echo "(indispo)"
  echo

  echo "== sockets en cours vers ces IP (lsof) =="
  local shown=0 out
  for ip in $ips; do
    out="$(lsof -nP -i "@$ip" 2>/dev/null || true)"
    [ -n "$out" ] && { echo "$out"; shown=1; }
  done
  [ "$shown" = 0 ] && echo "(aucun socket ouvert vers ces IP)"
  echo

  echo "== tentatives bloquées EN DIRECT (pflog0, Ctrl-C pour arrêter) =="
  if [ -z "$ips" ]; then echo "(pas d'IP à écouter)"; return 0; fi
  if ! ifconfig pflog0 >/dev/null 2>&1; then
    ifconfig pflog0 create >/dev/null 2>&1 || true   # certains macOS ne le créent pas d'office
  fi
  if ! ifconfig pflog0 >/dev/null 2>&1; then
    echo "pflog0 indisponible (création impossible). Live tail impossible ; les compteurs pf ci-dessus font foi."
    return 0
  fi
  # Si les règles chargées ne loguent pas, rien n'arrivera sur pflog0.
  if ! pfctl -a "$ANCHOR_NAME" -s rules 2>/dev/null | grep -q 'log'; then
    echo "ATTENTION : les règles chargées ne loguent pas encore."
    echo "Relance 'sudo $0 block <cibles>' pour recharger avec les règles 'log', puis réessaie."
    echo
  fi
  local filter="" first=1
  for ip in $ips; do
    if [ "$first" = 1 ]; then filter="host $ip"; first=0; else filter="$filter or host $ip"; fi
  done
  echo "> tcpdump -n -e -ttt -i pflog0 $filter"
  tcpdump -n -e -ttt -i pflog0 $filter || true   # erreur réelle affichée, plus de 2>/dev/null
}

case "${1:-}" in
  block)   cmd_block "$@" ;;
  unblock) cmd_unblock ;;
  status)  cmd_status ;;
  inspect) cmd_inspect "$@" ;;
  *) echo "Usage: sudo $0 {block <hostname...>|unblock|status|inspect <N>}"; exit 1 ;;
esac
