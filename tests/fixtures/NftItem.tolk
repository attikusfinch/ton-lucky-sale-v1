import "@contracts/types"

// A TEP-62 item for local traces. An optional minimum transfer budget exercises
// the real TVM bounce path. Excesses can be disabled to test manual receipt.
struct ItemState {
    owner: address
    minBudget: coins
    sendReceipt: bool
    nonce: uint64
}

fun onInternalMessage(in: InMessage) {
    if (in.body.isEmpty()) {
        return;
    }
    val transfer = ItemTransfer.fromSlice(in.body);
    var item = ItemState.fromCell(contract.getData());
    assert (in.senderAddress == item.owner) throw 401;
    assert (in.valueCoins >= item.minBudget) throw 402;
    if (transfer.forwardAmount > 0) {
        createMessage({
            dest: transfer.newOwner,
            value: transfer.forwardAmount,
            bounce: BounceMode.NoBounce,
            body: OwnershipAssigned {
                queryId: transfer.queryId,
                previousOwner: item.owner,
                payload: beginCell().storeUint(0, 1).toSlice(),
            },
        }).send(SEND_MODE_PAY_FEES_SEPARATELY);
    }
    if (item.sendReceipt || transfer.newOwner == item.owner) {
        createMessage({
            dest: transfer.responseDestination,
            value: grams("0.01"),
            bounce: BounceMode.NoBounce,
            body: Excesses { queryId: transfer.queryId },
        }).send(SEND_MODE_REGULAR);
    }
    item.owner = transfer.newOwner;
    contract.setData(item.toCell());
}

get fun owner(): address {
    return ItemState.fromCell(contract.getData()).owner;
}
