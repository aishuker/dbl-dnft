# Governance-Aware Dynamic NFTs for Circular Real Estate

Research prototype: tokenised building records for the use and end-of-life phases of buildings.
One building = one ERC-721 token, one dwelling = one unit token, one component = one component token,
all linked. Records change only through attestations by accountable parties; a governance module
encodes which consents each lifecycle action requires.

This work implements and tests the dynamic-NFT layer of the hybrid framework of
Kerimzhanova and Dounas (EC3 2026).

> **Status:** work in progress (November 2026). Contracts and analysis are incomplete and not audited.
> Do not use in production.

## Repository structure

```
contracts/     Solidity smart contracts (Foundry)
  src/           PropertyRegistry, interfaces, ...
  test/          Foundry tests
analysis/      Python notebooks: BAG / EP-online data analysis and passport generation
  notebooks/
  schemas/       JSON Schema + JSON-LD context for building and component metadata
docs/          Figures and diagrams
```

## Contracts

Requirements: [Foundry](https://book.getfoundry.sh/).

```bash
cd contracts
forge install          # fetches OpenZeppelin v5.1.0 and forge-std
forge test             # run all tests
forge test --gas-report
```

| Contract | Purpose | Status |
|---|---|---|
| `PropertyRegistry` | Building and unit tokens bound to BAG IDs; metadata pointer; notary-gated transfer | v0, tested |
| `AttestationHub` | Role-based attestations (energy label, permit, inspection), validity, batches | planned |
| `ComponentToken`, `Composition` | Component tokens held in custody by building or unit | planned |
| `GovernanceModule` | Rule table, consents, authority overrides | planned |

## Analysis

Requirements: Python 3.11+, `pip install -r analysis/requirements.txt`.

The notebooks use open Dutch data:
- **BAG** (buildings and dwelling units), via the PDOK OGC API
- **CBS Wijken en Buurten 2025** (neighbourhood boundaries)
- **EP-online** (energy labels; daily mutation files and total file) from RVO

The neighbourhood passports (version 1 of 1 October 2026 and version 2 of 1 November 2026) are included in
`analysis/results/neighbourhood/`. They contain only public registry data: BAG identifiers and attributes and
energy labels. Raw EP-online downloads are not included because of their size; place them in
`analysis/data/raw/ep-online/` and run the notebooks to regenerate the analysis.
If an API key is needed, put it in a local `.env` file (never committed).

## Citation

To be added after publication.

## License

Code: MIT (see `LICENSE`). Data sources keep their own licences.
