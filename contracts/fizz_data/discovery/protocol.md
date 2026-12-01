# Protocol-type lens (DEX/AMM + vault)

- DEX-01 surcharge matches executed unspecified delta.
- DEX-02 decay volume resets once per block and otherwise advances.
- DEX-03 Tier 2/3 tax basis is direction-symmetric on the base leg.
- DEX-04 trade splitting cannot reduce the integral (rounding bound).
- VAULT-01 payouts backed by unallocated vault.
- VAULT-02 70/30 allocations and outflows reconcile.
- VAULT-03 reserved claims equal claimable balances.
- LP-01 add/top-up resets lock; removal enforces current lock.
- ORACLE-01 quest requires full TWAP window and correct direction.
- GACHA-01 expected cash payout <= 0.6245x surcharge.
