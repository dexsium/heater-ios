"""Offline signing for ESP32. Windows DPAPI, scoped to the current user."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

from cryptography.hazmat.primitives import hashes, serialization as ser
from cryptography.hazmat.primitives.asymmetric import ec
import win32crypt

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from remote_control.ota import TARGET, MAX_SIZE, canonical, identity

KEY = ROOT / '.tools/ota-private/publisher.dpapi'
PUBLIC = ROOT / 'firmware/ota_public_key.h'


def public_header(key):
    pem = key.public_key().public_bytes(ser.Encoding.PEM, ser.PublicFormat.SubjectPublicKeyInfo).decode()
    return '#pragma once\nstatic const char OTA_PUBLIC_KEY[] = R"PEM(' + pem + ')PEM";\n'


def init_key():
    if KEY.exists() or PUBLIC.exists():
        raise SystemExit('Key already configured. Refusing to replace the OTA trust anchor.')
    KEY.parent.mkdir(parents=True, exist_ok=True)
    key = ec.generate_private_key(ec.SECP256R1())
    der = key.private_bytes(ser.Encoding.DER, ser.PrivateFormat.PKCS8, ser.NoEncryption())
    with KEY.open('xb') as f:
        f.write(win32crypt.CryptProtectData(der, 'Heater firmware publisher', None, None, None, 1))
    PUBLIC.write_text(public_header(key), encoding='ascii', newline='\n')


def sign(binary, output):
    private = win32crypt.CryptUnprotectData(KEY.read_bytes(), None, None, None, 1)[1]
    key = ser.load_der_private_key(private, password=None)
    header = public_header(key)
    if header != PUBLIC.read_text(encoding='ascii'):
        raise SystemExit('Wrong signing key')
    image = binary.read_bytes()
    tags = re.findall(rb'heater-esp32-4m-v1\|(\d+\.\d+\.\d+)\|([1-9]\d*)\x00', image)
    if (not image.startswith(b'\xe9') or len(image) > MAX_SIZE or len(tags) != 1
            or header.split('R"PEM(')[1].split(')PEM"')[0].encode() not in image):
        raise SystemExit('Expected a compatible Heater WROOM firmware.bin')
    version, build = tags[0]
    item = dict(version=version.decode(), build=int(build), size=len(image), target=TARGET,
                sha256=hashlib.sha256(image).hexdigest())
    identity(item)
    sig = key.sign(canonical(item), ec.ECDSA(hashes.SHA256()))
    key.public_key().verify(sig, canonical(item), ec.ECDSA(hashes.SHA256()))
    item['signature'] = sig.hex()
    output.mkdir(parents=True, exist_ok=True)
    dest = output / (str(item['build']) + '.bin')
    if dest.exists() and dest.read_bytes() != image:
        raise SystemExit('Different binary with same build. Bump build before signing.')
    dest.write_bytes(image)
    tmp = output / 'latest.json.tmp'
    tmp.write_text(json.dumps(item, separators=(',', ':')) + '\n', encoding='ascii')
    tmp.replace(output / 'latest.json')
    print(item['version'], item['build'], item['size'], item['sha256'])


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--initialize', action='store_true')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / '.tools/ota-release')
    args = parser.parse_args()
    if args.initialize and not args.binary:
        init_key()
    elif args.binary and not args.initialize:
        sign(args.binary, args.output)
    else:
        parser.error('choose --initialize OR --binary')
