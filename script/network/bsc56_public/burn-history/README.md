# Burn historical event archive

The Core genesis airdrop on BNB Smart Chain (chain ID `56`) uses the finalized shares from the Thinkium Burn campaign. The snapshot uses the same participant addresses on BSC, normalizes their shares to a total of `1e18`, and records a Merkle proof for each entry. Core configures `AirdropDistributor` with the snapshot's Merkle root to verify claims. [airdrop.json](../airdrop.json) · [core.params](../core.params)

This archive preserves the source records so community reviewers can independently recompute the shares and Merkle root if the Thinkium RPC becomes unavailable.

These records cover the Burn contract `0xAf1165EC6C9E78b60B86FFbEB942F67f82Ce44d3` on Thinkium Mainnet (chain ID `70001`), from deployment block `76042306` through snapshot block `79145288`, inclusive. The snapshot block hash is `0x70fc3f94f8aa150b7cd1b85c0f69f2ea1431ea0adc0b7a8cb35e47243adb7e0f`.

- `all-burn-logs.json.gz` contains 24,595 log objects from `eth_getLogs` as one gzip-compressed UTF-8 JSON array. Requests to `https://proxy1.thinkiumrpc.net` used the Burn address and consecutive ranges of up to 4,096 blocks, with no topic filter. The RPC returned `null` for each log's `blockHash`. The gzip file's SHA-256 is `7f98dc750a5cc72453ee28ba21501248190855ed81e33fdbfca237d824bc56bf`.
- `deployment.json` contains the `eth_getTransactionByHash` and `eth_getTransactionReceipt` replies from the same RPC for creation transaction `0xa90762614c3b96f03a42c9d032fc60d18db38b36b78bfe02c3e0f60e6cb849f3`. The full transaction input carries the constructor arguments, including the category weights and round configuration.

The Burn source at the deployment release defines the scoring rules and event layouts. [Burn.sol](https://github.com/LOVE20TKM/burn/blob/10185d56b2cabd5276e58dea27c5ea272b07a1c2/src/Burn.sol) · [IBurn.sol](https://github.com/LOVE20TKM/burn/blob/10185d56b2cabd5276e58dea27c5ea272b07a1c2/src/interface/IBurn.sol)

The genesis snapshot follows the generation rules in commit `b26fd9c`. The Merkle leaves follow `Burn.participants()` order and include only accounts with positive shares. After scaling and rounding down, the generator adds the remainder to the largest original share. If several accounts tie for the largest share, the earliest of those accounts in participant order receives the remainder. [GenerateAirdropSnapshot.s.sol](https://github.com/LOVE20TKM/burn/blob/b26fd9c6d0a5554feca50274c642b1516d9e02a5/script/GenerateAirdropSnapshot.s.sol)
