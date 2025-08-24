#!/usr/bin/env bash
# 
set -euo pipefail

KRB_CONF="/etc/krb5.conf"
KRB_CONF_ORIG="/etc/krb5.conf.orig"
HOSTS_FILE="/etc/hosts"

die() { echo "[-] $*" >&2; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "Execute como root (sudo)."; }

restore_default() {
  need_root
  if [[ -f "$KRB_CONF_ORIG" ]]; then
    cp -f "$KRB_CONF_ORIG" "$KRB_CONF"
    echo "[+] Restaurado $KRB_CONF a partir de $KRB_CONF_ORIG"
  else
    cat > "$KRB_CONF" <<'EOF'
[libdefaults]
	default_realm = LOCALDOMAIN
	dns_lookup_realm = true
	dns_lookup_kdc = true
EOF
    echo "[!] $KRB_CONF_ORIG não existe; escrevi um default mínimo."
  fi
  exit 0
}

discover_kdc() {
  local domain="$1"
  if command -v host >/dev/null 2>&1; then
    host -t SRV _kerberos._udp."$domain" 2>/dev/null \
      | awk '/has SRV record/ {print $NF}' | sed 's/\.$//' | head -n1 || true
  elif command -v dig >/dev/null 2>&1; then
    dig +short SRV _kerberos._udp."$domain" 2>/dev/null \
      | awk '{print $4}' | sed 's/\.$//' | head -n1 || true
  fi
}

append_hosts_entry() {
  local ip="$1"
  local domain="$2"
  local shortname
  shortname="$(echo "$domain" | cut -d. -f1)"

  need_root

  # Verifica se já existe alguma entrada com o mesmo IP e domínio
  if grep -qE "^\s*$ip\s+.*\b$domain\b" "$HOSTS_FILE"; then
    echo "[*] Entrada já existe em $HOSTS_FILE: $ip $domain"
    return
  fi

  echo -e "\n# Adicionado por krb5ctl.sh\n$ip\t$domain $shortname" >> "$HOSTS_FILE"
  echo "[+] Entrada adicionada ao $HOSTS_FILE: $ip $domain $shortname"
}

write_conf() {
  local domain="$1"
  local kdc="$2"

  need_root
  if [[ ! -f "$KRB_CONF_ORIG" ]]; then
    cp -f "$KRB_CONF" "$KRB_CONF_ORIG" 2>/dev/null || true
    if [[ -f "$KRB_CONF" ]]; then
      echo "[+] Backup do original em $KRB_CONF_ORIG"
    else
      echo "[!] $KRB_CONF não existia; nenhum backup criado."
    fi
  fi

  local realm
  realm="$(echo "$domain" | tr '[:lower:]' '[:upper:]')"

  if [[ -z "$kdc" ]]; then
    kdc="$(discover_kdc "$domain" || true)"
    [[ -z "$kdc" ]] && kdc="$domain"
  fi

  local tmp
  tmp="$(mktemp)"

  cat > "$tmp" <<EOF
[libdefaults]
	default_realm = ${realm}
	dns_lookup_realm = false
	dns_lookup_kdc = false
	ticket_lifetime = 24h
	forwardable = yes
	default_tkt_enctypes = aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96
	default_tgs_enctypes = aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96
	permitted_enctypes   = aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96

[realms]
	${realm} = {
		kdc = ${kdc}
	}

[domain_realm]
	.${domain} = ${realm}
	${domain}  = ${realm}
EOF

  install -m 0644 "$tmp" "$KRB_CONF"
  rm -f "$tmp"
  echo "[+] Escrito $KRB_CONF para o domínio '${domain}' (REALM ${realm}) com KDC '${kdc}'"

  # Se o KDC é IP, adiciona a entrada no hosts
  if [[ "$kdc" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    append_hosts_entry "$kdc" "$domain"
  fi
}

# ---------------- main ----------------
if [[ "${1:-}" == "--default" ]]; then
  restore_default
fi

if [[ $# -lt 1 ]]; then
  cat >&2 <<USAGE
Uso:
  sudo $0 <dominio> [--kdc <host|ip>]
  sudo $0 --default

Exemplos:
  sudo $0 rustykey.htb
  sudo $0 rustykey.htb --kdc 10.10.11.75
USAGE
  exit 1
fi

DOMAIN=""
KDC=""

DOMAIN="$1"; shift || true
while [[ $# -gt 0 ]]; do
  case "$1" in
    --kdc)
      shift; KDC="${1:-}"; [[ -z "$KDC" ]] && die "Faltou argumento para --kdc"
      ;;
    --default)
      restore_default
      ;;
    *)
      die "Argumento desconhecido: $1"
      ;;
  esac
  shift || true
done

echo "$DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$' || die "Domínio inválido: $DOMAIN"

write_conf "$DOMAIN" "$KDC"
