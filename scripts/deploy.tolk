import "@acton/env"
import "@acton/io"
import "@acton/emulation/network"
import "@acton/emulation/scripts"
import "@contracts/types"
import "@wrappers/LuckySale.gen"

fun main() {
    val seller = scripts.wallet("deployer").address;
    val nft = env<address>("NFT_ADDRESS");
    val price = env<coins>("PRICE_NANO");
    val id = env<int>("LISTING_ID");
    assert (
        nft != null && price != null && price > 0 && id != null && id >= 0
    ) throw Errors.BadTerms;
    assert (
        nft.getWorkchain() == BASECHAIN && seller.getWorkchain() == BASECHAIN
    ) throw Errors.BadTerms;
    val market = env<address>("MARKETPLACE_ADDRESS") ?? seller;
    val feeRate = env<int>("FEE_RATE") ?? 0;
    val royaltyRate = env<int>("ROYALTY_RATE") ?? 0;
    val feeRecipient = env<address>("FEE_RECIPIENT");
    val royaltyRecipient = env<address>("ROYALTY_RECIPIENT");
    assert (
        feeRate >= 0 && royaltyRate >= 0 && feeRate + royaltyRate < 100000
    ) throw Errors.BadTerms;
    assert (
        (feeRate == 0 || feeRecipient != null) && (royaltyRate == 0 || royaltyRecipient != null)
    ) throw Errors.BadTerms;
    val sale = LuckySale.fromStorage({
        listingId: id,
        price,
        parties: Parties {
            seller,
            nft,
            marketplace: market,
        }.toCell(),
        fees: Fees {
            recipient: feeRecipient ?? seller,
            royaltyRecipient: royaltyRecipient ?? seller,
            feeRate,
            royaltyRate,
        }.toCell(),
    });
    val result = sale.deploy(seller, { value: grams("0.10") });
    assert (result.waitForFirstTransaction() != null) throw 110;
    println("Sale at {}, phase {}", sale.address, sale.saleData().phase as int);
}
