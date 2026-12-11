# MultiSig Wallet — Solidity + Foundry

A production-quality multi-signature ETH wallet written in Solidity and built with
[Foundry](https://book.getfoundry.sh/). The wallet holds ETH and releases funds only when a
configurable number of owners approve a transaction.

---

## Table of contents

1. [Introduction](#introduction)
2. [What is a Multisignature Wallet?](#what-is-a-multisignature-wallet)
3. [How the contract works](#how-the-contract-works)
4. [Architecture](#architecture)
5. [Features](#features)
6. [Security considerations](#security-considerations)
7. [Prerequisites](#prerequisites)
8. [Installation](#installation)
9. [Build](#build)
10. [Tests](#tests)
11. [Deployment](#deployment)
12. [Environment variables](#environment-variables)
13. [Example transaction workflow](#example-transaction-workflow)
14. [Project structure](#project-structure)
15. [License](#license)

---

## Introduction

Shared crypto treasuries are a single point of failure: one private key controls all funds.
A multi-signature wallet removes that risk. Several owners share control, and a transfer happens
only after enough owners approve it.

This project implements that model in one self-contained contract, `src/MultiSigWallet.sol`:

- owners are set at deployment and cannot be changed afterwards;
- an approval threshold is set at deployment;
- any owner can submit a transaction, approve it, revoke the approval, and execute it once the
  threshold is reached;
- ETH leaves the wallet only through a successful, approved execution.

There is no frontend, no backend and no mock code. Contracts, tests and a deployment script only.

---

## What is a Multisignature Wallet?

A multisignature ("multisig") wallet is a smart contract that owns funds on behalf of a group.
The group is a fixed list of owner addresses. Each owner has equal rights. A transaction is a
recorded instruction such as "send 1 ETH to 0xabc…". It becomes payable only when the number of
owner approvals reaches the threshold.

Example: 3 owners with a threshold of 2. Alice submits a payment. Bob approves it. The approval
count is 2, so any owner can now execute the payment. If only Alice approved, execution reverts.

This design gives protection against:

- a lost or stolen owner key (one key cannot move funds alone);
- a single malicious owner (one owner cannot move funds alone);
- accidental transfers (a second owner must review each payment).

---

## How the contract works

The contract keeps four pieces of state that matter:

| State | Meaning |
| --- | --- |
| `_ownerList` / `_owners` | The fixed owner set and a lookup map |
| `requiredApprovals` | Number of approvals needed to execute |
| `_transactions` | Transaction id → `Transaction` struct |
| `_approvals` | Transaction id → owner → approval flag |

A `Transaction` stores `to`, `value`, `data`, `executed` and `approvalCount`.

### Lifecycle

```
submit ──► pending (0 approvals)
              │
              ├── approve ──► approval count + 1
              ├── revoke  ──► approval count − 1 (only for a real approval)
              │
              └── execute ──► allowed only when count ≥ threshold
                                 │
                                 ├── success: executed = true, ETH sent
                                 └── failure: whole call reverts, state unchanged
```

1. **Deposit.** Anyone can send plain ETH. The contract emits `Deposit`.
2. **Submit.** An owner calls `submitTransaction(to, value, data)`. The contract stores a new
   transaction with `executed = false` and `approvalCount = 0`.
3. **Approve.** Each owner may approve a transaction once. Duplicate approvals revert.
4. **Revoke.** An owner may remove an approval before execution. The count decreases.
5. **Execute.** Any owner may execute a transaction that has at least `requiredApprovals`
   approvals. The contract marks it executed, sends the ETH with a low-level `call`, and emits
   `TransactionExecuted`.

### Why the order matters

`executeTransaction` follows Checks-Effects-Interactions:

1. **Checks:** owner check, transaction exists, not executed, enough approvals.
2. **Effects:** set `executed = true` before any external code runs.
3. **Interactions:** call the recipient last.

The `nonReentrant` lock adds a second layer. If the recipient tries to call back into
`executeTransaction`, the call reverts with `ReentrancyDetected`.

A failed recipient call reverts the entire execution with `TransactionFailed(to, value, returnData)`.
Because the whole call reverts, the `executed` flag, the approvals and the ETH balance all stay
unchanged, so owners can retry later.

---

## Architecture

```
src/MultiSigWallet.sol          The wallet contract (single file, no dependencies)
test/MultiSigWalletTest.t.sol   Unit, revert and fuzz tests
test/MultiSigWalletInvariant.t.sol  Stateful invariant tests with a handler
script/Deploy.s.sol             Environment-driven deployment script
```

The contract has four sections:

1. **Storage and configuration** — owners, threshold, transactions, approvals, reentrancy lock.
2. **Owner surface** — `submitTransaction`, `approveTransaction`, `revokeApproval`,
   `executeTransaction`.
3. **Read surface** — `getOwners`, `isOwner`, `getTransactionCount`, `getTransaction`,
   `getApprovalCount`, `hasApproved`, `getRequiredApprovals`.
4. **Internal helpers** — `_getTransaction` loads a transaction or reverts.

The owner set and threshold do not change after deployment. This keeps the authorization model
simple and the state invariant testable: the threshold is always valid for the current owners.

---

## Features

- Multiple owners, each with equal rights.
- Configurable approval threshold (`1 <= threshold <= owner count`).
- ETH deposits through `receive()`, with a `Deposit` event.
- Transaction submission with `to`, `value` and optional calldata.
- Per-owner approvals with duplicate protection.
- Approval revocation before execution.
- Execution only after the threshold, only once.
- Full transaction status tracking (`executed`, `approvalCount`).
- Owner verification with `isOwner`.
- Zero address, duplicate owner and invalid threshold validation at deployment.
- Reentrancy guard and Checks-Effects-Interactions ordering.
- Safe ETH transfer handling: a failed call reverts, no ETH is lost.
- Custom errors instead of revert strings.
- Events for all state changes.
- 60+ Foundry tests: unit, revert, fuzz and invariant.
- Environment-driven deployment script that never holds a hardcoded key.

---

## Security considerations

| Risk | Mitigation |
| --- | --- |
| Unauthorized access | `onlyOwner` modifier on every state-changing function |
| Reentrancy | `nonReentrant` lock; state updated before the external call |
| Double execution | `executed` flag set before the call; second call reverts |
| Duplicate approval | Per-owner approval flag; `AlreadyApproved` |
| Threshold bypass | `InsufficientApprovals` check at execution time |
| Revoked approval ignored | Execution reads the live `approvalCount`, so a revocation blocks execution |
| Failed transfer loses ETH | Failed call reverts the full execution |
| Zero address owner / recipient | `ZeroAddress` and `InvalidRecipient` |
| Duplicate owner in the owner list | `DuplicateOwner` |
| Invalid threshold | `InvalidThreshold(threshold, ownerCount)` |
| Unsafe storage write | Fixed-size struct, no dynamic arrays in storage that are rewritten unsafely; no `delegatecall`, no `selfdestruct` |
| Silent state changes | Events on deposit, submit, approve, revoke, execute |

Additional notes:

- The contract has no owner-management functions. A wrong owner list requires a new wallet.
  This is deliberate: it removes a whole class of governance bugs.
- Execution requires the wallet to hold enough ETH. If it does not, the low-level call fails and
  `TransactionFailed` reverts, so the transaction stays pending.
- The contract accepts ETH only through `receive()`. A call with unknown calldata reverts, which
  prevents accidental interactions.
- `approvalCount` tracks the live approval flags. It is never decremented twice.

---

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (tested with `forge 1.10.1`)
- Git
- Solidity `0.8.24` (Foundry downloads this compiler automatically)

Install Foundry on Linux or macOS:

```bash
curl -L https://foundry.paradigm.xyz | bash
foundryup
```

Install Foundry on Windows with Git Bash:

```bash
curl -L https://foundry.paradigm.xyz | bash
export PATH="$PATH:$HOME/.foundry/bin"
foundryup
```

Check the install:

```bash
forge --version
```

---

## Installation

```bash
git clone <your-repository-url>
cd "MultiSign Wallet"
forge install foundry-rs/forge-std
```

`forge-std` is the only dependency. The contract itself imports nothing.

---

## Build

```bash
forge build
```

Check formatting:

```bash
forge fmt --check
```

Apply formatting:

```bash
forge fmt
```

---

## Tests

Run the full suite:

```bash
forge test -vvv
```

Run one test group:

```bash
forge test --match-contract MultiSigWalletTest -vvv
forge test --match-contract MultiSigWalletInvariantTest -vvv
```

Run one test by name:

```bash
forge test --match-test test_ReentrancyIsBlocked -vvvv
```

Show a gas report:

```bash
forge test --gas-report
```

Show coverage:

```bash
forge coverage
```

### What the tests cover

Unit and revert tests:

- deployment with valid owners and with a threshold equal to the owner count;
- empty owner list, zero address owner, duplicate owners, zero threshold, threshold too high;
- ETH deposits and the `Deposit` event;
- submission by owners, non-owner submission, zero address recipient;
- approval by owners, duplicate approval, non-owner approval, unknown transaction;
- revocation, revocation without approval, non-owner revocation;
- execution before the threshold, execution after the threshold, double execution;
- approval and revocation of an executed transaction;
- failed external call (state unchanged, ETH kept, retry possible);
- insufficient wallet balance at execution;
- reentrancy attempt from a malicious owner contract;
- view functions and transaction status tracking;
- every event, with `vm.expectEmit`.

Fuzz tests:

- deposits of any amount;
- threshold in and out of range;
- every combination of owner approvals, checked against the approval count;
- revocation restores the count;
- many submissions keep sequential ids;
- execution transfers exactly the requested value.

Invariant tests (handler drives submit / approve / revoke / execute / deposit):

- every approval count stays within the owner count;
- the approval counter always matches the approval flags;
- the threshold always stays valid;
- the owner set never changes;
- the wallet never holds more ETH than it received.

---

## Deployment

The script reads its configuration from the environment. It validates the configuration before
deploying and prints the address.

### 1. Configure

```bash
cp .env.example .env
```

Edit `.env`:

```dotenv
OWNERS=0x1111111111111111111111111111111111111111,0x2222222222222222222222222222222222222222,0x3333333333333333333333333333333333333333
THRESHOLD=2
PRIVATE_KEY=
SEPOLIA_RPC_URL=https://ethereum-sepolia-rpc.publicnode.com
```

Load the file into the shell (Git Bash):

```bash
set -a && source .env && set +a
```

Never commit `.env`. It is in `.gitignore`.

### 2. Simulate first (no funds spent)

```bash
forge script script/Deploy.s.sol:Deploy --rpc-url "$SEPOLIA_RPC_URL" -vvvv
```

### 3. Broadcast to a testnet

```bash
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast \
  -vvvv
```

The contract address is printed in the console output and saved under
`broadcast/Deploy.s.sol/<chain-id>/run-latest.json`.

### 4. Local node option

```bash
anvil
```

In a second terminal:

```bash
export OWNERS=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266,0x70997970C51812dc3A010C7d01b50e0d17dc79C8,0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
export THRESHOLD=2
forge script script/Deploy.s.sol:Deploy \
  --rpc-url http://127.0.0.1:8545 \
  --broadcast \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
```

The last command uses the well-known public Anvil test key. It controls no real funds. Never use
it on a live network.

### Environment variables used by the script

| Variable | Required | Meaning |
| --- | --- | --- |
| `OWNERS` | yes | Comma-separated owner addresses. Lowercase or checksummed. |
| `THRESHOLD` | yes | Approvals required to execute. Must be between 1 and the owner count. |
| `PRIVATE_KEY` | no | Deployer key. When empty, use the `--private-key` or `--account` flag. |
| `SEPOLIA_RPC_URL` | no | RPC endpoint for the broadcast. |

The script writes no key to disk and prints no key.

---

## Example transaction workflow

Setup: 3 owners (Alice, Bob, Carol), threshold 2, wallet holds 10 ETH.

```bash
export WALLET=0xYourDeployedWallet
export RPC=http://127.0.0.1:8545
```

**1. Alice submits a 1 ETH payment to Bob.**

```bash
cast send "$WALLET" "submitTransaction(address,uint256,bytes)" \
  "$BOB" 1000000000000000000 0x \
  --rpc-url "$RPC" --private-key "$ALICE_KEY"
```

The transaction id is `0` because it is the first transaction. Read it back:

```bash
cast call "$WALLET" "getTransactionCount()(uint256)" --rpc-url "$RPC"
cast call "$WALLET" "getTransaction(uint256)(address,uint256,bytes,bool,uint256)" 0 --rpc-url "$RPC"
```

**2. Bob approves.**

```bash
cast send "$WALLET" "approveTransaction(uint256)" 0 \
  --rpc-url "$RPC" --private-key "$BOB_KEY"
```

```bash
cast call "$WALLET" "getApprovalCount(uint256)(uint256)" 0 --rpc-url "$RPC"
# 1
```

**3. Execution now reverts, because only one owner approved.**

```bash
cast send "$WALLET" "executeTransaction(uint256)" 0 \
  --rpc-url "$RPC" --private-key "$BOB_KEY"
# reverts with InsufficientApprovals(0, 1, 2)
```

**4. Carol approves, then executes.**

```bash
cast send "$WALLET" "approveTransaction(uint256)" 0 \
  --rpc-url "$RPC" --private-key "$CAROL_KEY"

cast send "$WALLET" "executeTransaction(uint256)" 0 \
  --rpc-url "$RPC" --private-key "$CAROL_KEY"
```

Bob receives 1 ETH. The transaction is now executed, and a second execution reverts with
`TransactionAlreadyExecuted(0)`.

**5. Revocation variant.** After step 2, Alice can revoke:

```bash
cast send "$WALLET" "revokeApproval(uint256)" 0 \
  --rpc-url "$RPC" --private-key "$ALICE_KEY"
```

The approval count drops back to 0, and execution is blocked again.

**6. Deposit.** Any address can fund the wallet:

```bash
cast send "$WALLET" --value 1ether --rpc-url "$RPC" --private-key "$ALICE_KEY"
```

---

## Project structure

```text
.
├── src/
│   └── MultiSigWallet.sol
├── test/
│   ├── MultiSigWalletTest.t.sol
│   └── MultiSigWalletInvariant.t.sol
├── script/
│   └── Deploy.s.sol
├── lib/
│   └── forge-std/
├── foundry.toml
├── .env.example
├── .gitattributes
├── .gitignore
├── LICENSE
└── README.md
```

---

## License

MIT. See [LICENSE](LICENSE).
