#!/usr/bin/env bash
# Creates a local, self-signed code-signing identity for development builds, once.
#
#   ./scripts/dev-signing.sh           create it (does nothing if it exists)
#   ./scripts/dev-signing.sh --remove  delete it
#
# Why: an ad-hoc signature changes with every build, and macOS ties a permission such
# as Accessibility to the signature, so it forgets the grant after each rebuild. A
# build signed with this identity keeps the same designated requirement, so a grant
# survives rebuilds. build-app.sh signs with it when it exists, ad hoc otherwise.
#
# The identity lives in its own keychain file (not your login keychain), with an empty
# password so builds can sign without a prompt, and it is trusted for code signing only
# (in your user trust settings; macOS asks for your password once). It is added to the
# end of your keychain search list, because codesign only finds identities there. Any
# program running as you can use it to sign code as this app; --remove deletes it, its
# trust setting and its search-list entry.
set -euo pipefail

DIR="$HOME/Library/Developer/LocalhostControlCenter"
KEYCHAIN="$DIR/dev-signing.keychain-db"
IDENTITY="Localhost Control Center Development"
OPENSSL=/usr/bin/openssl   # LibreSSL: its PKCS#12 output is what `security import` reads

if [[ "${1:-}" == "--remove" ]]; then
  if [[ -f "$KEYCHAIN" ]]; then
    CERT="$(mktemp)"
    security find-certificate -c "$IDENTITY" -p "$KEYCHAIN" > "$CERT"
    security remove-trusted-cert "$CERT" || true
    rm -f "$CERT"
    # Drop it from the keychain search list, keeping the others.
    others=()
    while IFS= read -r entry; do
      entry="${entry//\"/}"; entry="${entry#"${entry%%[![:space:]]*}"}"
      [[ -n "$entry" && "$entry" != "$KEYCHAIN" ]] && others+=("$entry")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "${others[@]}"
    security delete-keychain "$KEYCHAIN"
    echo "Removed $KEYCHAIN"
  else
    echo "No development identity at $KEYCHAIN"
  fi
  exit 0
fi

# codesign resolves an identity only in keychains on the user's search list: add this
# one after the keychains already there.
add_to_search_list() {
  local entries=() entry
  while IFS= read -r entry; do
    entry="${entry//\"/}"; entry="${entry#"${entry%%[![:space:]]*}"}"
    [[ -z "$entry" ]] && continue
    [[ "$entry" == "$KEYCHAIN" ]] && return 0
    entries+=("$entry")
  done < <(security list-keychains -d user)
  security list-keychains -d user -s "${entries[@]}" "$KEYCHAIN"
}

if [[ -f "$KEYCHAIN" ]]; then
  add_to_search_list
  echo "Development identity exists: \"$IDENTITY\" in $KEYCHAIN"
  exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
WORK="$(mktemp -d)"
trap 'rm -f "$WORK"/key.pem "$WORK"/cert.pem "$WORK"/identity.p12 "$WORK"/openssl.cnf; rmdir "$WORK"' EXIT

cat > "$WORK/openssl.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Localhost Control Center Development
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/openssl.cnf" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
P12_PASSWORD="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$IDENTITY" \
  -out "$WORK/identity.p12" -passout "pass:$P12_PASSWORD"

security create-keychain -p "" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # no auto-lock
security unlock-keychain -p "" "$KEYCHAIN"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
# Let codesign use the key without asking.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null
chmod 600 "$KEYCHAIN"
# codesign only signs with a trusted identity: trust this one for code signing only
# (your user trust settings; macOS asks for your password once).
echo "macOS will ask for your password to trust it for code signing."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"
add_to_search_list

echo "Created \"$IDENTITY\" in $KEYCHAIN"
