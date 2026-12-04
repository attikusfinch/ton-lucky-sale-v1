import "@acton/build"
import "@acton/emulation/network"
import "@acton/emulation/testing"
import "@acton/testing/expect"
import "@acton/types/transaction"
import "@contracts/types"
import "@wrappers/LuckySale.gen"

struct Fixture {
    sale: LuckySale
    seller: address
    buyer: address
    nft: address
    market: address
    royalty: address
}

fun setup(
    minBudget: coins = 0,
    sendReceipt: bool = true,
    deposit: bool = true,
    nonce: uint64 = 0,
): Fixture {
    val seller = testing.treasury("seller").address;
    val buyer = testing.treasury("buyer").address;
    val market = testing.treasury("market").address;
    val royalty = testing.treasury("royalty").address;
    val init: ContractState = {
        code: build("FixtureItem", "tests/fixtures/NftItem.tolk"),
        data: beginCell()
            .storeAddress(seller)
            .storeCoins(minBudget)
            .storeBool(sendReceipt)
            .storeUint(nonce, 64)
            .endCell(),
    };
    val nft = AutoDeployAddress { stateInit: init }.calculateAddress();
    net.send(
        seller,
        createMessage({ dest: { stateInit: init }, value: grams("0.1"), bounce: false }),
    );
    val sale = LuckySale.fromStorage({
        listingId: 17,
        price: grams("10"),
        parties: Parties {
            seller,
            nft,
            marketplace: market,
        }.toCell(),
        fees: Fees {
            recipient: market,
            royaltyRecipient: royalty,
            feeRate: 2000,
            royaltyRate: 5000,
        }.toCell(),
    });
    expect(
        sale.deploy(seller, { value: grams("0.1") }),
    ).toHaveSuccessfulDeploy({ to: sale.address });
    if (deposit) {
        val txs = net.send(
            seller,
            createMessage({
                dest: nft,
                value: grams("0.3"),
                bounce: true,
                body: ItemTransfer {
                    queryId: 12,
                    newOwner: sale.address,
                    responseDestination: seller,
                    forwardAmount: grams("0.02"),
                },
            }),
        );
        expect(txs).toHaveSuccessfulTx<OwnershipAssigned>({ from: nft, to: sale.address });
    }
    return {
        sale,
        seller,
        buyer,
        nft,
        market,
        royalty,
    };
}

fun Fixture.checkPayout(self, txs: SendResultList, stake: coins) {
    val from = self.sale.address;
    expect(txs).toHaveTx({ from, to: self.market, value: stake * 2 / 100 });
    expect(txs).toHaveTx({ from, to: self.royalty, value: stake * 5 / 100 });
    expect(txs).toHaveTx({ from, to: self.seller, value: stake * 93 / 100 });
}

fun Fixture.rejected(self, txs: SendResultList, reason: Errors, paid: coins) {
    val tx = txs.findTransaction<Rejected>({
        from: self.sale.address,
        to: self.buyer,
        value: fun(v: coins) {
            return v > paid - grams("0.02");
        },
    })!;
    expect(tx.loadBody<Rejected>().reason).toEqual(reason as int);
}

get fun `test guaranteed purchase transfers NFT then pays all recipients and refunds overpayment`() {
    val f = setup();
    val txs = f.sale.sendBuy(f.buyer, 1, { value: grams("11") });
    expect(f.sale.saleData().phase).toEqual(Phase.Sold);
    expect(net.runGetMethod<address>(f.nft, "owner")).toEqual(f.buyer);
    expect(f.sale.attemptResult(1).outcome).toEqual(Outcome.FixedPrice);
    f.checkPayout(txs, grams("10"));
    expect(txs).toHaveTx({ from: f.sale.address, to: f.buyer, value: fun(v: coins) {
            return v > grams("0.84");
        } });
    f.rejected(
        f.sale.sendBuy(f.buyer, 1, { value: grams("10.2") }),
        Errors.WrongPhase,
        grams("10.2"),
    );
}

get fun `test seller terms minimum rounding stale requests and explicit refunds`() {
    val f = setup();
    f.rejected(
        f.sale.sendLuckyBuy(f.buyer, 1, 1, grams("5"), { value: grams("5.2") }),
        Errors.BadStake,
        grams("5.2"),
    );
    expect(f.sale.sendConfigure(f.buyer, 10, 5000)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.Unauthorized });
    expect(f.sale.sendConfigure(f.seller, 1, 5000)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.BadTerms });
    f.sale.sendConfigure(f.seller, grams("10"), 3000);
    expect(minimumStake(11, 5000)).toEqual(6);
    f.rejected(
        f.sale.sendLuckyBuy(f.buyer, 1, 1, grams("7"), { value: grams("7.2") }),
        Errors.StaleTerms,
        grams("7.2"),
    );
    f.rejected(
        f.sale.sendLuckyBuy(f.buyer, 2, 1, grams("6.99"), { value: grams("7.19") }),
        Errors.BadStake,
        grams("7.19"),
    );
    f.rejected(
        f.sale.sendLuckyBuy(f.buyer, 2, 1, grams("10"), { value: grams("10.2") }),
        Errors.BadStake,
        grams("10.2"),
    );
    f.rejected(
        f.sale.sendBuy(f.buyer, 2, { value: grams("7.2") }),
        Errors.Underfunded,
        grams("7.2"),
    );
    f.sale.sendConfigure(f.seller, grams("10"), 0);
    f.rejected(
        f.sale.sendLuckyBuy(f.buyer, 3, 1, grams("7"), { value: grams("7.2") }),
        Errors.BadStake,
        grams("7.2"),
    );
    expect(f.sale.saleData().attemptId).toEqual(0);
}

get fun `test custody requires the configured item and seller`() {
    val f = setup(0, true, false);
    f.rejected(
        f.sale.sendBuy(f.buyer, 1, { value: grams("10.2") }),
        Errors.WrongPhase,
        grams("10.2"),
    );
    expect(
        f.sale.sendOwnershipAssigned(f.buyer, 0, f.seller, createEmptySlice()),
    ).toHaveFailedTx({ to: f.sale.address, exitCode: Errors.Unauthorized });
    expect(
        f.sale.sendOwnershipAssigned(f.nft, 0, f.buyer, createEmptySlice()),
    ).toHaveFailedTx({ to: f.sale.address, exitCode: Errors.Unauthorized });
    expect(f.sale.saleData().phase).toEqual(Phase.AwaitNft);
}

get fun `test competing purchase cancellation and draw cannot interrupt a locked attempt`() {
    val f = setup();
    f.sale.sendConfigure(f.seller, grams("10"), 5000);
    val cursor = testing.createTraceIterationCursor(
        f.buyer,
        createMessage({
            dest: f.sale.address,
            value: grams("7.2"),
            bounce: true,
            body: LuckyBuy {
                termsVersion: 2,
                expectedId: 1,
                stake: grams("7"),
            },
        }),
    );
    cursor.executeTill<LuckyBuy>({ to: f.sale.address });
    expect(f.sale.saleData().phase).toEqual(Phase.Drawing);
    f.rejected(
        f.sale.sendBuy(f.buyer, 2, { value: grams("10.2") }),
        Errors.WrongPhase,
        grams("10.2"),
    );
    expect(f.sale.sendCancel(f.market)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.WrongPhase });
    expect(f.sale.sendConfigure(f.seller, 1, 0)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.WrongPhase });
    expect(f.sale.sendDraw(f.buyer, 1)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.Unauthorized });
    cursor.executeAllRemaining();
    val result = f.sale.attemptResult(1).outcome;
    expect(result == Outcome.Won || result == Outcome.Lost).toEqual(true);
}

// Search a small deterministic set of emulator seeds to exercise the real TVM
// generator through both paths without a test-only switch in the contract.
get fun `test win and loss settle actual seven GRAM stake and allow resale only after loss`() {
    var sawWin = false;
    var sawLoss = false;
    var seed = 0;
    while (!(sawWin && sawLoss) && seed < 64) {
        seed += 1;
        testing.setRandomSeed(seed);
        val f = setup(0, true, true, seed);
        f.sale.sendConfigure(f.seller, grams("10"), 5000);
        val txs = f.sale.sendLuckyBuy(f.buyer, 2, 1, grams("7"), { value: grams("7.2") });
        f.checkPayout(txs, grams("7"));
        val record = f.sale.attemptResult(1);
        expect(record.buyer).toEqual(f.buyer);
        expect(record.price).toEqual(grams("10"));
        expect(record.stake).toEqual(grams("7"));
        expect(record.roll!).toBeInRange(0, record.price - 1);
        val result = record.outcome;
        expect(record.roll! < record.stake).toEqual(result == Outcome.Won);
        if (result == Outcome.Won) {
            sawWin = true;
            expect(f.sale.saleData().phase).toEqual(Phase.Sold);
            expect(net.runGetMethod<address>(f.nft, "owner")).toEqual(f.buyer);
        } else {
            sawLoss = true;
            expect(result).toEqual(Outcome.Lost);
            expect(f.sale.saleData().phase).toEqual(Phase.Open);
            expect(net.runGetMethod<address>(f.nft, "owner")).toEqual(f.sale.address);
            f.rejected(
                f.sale.sendLuckyBuy(f.buyer, 2, 1, grams("7"), { value: grams("7.2") }),
                Errors.UnknownAttempt,
                grams("7.2"),
            );
            f.checkPayout(f.sale.sendBuy(f.buyer, 2, { value: grams("10.2") }), grams("10"));
            expect(f.sale.attemptResult(1).outcome).toEqual(Outcome.Lost);
        }
    }
    expect(sawWin && sawLoss).toEqual(true);
}

get fun `test bounced NFT transfer is recoverable with the same buyer and no duplicate payment`() {
    val f = setup(grams("0.11"));
    val first = f.sale.sendBuy(f.buyer, 1, { value: grams("10.2") });
    expect(first).toHaveFailedTx({ to: f.nft, exitCode: 402 });
    expect(f.sale.saleData().phase).toEqual(Phase.TransferReady);
    expect(net.runGetMethod<address>(f.nft, "owner")).toEqual(f.sale.address);
    val retry = f.sale.sendAdvance(f.buyer, 1, { value: grams("0.3") });
    f.checkPayout(retry, grams("10"));
    expect(f.sale.saleData().phase).toEqual(Phase.Sold);
    expect(f.sale.sendAdvance(f.buyer, 1, { value: GAS_BUDGET })).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.WrongPhase });
}

get fun `test missing receipt leaves price in escrow until the NFT item acknowledges delivery`() {
    val f = setup(0, false);
    val txs = f.sale.sendBuy(f.buyer, 1, { value: grams("10.2") });
    expect(txs.findTransaction({ to: f.seller, from: f.sale.address }) == null).toEqual(true);
    expect(f.sale.saleData().phase).toEqual(Phase.AwaitReceipt);
    expect(f.sale.sendExcesses(f.seller, 1)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.Unauthorized });
    val transferId = f.sale.saleData().active!.load().transferId;
    expect(f.sale.sendExcesses(f.nft, transferId - 1)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.WrongPhase });
    val receipt = net.send(
        f.buyer,
        createMessage({
            dest: f.nft,
            value: grams("0.12"),
            bounce: true,
            body: ItemTransfer {
                queryId: transferId,
                newOwner: f.buyer,
                responseDestination: f.sale.address,
            },
        }),
    );
    f.checkPayout(receipt, grams("10"));
    expect(f.sale.sendExcesses(f.nft, transferId)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.WrongPhase });
}

get fun `test marketplace cancellation returns NFT only to seller`() {
    val f = setup();
    expect(f.sale.sendCancel(f.buyer)).toHaveFailedTx({ to: f
            .sale
            .address, exitCode: Errors.Unauthorized });
    f.sale.sendCancel(f.market, { value: GAS_BUDGET });
    expect(f.sale.saleData().phase).toEqual(Phase.Cancelled);
    expect(net.runGetMethod<address>(f.nft, "owner")).toEqual(f.seller);
}

// NftItemCodeBoc from getgems-io/nft-contracts at 6240ceb9e723edc432fd98260f8b65ac00e7e56c.
get fun `test published Getgems NFT item transfers and confirms the sale on TVM`() {
    val seller = testing.treasury("seller").address;
    val buyer = testing.treasury("buyer").address;
    val init: ContractState = {
        code: build("GetgemsNftItem", "tests/fixtures/getgems-nft-item.boc"),
        data: beginCell()
            .storeUint(1, 64)
            .storeAddress(seller)
            .storeAddress(seller)
            .storeRef(createEmptyCell())
            .endCell(),
    };
    val nft = AutoDeployAddress { stateInit: init }.calculateAddress();
    net.send(
        seller,
        createMessage({ dest: { stateInit: init }, value: grams("0.1"), bounce: true }),
    );
    val sale = LuckySale.fromStorage({
        listingId: 11,
        price: grams("10"),
        parties: Parties {
            seller,
            nft,
            marketplace: seller,
        }.toCell(),
        fees: Fees {
            recipient: seller,
            royaltyRecipient: seller,
            feeRate: 0,
            royaltyRate: 0,
        }.toCell(),
    });
    sale.deploy(seller, { value: grams("0.1") });
    net.send(
        seller,
        createMessage({
            dest: nft,
            value: grams("0.2"),
            bounce: true,
            body: ItemTransfer {
                queryId: 17,
                newOwner: sale.address,
                responseDestination: seller,
                forwardAmount: grams("0.02"),
            },
        }),
    );
    expect(sale.saleData().phase).toEqual(Phase.Open);
    val txs = sale.sendBuy(buyer, 1, { value: grams("10.2") });
    expect(txs).toHaveSuccessfulTx<Excesses>({ from: nft, to: sale.address });
    expect(txs).toHaveTx({ from: sale.address, to: seller, value: grams("10") });
    val (_, _, _, owner, _) = net.runGetMethod<(int, int, address, address, cell)>(
        nft,
        "get_nft_data",
    );
    expect(owner).toEqual(buyer);
    expect(sale.saleData().phase).toEqual(Phase.Sold);
}

get fun `test fifty percent threshold wins at zero and loses at equality`() {
    var seenZero = false;
    var seenOne = false;
    var seed = 0;
    while (!(seenZero && seenOne) && seed < 64) {
        seed += 1;
        testing.setRandomSeed(seed);
        val f = setup(0, true, true, seed);
        f.sale.sendConfigure(f.seller, 2, 5000);
        val txs = f.sale.sendLuckyBuy(f.buyer, 2, 1, 1, { value: GAS_BUDGET + 1 });
        val record = f.sale.attemptResult(1);
        if (record.roll! == 0) {
            seenZero = true;
            expect(record.outcome).toEqual(Outcome.Won);
            expect(f.sale.saleData().phase).toEqual(Phase.Sold);
        } else {
            seenOne = true;
            expect(record.roll!).toEqual(record.stake);
            expect(record.outcome).toEqual(Outcome.Lost);
            expect(f.sale.saleData().phase).toEqual(Phase.Open);
        }
        expect(txs).toHaveTx({ from: f.sale.address, to: f.seller, value: 1 });
        expect(txs.findTransaction({ from: f.sale.address, to: f.market }) == null).toEqual(true);
        expect(txs.findTransaction({ from: f.sale.address, to: f.royalty }) == null).toEqual(true);
    }
    expect(seenZero && seenOne).toEqual(true);
}
