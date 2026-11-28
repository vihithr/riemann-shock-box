# Provenance and verification boundary

This page connects the files in this package to their public sources and separates
recorded evidence from checks repeated during a particular release. It is a
provenance bridge, not a new mathematical certificate.

## Exports

The public reference page is the MIT short-GRH review page:
<https://math.mit.edu/~drew/shortgrh/>. Its published checksum manifest is
<https://math.mit.edu/~drew/shortgrh/exports.sha256>.

| Package file | Bytes | SHA-256 | Identity |
|---|---:|---|---|
| `export-1.ndjson` | 4,485,867,644 | `baf221c81749bf4bcbd6cd56238adfb4e8e780c38ef92d6a7ab458d57df36fc1` | MIT readable solution export, `readable-solution.ndjson` |
| `export-2.ndjson` | 354,827,875 | `20eb99a04b40f6afe1b44931e7ee82b15208542517dc588ace9634acffc41694` | MIT challenge export with the five target proofs replaced by `sorry` stubs |

The direct page links are
<https://math.mit.edu/~drew/shortgrh/readable-solution.ndjson.zst> and
<https://math.mit.edu/~drew/shortgrh/challenge.ndjson.zst>. Their compressed
file hashes are:

| Download | Compressed SHA-256 |
|---|---|
| `readable-solution.ndjson.zst` | `7e99e474ecb7351f8ae2dbca76acab33eb5bfe5e626af34a4f298306762ac09d` |
| `challenge.ndjson.zst` | `ddc9f046c1f4f60954fad7e903075016488385fdccd3f571495a6250b7a15a05` |

These filenames, uncompressed hashes, and compressed hashes match the MIT
review page (<https://math.mit.edu/~drew/shortgrh/>) and its published
`SHA256SUMS` / `exports.sha256` manifests.

The package hash manifest is [stage/box/sha256.txt](stage/box/sha256.txt).
The recorded `export.sh` build from `lsernau/grh-lean@72fead10` is a separate
artifact: 4,486,595,522 bytes, SHA-256
`a28b40e7e90aa8477b01294d0afce119d1756d42b582c17a009f85694493396e`.
It is not byte-identical to `export-1.ndjson`. Their relationship is the
content-hash comparison described below.

## Checkers

The bundled executables are unmodified members of the official Lean v4.35.0
Windows release archive:

- Release: <https://github.com/leanprover/lean4/releases/tag/v4.35.0>
- Source commit:
  `eb6cafb7290e8bd5f2937522d8d804f58f02bafc`
- Windows archive:
  `lean-4.35.0-windows.tar.zst`, 622,724,192 bytes, SHA-256
  `893fde3f52b48c647e3edcf33844cbb61f8ef70fcd88e0536bfc83f29844081e`
- Linux archive:
  <https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-linux.tar.zst>,
  SHA-256
  `7289597a44543246c9227b8cae501767e095ce17f6d448b95fc4a8dc97268f6d`

| Bundled file | Bytes | Full SHA-256 |
|---|---:|---|
| `tools/con-leche.exe` | 119,175,680 | `4b7ba57f7e4f50afb21374a4f8f980fe0c8d347fde91a1f70e0462749014baa0` |
| `tools/con-ron.exe` | 2,972,160 | `4e351dd1d556da22efb44c17be30e3ff3900780730ce642ee007d1416d332d40` |

These exact hashes are in [stage/box/sha256.txt](stage/box/sha256.txt) and are
the hashes to compare against the bundled files. The archive hashes establish
which release asset was used; they do not certify the mathematical content of
the exports. Note that `con-leche.exe` embeds a `4.35.0-rc3` prelude metadata
JSON string generated before the final release tag, while the asset itself is
shipped inside the official Lean v4.35.0 release (`eb6cafb7`).

The default package tools are Windows executables. On Linux or macOS, use
[scripts/prepare-workspace.sh](scripts/prepare-workspace.sh) with
`--download`, or supply a source containing native Linux `con-leche` and
`con-ron` executables. The script refuses to rename a `.exe` into a claimed
Linux tool. macOS cannot execute Linux ELF binaries natively; run them in a
Linux VM/container, or use separately built native macOS executables only if
the upstream project supports that platform.

## Recorded V6 evidence

The following results were recorded by the V6 audit; they were not rerun while
this provenance page was written.

- The primary cross-artifact comparison used the local `export.sh` artifact,
  4,486,595,522 bytes with SHA-256
  `a28b40e7e90aa8477b01294d0afce119d1756d42b582c17a009f85694493396e`,
  against the original 61,570,595,788-byte (61.57 GB) export. For each of five
  target statement definitions it compared `(type_const_hash,
  value_subtree_hash, subtree_nodes)`: **5 targets × 3 fields = 15/15 equal**.
  The recorded node counts were **117/117/126/108/115**.
- Separately, an independent Python recomputation of the original 61.57 GB
  export matched the frozen original baseline on **15/15** fields. This is a
  baseline-drift check, distinct from the short-to-original comparison above.
- The five targets are `RiemannHypothesis`, `RiemannZetaZerosOnLine`,
  `DirichletLNonvanishingRightOfHalf`, `DirichletLZerosOnLine`, and
  `PrimitiveDirichletLZerosOnLine`. The frozen value is
  `(type constant hash, statement definition value-subtree hash)`; hashing the
  type alone would only hash a constant name.
- The export contains exactly the standard axioms `propext`,
  `Classical.choice`, and `Quot.sound`, and the recorded scan finds zero
  `sorryAx`.

The primary `15/15` equality is content-hash equivalence between the `a28b40e7…`
short export and the original 61.57 GB baseline (the five target statements also
decoded character-for-character identically, and paired `--compare` justified
all five). The packaged MIT `export-1.ndjson` (`baf221c8…`) is not the short-side
artifact in that recorded V6 comparison; no direct V6 claim is made for
`baf221c8…` here. The second `15/15` is the independent recomputation of the
original against its frozen baseline. Neither comparison is a formal proof that
the exports are extensionally equivalent, and neither establishes the truth of
RH or GRH. The exact wording to preserve is: **the short export was accepted by
a checker and its five recorded statement definitions are content-equivalent to
the original baseline; peer review is still required.**

## Independence and replay status

Bundling both `con-leche` and `con-ron` does not make the checker evidence
independent. `con-ron` is a same-spec backend: it exposes the same command-line
and exit-code contract and is not a separate mathematical proof. The V6 Python
comparison is an independent content check for its five frozen statements, not
a proof of the checker or of the complete dependency closure.

The recorded checker outcomes remain attached to their inputs:

- MIT's recorded `readable-solution` run accepted 216,571 declarations.
- The local `export.sh` build was recorded with 216,567 declarations accepted.
- The challenge is the negative control: its target proof values are `sorry`
  stubs and it is expected to be rejected.

Anyone who reruns a checker should report the executable hash, input hash,
command, exit status, complete relevant stdout/stderr, and time. A rerun of one
platform binary is not a rerun of another platform binary. The MIT logs, the
Windows stock checker, the Linux tools, the local build, and the V6 hash audit
are different evidence items and must not be collapsed into one claim.

## Repository evidence map

- [Package README](README.md)
- [Package hash manifest](stage/box/sha256.txt)
- [How it works](HOW-IT-WORKS.md)
- [Evaluation rubric](eval/RUBRIC.md)
- [Official Lean v4.35.0 release](https://github.com/leanprover/lean4/releases/tag/v4.35.0)
- [Official `con-ron` repository](https://github.com/leanprover/con-ron)
- [MIT short-GRH review page](https://math.mit.edu/~drew/shortgrh/)
