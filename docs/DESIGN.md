# Design

## Modules
| file | effects | role |
|---|---|---|
| `src/hash.blood` | none | XXH3-128 (seeded), Keccak-256 |
| `src/poi.blood` | none | FldMix, stable-hash rules, block streams, public PoI |
| `src/abi.blood` | none | bounded `Transfer` decoder, decimal |
| `src/rpc_parse.blood` | none | request encoding, response parsing |
| `src/schema.blood` | none | DDL, COPY rows, `subgraphs.head`, per-block mapping |
| `src/script.blood`, `src/vectors.blood` | none | parity interpreter and embedded vectors |
| `src/rpc.blood`, `src/pg.blood`, `src/main.blood` | net, clock, fs, process | I/O edge |

## PoI v2 is not BLAKE3
Citations are into https://github.com/graphprotocol/graph-node, commit b87b4c0. `online.rs` and `event.rs` are under
`graph/src/components/subgraph/proof_of_indexing/`.

`ProofOfIndexingVersion::Fast` is chosen for specVersion >= 0.0.6 (`core/src/subgraph/instance_manager.rs:479`).
It uses `stable-hash` 0.4 `FastStableHasher` (rev 70300f9): XXH3-128 per write, combined in a 192-bit
commutative mixer. BLAKE3 appears only in the Legacy version, which is not implemented here.

## Byte layout
**Address** (u128): root 17; `child(n) = a * 486187739 + n`.

**write(addr, bytes)**: `h = xxh3_128(bytes, seed = low64(addr))`;
`x = U192[high64(addr) & 2^63-1, low64(h), high64(h)]`; `mixer = u(mixer, x)`; `count += 1`.
`u(x, y) = P + Q(x + y) + R x y mod 2^192`, `Q = 2^64 - 7`, `R = 8`,
`P = [2305843009213693959, 2305843009213693950, 0]`, initial mixer
`[16140901064495857665, 2^64-1, 2^64-1]` (limbs little endian).

**Digest** (32 bytes, `poi2$.digest`): the three mixer limbs then `count`, all LE.

**Values** (stable-hash `impls/`, `utils.rs`; `graph/src/data/store/mod.rs:277`):
- str and bytes: the raw bytes, nothing if empty.
- integers: LE magnitude with high zeros trimmed, nothing if zero; negative adds an empty write at `child(0)`.
- bool: an empty write if true.
- `Value`: inner at `child(0)`, then one variant byte at the value's address (String 1, Int 2,
  Bool 4, Bytes 6, BigInt 7). `Null` writes nothing.
- entity data: an unordered set (`graph/src/data/store/mod.rs:702` drops `vid`). Each `(name, value)` is
  hashed by a fresh hasher (name at `root.child(0)`, value at `root.child(1)`); its 32 bytes are
  written at the set's address.
- `Bytes` ids are hashed as the `0x..` string in the event key (`graph/src/data/store/id.rs:232`),
  and as raw bytes in the entity's `id` field.

**Events** (`event.rs:91`), at `root/1/0/<block>/0/<index>` (`online.rs:154`):
| event | children | variant byte at the event address |
|---|---|---|
| RemoveEntity | type `child(0)`, id `child(1)` | 1 |
| SetEntity | type `child(0)`, id `child(1)`, data `child(2)` | 2 |
| DeterministicError | redacted count `child(0)` | 3 |

`redacted = events so far - events at start of handler` (`online.rs:198`).

**Block close** (`online.rs:123`): write the event count at `root/1/0/<block>/0`, then mix in the previous
digest. A block with no events leaves the digest unchanged, and a region with no events gets no row
(`core/src/subgraph/runner/mod.rs:1700`).

**Public PoI** (`online.rs:259`): deployment id at `root/1/0` (`graph/src/data/subgraph/mod.rs:105`), block hash
at `root/2`, indexer `Option` at `root/3`; per region, take its digest, write `block + 1` at `root/1/0`
and the region name at `root/0`, then write those 32 bytes at `root/0` of the outer state; finally
`keccak256(xxh3_128(mixer bytes, seed = count) as LE u128)`.

**Causality region**: `ethereum/<network>` (`reference.rs:11`).

## Storage
- `poi2$` is a mutable table (`store/postgres/src/relational.rs:310`, `relational/ddl.rs:89`):
  `vid bigserial, block_range int4range, digest bytea, id text`; one version per block that has events.
- `transfer` is immutable: `block$`, and with specVersion >= 1.3.0
  `vid = (block << 32) + 100 + n` (`graph/src/components/store/entity_cache.rs`, `RESERVED_VIDS`).
- `entity_count` is transfers plus one `Poi$` row.
- Indexes (`relational/ddl.rs:174`) are created after the load. graph-node's `copy.rs` is deployment to
  deployment copying, not the Postgres `COPY` protocol, so it was not a model here.

## Blood 0.0.22 notes
- No XXH3 or Keccak in std: both are in `src/hash.blood`.
- `region` is a reserved word (written `r#region`); `str` has no `+`; a `catch` arm cannot bind by error type.
- The HTTP client refuses plain `http://`, so a local node needs TLS in front of it.
- No in-process peak RSS on macOS: `bench-decode` reads `/proc/self/status` and otherwise defers to `time`.
- Dependencies need `blood pkg lock` before the first `check`; they land in `.blood/` inside the repo.

## Mapping
`id = transaction.hash.concatI32(logIndex)` (32 bytes, then 4 LE), as `bench/subgraph/src/mapping.ts`.

## Memory
Logs are held one RPC chunk at a time. `bench-decode` holds the whole fixture.
