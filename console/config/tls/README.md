# Cloudflare Origin CA roots

Public certificates. They are what the console's origin certificate (`TLS_CERT`) is signed by. The deploy uses them to check that certificate before deploying, and `bin/deploy-pause` uses them to trust the origin when it calls `/deploy/pause` over the LAN (P1-DEPLOY).

They are the same files Fleet Security ships in `agent/trust/`, as Cloudflare publishes them:

- `cloudflare-origin-ecc.pem`: SHA-256 `AA:63:69:7A:22:76:4B:67:B2:13:4C:E1:4C:B5:69:0E:A3:36:94:0B:93:98:61:13:F4:95:45:91:78:32:D8:0D`, valid until 15 Aug 2029.
- `cloudflare-origin-rsa.pem`: SHA-256 `D3:C7:E8:5C:91:70:7F:C0:A1:2A:BC:5D:88:26:67:47:AA:4F:A8:E7:B1:62:F6:33:FF:B3:C9:D9:89:94:76:20`, valid until 15 Aug 2029.
