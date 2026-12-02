+++
id = "inv:content-addressed-claims"
title = "Claims are content-addressed"
+++
Every invariant is a prose claim whose identity is the git blob sha of this
file, not a label a reader has to trust. A feature that pins an invariant
records that sha, so rewriting the claim changes the address and every pin on
the old one reports drift until it is re-pinned deliberately.
