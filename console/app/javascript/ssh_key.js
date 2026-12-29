// An Ed25519 pair as OpenSSH writes one (SSH-KEYS): the private half as "openssh-key-v1" without a passphrase, the public half as
// its one line. The format is PROTOCOL.key in OpenSSH's source: strings and numbers, each string after its length.
const TYPE = "ssh-ed25519"
const bytes = (text) => new TextEncoder().encode(text)
const base64 = (data) => btoa(String.fromCharCode(...data))
const unbase64url = (text) => Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (letter) => letter.charCodeAt(0))

function join(...parts) {
  const whole = new Uint8Array(parts.reduce((size, part) => size + part.length, 0))
  parts.reduce((at, part) => { whole.set(part, at); return at + part.length }, 0)
  return whole
}

function number(value) {
  const out = new Uint8Array(4)
  new DataView(out.buffer).setUint32(0, value)
  return out
}

const string = (data) => join(number(data.length), data)

export async function makePair(comment) {
  const pair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"])
  const { d, x } = await crypto.subtle.exportKey("jwk", pair.privateKey)
  const seed = unbase64url(d)
  const point = unbase64url(x)
  const publicBlob = join(string(bytes(TYPE)), string(point))
  const check = crypto.getRandomValues(new Uint8Array(4)) // twice: how ssh-keygen sees that it read the key right
  let secret = join(check, check, string(bytes(TYPE)), string(point), string(join(seed, point)), string(bytes(comment)))
  secret = join(secret, Uint8Array.from({ length: (8 - (secret.length % 8)) % 8 }, (_, i) => i + 1))
  const file = join(bytes("openssh-key-v1\0"), string(bytes("none")), string(bytes("none")), string(new Uint8Array()), number(1), string(publicBlob), string(secret))
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", publicBlob))
  return {
    privateKey: `-----BEGIN OPENSSH PRIVATE KEY-----\n${base64(file).match(/.{1,70}/g).join("\n")}\n-----END OPENSSH PRIVATE KEY-----\n`,
    publicKey: `${TYPE} ${base64(publicBlob)}`,
    fingerprint: `SHA256:${base64(digest).replace(/=+$/, "")}`
  }
}
