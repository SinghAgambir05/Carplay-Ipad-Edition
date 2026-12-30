Accessory authentication files (optional) go here, copied into the app bundle at build time:
  certificate.p7b   leaf.cer (DER)   private.x963 (P-256: 04 || X || Y || K)

At build time the project copies them from .local/Identity/ (repo root) into this bundle folder.
Put the real files, which only Apple can issue to you, in .local/Identity/ — git ignores that folder.
Without them the app still builds and runs; the dashboard shows the files are missing and the
authenticated pairing path is unavailable. Developer Loopback / Direct TCP test mode needs none of them.
