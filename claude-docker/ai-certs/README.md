# ai-certs — extra root CAs for the sandbox images

On a network that inspects HTTPS (Zscaler, Netskope, a company proxy or VPN),
Claude Code inside the sandbox fails with `SELF_SIGNED_CERT_IN_CHAIN`: your Mac
trusts the company's root certificate, the containers don't.

Put that root certificate here, as a PEM file (`.crt` or `.pem`), and rebuild:

```bash
# Find the company root in Keychain Access (System / System Roots) and use
# File → Export Items… as .pem, or:
security find-certificate -a -p -c "<name of the root>" \
  /Library/Keychains/System.keychain > ai-certs/company-root-ca.pem

./ai-scripts/start-cli.sh --update     # rebuilds the images
```

Both images (`Dockerfile.ai-sandbox`, `Dockerfile.ai-sandbox-android`) run
`install.sh` at build time. The certificates are then trusted by Claude Code,
npm, git and curl, and by Gradle in the Android image.

- Certificates only: a file containing a private key fails the build.
- Several certificates in one file (root + intermediates) are fine.
- No files here: the images build exactly as before.
- Certificate files are git-ignored, so they never land in the repo.
- After replacing a certificate, rebuild again (`start-cli.sh --update`).
