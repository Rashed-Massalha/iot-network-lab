# sensors/mode/

Holds one file, `transport`, with the sensors' MQTT transport mode (Phase 6):

| content | port | sensor uses |
|---|---|---|
| `plain` (or no file) | 1883 | access token, no encryption |
| `tls` | 8883 | access token inside TLS; checks ThingsBoard's certificate against the lab CA |
| `x509` | 8883 | its own client certificate (`pki/sensors/<device>/`), no token |

The folder is bind-mounted read-only into every sensor (`/sensors/mode`); each sensor reads
the file before every connect. Do not edit it by hand: `security/mqtt-tls.sh` and
`security/x509.sh` write it and make each sensor reconnect once. The file is git-ignored
(runtime state); this README keeps the folder in git, so the bind mount always has a source.
