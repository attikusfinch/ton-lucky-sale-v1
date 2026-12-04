import "types"

contract LuckySale {
    version: "1.0.0"
    storage: SaleStorage
    incomingMessages: SaleMessage
}

fun loadSale(): SaleStorage {
    return SaleStorage.fromCell(contract.getData());
}

fun SaleStorage.save(self) {
    contract.setData(self.toCell());
}

fun validateTerms(price: coins, discount: int) {
    assert (price > 0 && discount < 10000) throw Errors.BadTerms;
    assert (discount == 0 || minimumStake(price, discount) < price) throw Errors.BadTerms;
}

fun queueAdvance(id: uint64) {
    // The recorded outcome survives a failed notification. Anyone can resume it.
    val notification = createMessage({
        dest: contract.getAddress(),
        value: STEP_GAS,
        bounce: BounceMode.NoBounce,
        body: Advance { attemptId: id },
    });
    notification.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_IGNORE_ERRORS);
}

fun queueDraw(id: uint64) {
    val draw = createMessage({
        dest: contract.getAddress(),
        value: STEP_GAS,
        bounce: BounceMode.Only256BitsOfBody,
        body: Draw { attemptId: id },
    });
    draw.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
}

fun SaleStorage.start(
    mutate self,
    buyer: address,
    stake: coins,
    incoming: coins,
    outcome: Outcome,
) {
    self.attemptId += 1;
    val reserve = max(0, contract.getOriginalBalance() - incoming) + HISTORY_RENT;
    self.active = Ticket { buyer, stake, reserve, outcome }.toCell();
    self
        .results
        .set(
            self.attemptId,
            {
                buyer,
                stake,
                price: self.price,
                outcome,
            },
        );
    if (outcome == Outcome.Pending) {
        self.phase = Phase.Drawing;
        queueDraw(self.attemptId);
    } else {
        self.phase = Phase.TransferReady;
        queueAdvance(self.attemptId);
    }
}

fun SaleStorage.purchaseError(self, version: uint64, stake: coins, lucky: bool, value: coins): int {
    if (self.phase != Phase.Open) {
        return Errors.WrongPhase as int;
    }
    if (version != self.termsVersion) {
        return Errors.StaleTerms as int;
    }
    if (
        lucky &&
        (self.discount == 0 || stake < minimumStake(self.price, self.discount) ||
            stake >= self.price)
    ) {
        return Errors.BadStake as int;
    }
    if (value < stake + GAS_BUDGET) {
        return Errors.Underfunded as int;
    }
    return 0;
}

fun refund(to: address, reason: uint16) {
    val rejection = createMessage({ dest: to, value: 0, bounce: BounceMode.NoBounce, body: Rejected {
            reason,
        } });
    rejection.send(SEND_MODE_CARRY_ALL_REMAINING_MESSAGE_VALUE | SEND_MODE_IGNORE_ERRORS);
}

fun SaleStorage.purchase(
    mutate self,
    buyer: address,
    version: uint64,
    stake: coins,
    lucky: bool,
    incoming: coins,
) {
    val reason = buyer.getWorkchain() == BASECHAIN
        ? self.purchaseError(version, stake, lucky, incoming)
        : Errors.BadTerms as int;
    if (reason != 0) {
        // Explicit refunds also work for non-bounceable wallet requests.
        refund(buyer, reason);
        return;
    }
    self.start(buyer, stake, incoming, lucky ? Outcome.Pending : Outcome.FixedPrice);
}

fun drawBelow(price: coins): int {
    random.initialize();
    // Reject the incomplete interval at the top of the 256-bit range.
    val largest = 0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff;
    val limit = largest - ((largest % price + 1) % price);
    var value = random.uint256();
    while (value > limit) {
        value = random.uint256();
    }
    return value % price;
}

fun sendAmount(to: address, value: coins) {
    if (value > 0) {
        val payment = createMessage({ dest: to, value, bounce: BounceMode.NoBounce });
        payment.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
    }
}

fun SaleStorage.pay(mutate self, ticket: Ticket) {
    val parties = self.parties.load();
    val fees = self.fees.load();
    val fee = mulDivFloor(ticket.stake, fees.feeRate, 100000);
    val royalty = mulDivFloor(ticket.stake, fees.royaltyRate, 100000);
    reserveGramsOnBalance(
        ticket.reserve,
        RESERVE_MODE_EXACT_AMOUNT | RESERVE_MODE_BOUNCE_ON_ACTION_FAIL,
    );
    sendAmount(fees.recipient, fee);
    sendAmount(fees.royaltyRecipient, royalty);
    sendAmount(parties.seller, ticket.stake - fee - royalty);
    // Unused purchase/transfer budget and any overpayment return to the buyer.
    val change = createMessage({ dest: ticket.buyer, value: 0, bounce: BounceMode.NoBounce });
    // SAFETY: Prior balance and history rent are reserved; all three payouts precede this action.
    change.send(SEND_MODE_CARRY_ALL_BALANCE | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
    self.phase = match (ticket.outcome) {
        Outcome.Lost => Phase.Open,
        Outcome.Cancel => Phase.Cancelled,
        else => Phase.Sold,
    };
    self.active = null;
}

fun SaleStorage.advance(mutate self, sender: address, incoming: coins) {
    val internalStep = sender == contract.getAddress();
    if (!internalStep) {
        assert (incoming >= GAS_BUDGET) throw Errors.Underfunded;
    }
    match (self.phase) {
        Phase.DrawBounced => {
            self.phase = Phase.Drawing;
            queueDraw(self.attemptId);
        }
        Phase.TransferReady => {
            var ticket = self.active!.load();
            ticket.transferId = blockchain.logicalTime();
            self.active = ticket.toCell();
            // A funded retry can increase the transfer budget for an expensive item.
            val value = internalStep ? ITEM_BUDGET : ITEM_BUDGET + incoming - GAS_BUDGET;
            val transfer = createMessage({
                dest: self.parties.load().nft,
                value,
                bounce: BounceMode.Only256BitsOfBody,
                body: ItemTransfer {
                    queryId: ticket.transferId,
                    newOwner: ticket.buyer,
                    forwardAmount: 1,
                    responseDestination: contract.getAddress(),
                },
            });
            transfer.send(SEND_MODE_PAY_FEES_SEPARATELY | SEND_MODE_BOUNCE_ON_ACTION_FAIL);
            self.phase = Phase.AwaitReceipt;
        }
        Phase.PayReady => {
            self.pay(self.active!.load());
        }
        else => {
            throw Errors.WrongPhase;
        }
    }
}

fun SaleStorage.confirm(mutate self, id: uint64) {
    assert (
        self.phase == Phase.AwaitReceipt && id == self.active!.load().transferId
    ) throw Errors.WrongPhase;
    self.phase = Phase.PayReady;
    queueAdvance(self.attemptId);
}

fun onInternalMessage(in: InMessage) {
    var sale = loadSale();
    if (in.body.isEmpty()) {
        if (sale.phase != Phase.AwaitNft || in.senderAddress != sale.parties.load().seller) {
            refund(in.senderAddress, Errors.InvalidMessage as int);
        }
        return;
    }
    val msg = lazy SaleMessage.fromSlice(in.body);
    val parties = lazy sale.parties.load();
    match (msg) {
        OwnershipAssigned => {
            assert (
                in.senderAddress == parties.nft && msg.previousOwner == parties.seller
            ) throw Errors.Unauthorized;
            assert (sale.phase == Phase.AwaitNft) throw Errors.WrongPhase;
            validateTerms(sale.price, sale.discount);
            val fees = sale.fees.load();
            assert (fees.feeRate + fees.royaltyRate < 100000) throw Errors.BadTerms;
            sale.phase = Phase.Open;
        }
        Configure => {
            assert (in.senderAddress == parties.seller) throw Errors.Unauthorized;
            assert (
                sale.phase == Phase.Open || sale.phase == Phase.AwaitNft
            ) throw Errors.WrongPhase;
            validateTerms(msg.price, msg.discount);
            sale.price = msg.price;
            sale.discount = msg.discount;
            sale.termsVersion += 1;
        }
        Buy => {
            sale.purchase(in.senderAddress, msg.termsVersion, sale.price, false, in.valueCoins);
        }
        LuckyBuy => {
            if (msg.expectedId != sale.attemptId + 1) {
                refund(in.senderAddress, Errors.UnknownAttempt as int);
                return;
            }
            sale.purchase(in.senderAddress, msg.termsVersion, msg.stake, true, in.valueCoins);
        }
        Cancel => {
            assert (
                in.senderAddress == parties.seller || in.senderAddress == parties.marketplace
            ) throw Errors.Unauthorized;
            assert (sale.phase == Phase.Open) throw Errors.WrongPhase;
            assert (in.valueCoins >= GAS_BUDGET) throw Errors.Underfunded;
            sale.start(parties.seller, 0, in.valueCoins, Outcome.Cancel);
        }
        Draw => {
            assert (in.senderAddress == contract.getAddress()) throw Errors.Unauthorized;
            assert (
                sale.phase == Phase.Drawing && msg.attemptId == sale.attemptId
            ) throw Errors.WrongPhase;
            var ticket = sale.active!.load();
            val roll = drawBelow(sale.price);
            val won = roll < ticket.stake;
            ticket.outcome = won ? Outcome.Won : Outcome.Lost;
            sale
                .results
                .set(
                    sale.attemptId,
                    {
                        buyer: ticket.buyer,
                        stake: ticket.stake,
                        price: sale.price,
                        outcome: ticket.outcome,
                        roll,
                    },
                );
            sale.active = ticket.toCell();
            sale.phase = won ? Phase.TransferReady : Phase.PayReady;
            queueAdvance(sale.attemptId);
        }
        Advance => {
            assert (msg.attemptId == sale.attemptId) throw Errors.UnknownAttempt;
            sale.advance(in.senderAddress, in.valueCoins);
        }
        Excesses => {
            assert (in.senderAddress == parties.nft) throw Errors.Unauthorized;
            sale.confirm(msg.queryId);
        }
        else => {
            throw Errors.InvalidMessage;
        }
    }
    sale.save();
}

fun onBouncedMessage(in: InMessageBounced) {
    var body = in.bouncedBody;
    if (body.remainingBitsCount() < 128) {
        return;
    }
    body.skipBouncedPrefix();
    val op = body.loadUint(32);
    val id = body.loadUint(64);
    var sale = loadSale();
    if (
        op == 0x5fcc3d14 && sale.phase == Phase.AwaitReceipt &&
        in.senderAddress == sale.parties.load().nft &&
        id == sale.active!.load().transferId
    ) {
        sale.phase = Phase.TransferReady;
        sale.save();
    }
    if (
        op == 0x4c530005 && sale.phase == Phase.Drawing && id == sale.attemptId &&
        in.senderAddress == contract.getAddress()
    ) {
        sale.phase = Phase.DrawBounced;
        sale.save();
    }
}

get fun saleData(): SaleStorage {
    return loadSale();
}

get fun attemptResult(id: uint64): AttemptResult {
    return loadSale().results.mustGet(id, Errors.UnknownAttempt as int);
}
