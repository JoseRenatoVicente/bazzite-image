#!/bin/bash
# Check that the policy shipped in IMAGE accepts the published, signed REMOTE
# image, and rejects it when the trusted key is a different one.
set -euo pipefail

image=$1
remote=$2
key=/etc/pki/containers/bazzite-image.pub

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

copy() {
    podman run --rm --pull=never "$@" "$image" \
        skopeo copy "docker://$remote" dir:/var/tmp/verified
}

echo "Pulling $remote with the shipped policy"
copy

openssl ecparam -name prime256v1 -genkey -noout -out "$work/other.key"
openssl ec -in "$work/other.key" -pubout -out "$work/other.pub"
chmod 0755 "$work"
echo "Pulling $remote while trusting an unrelated key; this must be refused"
if copy --volume "$work/other.pub:$key:ro" 2>"$work/error.log"; then
    echo "ERROR: an image with an untrusted signature was accepted" >&2
    exit 1
fi
cat "$work/error.log"
grep -qi 'signature' "$work/error.log"
echo "Signature policy OK"
