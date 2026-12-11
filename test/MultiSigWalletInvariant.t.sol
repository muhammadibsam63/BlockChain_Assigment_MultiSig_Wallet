// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";
import { MultiSigWallet } from "../src/MultiSigWallet.sol";

/// @notice Drives the wallet through random, valid owner actions.
contract MultiSigWalletHandler is Test {
    MultiSigWallet public immutable WALLET;
    address[] public actors;

    /// @notice Total ETH this handler pushed into the wallet.
    uint256 public deposited;

    constructor(MultiSigWallet wallet) {
        WALLET = wallet;
        actors = wallet.getOwners();
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 0, 5 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(WALLET).call{ value: amount }("");
        require(ok, "deposit failed");
        deposited += amount;
    }

    function submit(uint256 actorSeed, uint256 recipientSeed, uint256 value) external {
        address actor = actors[actorSeed % actors.length];
        address recipient = actors[recipientSeed % actors.length];
        value = bound(value, 0, address(WALLET).balance);

        vm.prank(actor);
        try WALLET.submitTransaction(recipient, value, "") { } catch { }
    }

    function approve(uint256 actorSeed, uint256 txSeed) external {
        uint256 count = WALLET.getTransactionCount();
        if (count == 0) return;

        address actor = actors[actorSeed % actors.length];
        uint256 txId = txSeed % count;

        vm.prank(actor);
        try WALLET.approveTransaction(txId) { } catch { }
    }

    function revoke(uint256 actorSeed, uint256 txSeed) external {
        uint256 count = WALLET.getTransactionCount();
        if (count == 0) return;

        address actor = actors[actorSeed % actors.length];
        uint256 txId = txSeed % count;

        vm.prank(actor);
        try WALLET.revokeApproval(txId) { } catch { }
    }

    function execute(uint256 actorSeed, uint256 txSeed) external {
        uint256 count = WALLET.getTransactionCount();
        if (count == 0) return;

        address actor = actors[actorSeed % actors.length];
        uint256 txId = txSeed % count;

        vm.prank(actor);
        try WALLET.executeTransaction(txId) { } catch { }
    }
}

contract MultiSigWalletInvariantTest is Test {
    MultiSigWallet internal wallet;
    MultiSigWalletHandler internal handler;

    address internal alice;
    address internal bob;
    address internal carol;

    function setUp() public {
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        carol = makeAddr("carol");

        address[] memory owners = new address[](3);
        owners[0] = alice;
        owners[1] = bob;
        owners[2] = carol;

        wallet = new MultiSigWallet(owners, 2);
        handler = new MultiSigWalletHandler(wallet);

        targetContract(address(handler));

        vm.deal(address(this), 100 ether);
        (bool funded,) = address(wallet).call{ value: 50 ether }("");
        require(funded, "funding failed");
    }

    /// @notice The approval count of a transaction never exceeds the owner count.
    function invariant_ApprovalCountWithinOwnerBounds() public view {
        uint256 ownerCount = wallet.getOwners().length;
        uint256 count = wallet.getTransactionCount();

        for (uint256 i; i < count; ++i) {
            assertLe(wallet.getApprovalCount(i), ownerCount);
        }
    }

    /// @notice The stored approval counter always matches the approval flags.
    function invariant_ApprovalCountMatchesFlags() public view {
        address[] memory owners = wallet.getOwners();
        uint256 count = wallet.getTransactionCount();

        for (uint256 i; i < count; ++i) {
            uint256 flags;
            for (uint256 j; j < owners.length; ++j) {
                if (wallet.hasApproved(i, owners[j])) ++flags;
            }
            assertEq(wallet.getApprovalCount(i), flags);
        }
    }

    /// @notice The threshold stays inside the valid range for the whole run.
    function invariant_ThresholdStaysValid() public view {
        uint256 ownerCount = wallet.getOwners().length;
        assertGt(wallet.getRequiredApprovals(), 0);
        assertLe(wallet.getRequiredApprovals(), ownerCount);
    }

    /// @notice The owner set does not change during the lifetime of the wallet.
    function invariant_OwnerSetUnchanged() public view {
        address[] memory owners = wallet.getOwners();
        assertEq(owners.length, 3);
        assertEq(owners[0], alice);
        assertEq(owners[1], bob);
        assertEq(owners[2], carol);
        assertTrue(wallet.isOwner(alice));
        assertTrue(wallet.isOwner(bob));
        assertTrue(wallet.isOwner(carol));
    }

    /// @notice The wallet never holds more ETH than it received.
    function invariant_WalletCannotMintValue() public view {
        assertLe(address(wallet).balance, 50 ether + handler.deposited());
    }
}
