# Lucky Sale

**English** · [Русский](README.ru.md)

Lucky Sale is a smart contract for selling a single NFT on the TON basechain. The seller sets a fixed price in GRAM, the network’s native currency, and can enable **Lucky Buy** by setting the largest discount they will accept.

For an NFT listed at 10 GRAM with a maximum discount of 50%, a buyer can pay 10 GRAM for a guaranteed purchase or stake any amount from 5 GRAM up to, but excluding, 10 GRAM. The chance of winning is the stake divided by the listed price. A 7 GRAM stake gives the buyer a 70% chance of receiving the NFT. If the buyer loses, the NFT stays on sale. In either case, the seller receives the stake after the marketplace fee and royalties. [Contract specification (in Russian)](LUCKY_BUY_SPEC.md)

## Build and test

Run these commands with Acton 1.2.1 from the repository root.

```sh
acton build
acton test
acton check
acton fmt --check
```

The tests run locally. They use a test NFT to exercise transfer failures and the published Getgems NFT item bytecode to verify a purchase. The fixture at `tests/fixtures/getgems-nft-item.boc` contains the decoded `NftItemCodeBoc`. [Getgems bytecode source](https://github.com/getgems-io/nft-contracts/blob/6240ceb9e723edc432fd98260f8b65ac00e7e56c/packages/contracts/nft-item/NftItem.source.ts)

## Create a listing

The deployment script uses the Acton wallet named `deployer` as the seller. Set `NFT_ADDRESS`, `PRICE_NANO` (the full price in nanograms), and `LISTING_ID` (a `uint64`). Use a new listing ID when relisting the same NFT. This example deploys the sale in the local emulator with a placeholder NFT address.

```sh
NFT_ADDRESS=0:0000000000000000000000000000000000000000000000000000000000000001 \
PRICE_NANO=10000000000 LISTING_ID=1 acton run deploy-emulation
```

Fee and royalty rates use a denominator of 100,000. For a 2% marketplace fee, set `FEE_RATE=2000` and `FEE_RECIPIENT`. For a 5% royalty, set `ROYALTY_RATE=5000` and `ROYALTY_RECIPIENT`. Both rates default to zero. The address in `MARKETPLACE_ADDRESS` can cancel an open listing and defaults to the seller’s address.

After deployment, the seller transfers the NFT to the sale contract using a standard TEP-62 transfer. Set a positive `forward_amount` sufficient to process the ownership notification. The local test uses 0.02 GRAM. The listing opens when the configured NFT sends `ownership_assigned` with the seller as `previous_owner`. To settle the sale, the NFT must also support the `excesses` response. Integrations should verify the NFT address, its current owner, the sale contract code, and the listing terms.

## Sale messages

| Message | When to use it |
| --- | --- |
| `Configure(price, discount)` | The seller updates the full price and maximum discount. The discount is in basis points. A value of 5000 means 50%, and 0 turns Lucky Buy off. Each update increments the terms version. |
| `Buy(termsVersion)` | Buy at the full price. Attach the price plus 0.20 GRAM. |
| `LuckyBuy(termsVersion, expectedId, stake)` | Make a paid attempt. Attach the stake plus 0.20 GRAM. Before signing, read `saleData()` and set `expectedId` to `attemptId + 1`. |
| `Cancel()` | The seller or marketplace can cancel an open listing and return the NFT to the seller. Attach 0.20 GRAM. |
| `Advance(attemptId)` | Resume an interrupted operation. Attach at least 0.20 GRAM. When retrying an NFT transfer, any amount above that minimum increases the transfer budget. |

Use `saleData()` to read the listing terms and current phase. After a draw, `attemptResult(id)` returns the buyer, listed price, stake, outcome, and number drawn. Regenerate the Acton wrapper with `acton wrapper LuckySale` after an ABI change. [Acton wrapper](wrappers/LuckySale.gen.tolk)

The contract pays gas separately from the stake and reserves 0.002 GRAM per operation to store its history. After settlement, the buyer receives the unused balance, including unused funds attached by anyone who manually retried the operation. On cancellation, the seller receives the unused balance.

## How the draw works

The contract records the stake and sends itself an internal message. The handler mixes the transaction’s logical time into the TVM random seed, draws a number, and records the result before making payouts. The internal message can execute in the same block as the original purchase request. The validator producing that block can influence the outcome.
