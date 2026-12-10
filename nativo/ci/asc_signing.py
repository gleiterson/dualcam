"""Assinatura temporária para o envio à App Store, feita só com a chave da API.

  criar  -> gera chave privada + certificado "Apple Distribution" e um perfil
            App Store para com.gleiterson.flowtake, só para este envio.
  limpar -> apaga o perfil e revoga o certificado ao final (o build já enviado
            continua válido; a Apple reassina para TestFlight/App Store).

A chave privada do certificado nasce e morre no servidor do GitHub; nada sai dele.
Lê ISSUER, KEY_ID, ASC_KEY_PATH, RUNNER_TEMP e GITHUB_ENV do ambiente.
"""
import json, os, secrets, sys, time, base64, urllib.request, urllib.error
import jwt
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12, PrivateFormat
from cryptography.hazmat.primitives.serialization.pkcs12 import PBES

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE = "com.gleiterson.flowtake"
TMP = os.environ["RUNNER_TEMP"]
STATE = os.path.join(TMP, "asc_signing.json")


def token():
    key = open(os.environ["ASC_KEY_PATH"]).read()
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ISSUER"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": os.environ["KEY_ID"], "typ": "JWT"})


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        msg = e.read().decode()[:800]
        raise SystemExit(f"Apple respondeu {e.code} em {method} {path}: {msg}")


def env_out(**kv):
    with open(os.environ["GITHUB_ENV"], "a") as f:
        for k, v in kv.items():
            f.write(f"{k}={v}\n")


def criar():
    run = os.environ.get("GITHUB_RUN_NUMBER", str(int(time.time())))
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, f"FlowTake CI {run}")]))
           .sign(key, hashes.SHA256()))
    csr_pem = csr.public_bytes(serialization.Encoding.PEM).decode()

    try:
        cert = call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
            "certificateType": "DISTRIBUTION", "csrContent": csr_pem}}})["data"]
    except SystemExit as e:
        existentes = call("GET", "/certificates?filter[certificateType]=DISTRIBUTION,IOS_DISTRIBUTION&limit=50")["data"]
        nomes = [f'{c["attributes"].get("name")} (vence {c["attributes"].get("expirationDate","?")[:10]})' for c in existentes]
        print(e)
        print("Certificados de distribuição já existentes na conta:", nomes or "nenhum")
        print("Se a conta atingiu o limite, revogue um antigo que não use mais em developer.apple.com > Certificados.")
        sys.exit(1)
    cert_id = cert["id"]
    der = base64.b64decode(cert["attributes"]["certificateContent"])
    certificado = x509.load_der_x509_certificate(der)
    team = certificado.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)[0].value
    if team != os.environ.get("TEAM"):
        print(f"Aviso: o segredo APPLE_TEAM_ID não é o Team ID da conta; usando o do certificado ({team}).")
    state = {"cert_id": cert_id}
    json.dump(state, open(STATE, "w"))
    print("Certificado temporário criado:", cert["attributes"].get("name"), cert_id)

    senha = secrets.token_urlsafe(24)
    enc = (PrivateFormat.PKCS12.encryption_builder().kdf_rounds(50000)
           .key_cert_algorithm(PBES.PBESv1SHA1And3KeyTripleDESCBC).hmac_hash(hashes.SHA1()).build(senha.encode()))
    p12 = pkcs12.serialize_key_and_certificates(b"FlowTake CI", key, certificado, None, enc)
    p12_path = os.path.join(TMP, "dist.p12")
    open(p12_path, "wb").write(p12)

    bundles = call("GET", f"/bundleIds?filter[identifier]={BUNDLE}&filter[platform]=IOS&limit=20")["data"]
    bundle = next((b for b in bundles if b["attributes"]["identifier"] == BUNDLE), None)
    if not bundle:
        sys.exit(f"App ID {BUNDLE} não encontrado na conta.")

    nome = f"FlowTake CI {run}"
    perfil = call("POST", "/profiles", {"data": {"type": "profiles",
        "attributes": {"name": nome, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
                          "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})["data"]
    state["profile_id"] = perfil["id"]
    json.dump(state, open(STATE, "w"))
    uuid = perfil["attributes"]["uuid"]
    pasta = os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles")
    os.makedirs(pasta, exist_ok=True)
    open(os.path.join(pasta, uuid + ".mobileprovision"), "wb").write(base64.b64decode(perfil["attributes"]["profileContent"]))
    print("Perfil App Store temporário criado:", nome, uuid)

    print(f"::add-mask::{senha}")
    env_out(TEAM=team, P12_PATH=p12_path, P12_PASS=senha, PROFILE_UUID=uuid, PROFILE_NAME=nome)


def limpar():
    if not os.path.exists(STATE):
        print("Nada para limpar."); return
    s = json.load(open(STATE))
    if s.get("profile_id"):
        call("DELETE", f"/profiles/{s['profile_id']}"); print("Perfil temporário apagado.")
    if s.get("cert_id"):
        call("DELETE", f"/certificates/{s['cert_id']}"); print("Certificado temporário revogado.")
    os.remove(STATE)


{"criar": criar, "limpar": limpar}[sys.argv[1]]()
