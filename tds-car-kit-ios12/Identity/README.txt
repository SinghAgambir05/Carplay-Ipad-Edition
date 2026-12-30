Build-time copy target for accessory authentication files (certificate.p7b, leaf.cer, private.x963).
The build copies them here from .local/Identity/ at the repo root (git-ignored). Pairing needs them;
Direct TCP test mode does not.
