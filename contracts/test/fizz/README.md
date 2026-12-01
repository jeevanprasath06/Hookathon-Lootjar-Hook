# Fizz Suite

## What Is Here

- `Base.sol`: shared setup, deployed contract references, actors, helpers, and ghost state
- `Snapshots.sol`: before/after state capture used by properties
- `Properties.sol`: generated scaffold (kept for compatibility; the executed properties live on the audited harness below)
- `handlers/`: generated handler scaffold (the executed actions are on the audited harness below)
- `harness/`: (optional) harness contracts that inherit from target contracts to expose private/internal state needed by properties
- `utils/`: shared helper libraries, assertions, clamping logic, math helpers, deploy helpers, logging, and mocks
- `FuzzTester.sol`: executed Echidna entry point; inherits the audited `LootJarFuzzGaps` harness
- `FoundryTester.sol`: generated Foundry scaffold (not the executed target)

## Inheritance Chain

The executed suite reuses the audited Echidna harness rather than duplicating a second
deployment:

```
LootJarHook
   └─► LootJarEchidna (actions + 11 properties)
         └─► LootJarFuzzGaps (Tier 2, shallow-pool, and SP-02..SP-10 properties)
               └─► FuzzTester (Echidna entry point, 15 properties)
```

`Base.sol`, `Snapshots.sol`, `Properties.sol`, `handlers/`, and `utils/` are the generated
Fizz scaffold; they remain in the tree but are not the executed target.

## Related Paths Outside This Directory

- `../../fizz_data/`: extracted ABI inventory, entry-point selection, protocol-understanding notes, corpora, logs, and coverage outputs
- `../../echidna.yaml`: Echidna config
- `../../medusa.json`: Medusa config

## How To Run

From the project root:

```bash
forge build
echidna test/fizz/FuzzTester.sol --contract FuzzTester --config echidna.yaml
# Optional: medusa fuzz --config medusa.json
```

## How To Read The Suite

Recommended order:

1. `README.md`
2. `../echidna/LootJarEchidna.sol` — core actions and 11 properties
3. `../echidna/LootJarFuzzGaps.sol` — Tier 2, shallow-pool, and SP-02..SP-10 properties
4. `FuzzTester.sol` — Echidna entry point
5. `../../fizz_data/property-plan.md` — discovery-to-property mapping
6. `../../PROPERTIES.md` — implemented/reconciled status
