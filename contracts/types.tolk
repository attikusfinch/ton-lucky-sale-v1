enum Errors {
    Unauthorized = 100
    WrongPhase
    StaleTerms
    BadTerms
    BadStake
    Underfunded
    UnknownAttempt
    InvalidMessage = 65535
}

enum Phase: uint4 {
    AwaitNft
    Open
    Drawing
    DrawBounced
    TransferReady
    AwaitReceipt
    PayReady
    Sold
    Cancelled
}

enum Outcome: uint3 {
    Pending
    Lost
    Won
    FixedPrice
    Cancel
}

struct Parties {
    seller: address
    nft: address
    marketplace: address
}

struct Fees {
    recipient: address
    royaltyRecipient: address
    feeRate: uint17
    royaltyRate: uint17
}

struct Ticket {
    buyer: address
    stake: coins
    reserve: coins
    transferId: uint64 = 0
    outcome: Outcome
}

struct AttemptResult {
    buyer: address
    stake: coins
    price: coins
    outcome: Outcome
    roll: coins? = null
}

struct SaleStorage {
    listingId: uint64
    parties: Cell<Parties>
    fees: Cell<Fees>
    price: coins
    discount: uint14 = 0
    termsVersion: uint64 = 1
    attemptId: uint64 = 0
    phase: Phase = Phase.AwaitNft
    active: Cell<Ticket>? = null
    results: map<uint64, AttemptResult> = []
}

fun minimumStake(price: coins, discount: int): coins {
    return mulDivCeil(price, 10000 - discount, 10000);
}

const GAS_BUDGET = grams("0.20")
const ITEM_BUDGET = grams("0.08")
const STEP_GAS = grams("0.02")
const HISTORY_RENT = grams("0.002")

struct (0x05138d91) OwnershipAssigned {
    queryId: uint64
    previousOwner: address
    payload: RemainingBitsAndRefs
}

struct (0x5fcc3d14) ItemTransfer {
    queryId: uint64
    newOwner: address
    responseDestination: address
    customPayload: cell? = null
    forwardAmount: coins = 0
    forwardPayloadInRef: bool = false
}

struct (0xd53276db) Excesses {
    queryId: uint64
}

struct (0x4c530001) Configure {
    price: coins
    discount: uint14
}

struct (0x4c530002) Buy {
    termsVersion: uint64
}

struct (0x4c530003) LuckyBuy {
    termsVersion: uint64
    expectedId: uint64
    stake: coins
}

struct (0x4c530004) Cancel {}

struct (0x4c530005) Draw {
    attemptId: uint64
}

struct (0x4c530006) Advance {
    attemptId: uint64
}

struct (0x4c530008) Rejected {
    reason: uint16
}

type SaleMessage =
    | OwnershipAssigned
    | Excesses
    | Configure
    | Buy
    | LuckyBuy
    | Cancel
    | Draw
    | Advance
