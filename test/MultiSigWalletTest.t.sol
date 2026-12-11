// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test, console2 } from "forge-std/Test.sol";
import { MultiSigWallet } from "../src/MultiSigWallet.sol";

/// @notice Target that accepts a call with calldata.
contract Counter {
    uint256 public value;

    function setValue(uint256 newValue) external payable {
        value = newValue;
    }
}

/// @notice Target that always rejects ETH.
contract FailingReceiver {
    receive() external payable {
        revert("transfer rejected");
    }
}

/// @notice Owner contract that tries to reenter execution from its receive hook.
contract ReentrantAttacker {
    MultiSigWallet public wallet;

    uint256 public lastTxId;
    uint256 public receiveCount;
    bool public reentryBlocked;

    function setup(MultiSigWallet newWallet) external {
        wallet = newWallet;
    }

    function submit(address to, uint256 value, bytes calldata data)
        external
        returns (uint256 txId)
    {
        txId = wallet.submitTransaction(to, value, data);
        lastTxId = txId;
    }

    function approve(uint256 txId) external {
        wallet.approveTransaction(txId);
    }

    function execute(uint256 txId) external {
        wallet.executeTransaction(txId);
    }

    receive() external payable {
        ++receiveCount;
        if (receiveCount == 1) {
            try wallet.executeTransaction(lastTxId) { }
            catch {
                reentryBlocked = true;
            }
        }
    }
}

contract MultiSigWalletTest is Test {
    MultiSigWallet internal wallet;

    address internal alice;
    address internal bob;
    address internal carol;
    address internal stranger;

    uint256 internal constant FUNDING = 10 ether;

    event Deposit(address indexed sender, uint256 amount, uint256 balance);
    event TransactionSubmitted(
        uint256 indexed txId, address indexed owner, address indexed to, uint256 value, bytes data
    );
    event TransactionApproved(uint256 indexed txId, address indexed owner, uint256 approvalCount);
    event TransactionRevoked(uint256 indexed txId, address indexed owner, uint256 approvalCount);
    event TransactionExecuted(
        uint256 indexed txId, address indexed owner, address indexed to, uint256 value
    );

    function setUp() public {
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        carol = makeAddr("carol");
        stranger = makeAddr("stranger");

        wallet = _deployWallet(_defaultOwners(), 2);
        vm.deal(address(this), FUNDING);
        (bool ok,) = address(wallet).call{ value: FUNDING }("");
        require(ok, "funding failed");
    }

    /*//////////////////////////////////////////////////////////////
                              HELPERS
    //////////////////////////////////////////////////////////////*/

    function _defaultOwners() internal view returns (address[] memory owners) {
        owners = new address[](3);
        owners[0] = alice;
        owners[1] = bob;
        owners[2] = carol;
    }

    function _deployWallet(address[] memory owners, uint256 threshold)
        internal
        returns (MultiSigWallet newWallet)
    {
        newWallet = new MultiSigWallet(owners, threshold);
    }

    function _submitOneEther() internal returns (uint256 txId) {
        vm.prank(alice);
        txId = wallet.submitTransaction(bob, 1 ether, "");
    }

    function _approveWithThreshold(uint256 txId) internal {
        vm.prank(alice);
        wallet.approveTransaction(txId);
        vm.prank(bob);
        wallet.approveTransaction(txId);
    }

    /*//////////////////////////////////////////////////////////////
                             CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    function test_ConstructorSetsOwnersAndThreshold() public view {
        address[] memory owners = wallet.getOwners();

        assertEq(owners.length, 3);
        assertEq(owners[0], alice);
        assertEq(owners[1], bob);
        assertEq(owners[2], carol);
        assertEq(wallet.getRequiredApprovals(), 2);
        assertEq(wallet.requiredApprovals(), 2);
        assertEq(wallet.getTransactionCount(), 0);
        assertTrue(wallet.isOwner(alice));
        assertTrue(wallet.isOwner(bob));
        assertTrue(wallet.isOwner(carol));
        assertFalse(wallet.isOwner(stranger));
    }

    function test_ConstructorAcceptsThresholdEqualToOwnerCount() public {
        MultiSigWallet strictWallet = _deployWallet(_defaultOwners(), 3);
        assertEq(strictWallet.getRequiredApprovals(), 3);
    }

    function test_RevertWhen_OwnerListIsEmpty() public {
        address[] memory owners = new address[](0);

        vm.expectRevert(MultiSigWallet.NotEnoughOwners.selector);
        _deployWallet(owners, 1);
    }

    function test_RevertWhen_OwnerIsZeroAddress() public {
        address[] memory owners = new address[](2);
        owners[0] = alice;
        owners[1] = address(0);

        vm.expectRevert(MultiSigWallet.ZeroAddress.selector);
        _deployWallet(owners, 1);
    }

    function test_RevertWhen_DuplicateOwnersAreProvided() public {
        address[] memory owners = new address[](3);
        owners[0] = alice;
        owners[1] = bob;
        owners[2] = alice;

        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.DuplicateOwner.selector, alice));
        _deployWallet(owners, 2);
    }

    function test_RevertWhen_ThresholdIsZero() public {
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InvalidThreshold.selector, 0, uint256(3))
        );
        _deployWallet(_defaultOwners(), 0);
    }

    function test_RevertWhen_ThresholdExceedsOwnerCount() public {
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InvalidThreshold.selector, 4, uint256(3))
        );
        _deployWallet(_defaultOwners(), 4);
    }

    /*//////////////////////////////////////////////////////////////
                              DEPOSITS
    //////////////////////////////////////////////////////////////*/

    function test_DepositIncreasesBalance() public {
        assertEq(address(wallet).balance, FUNDING);

        vm.deal(alice, 5 ether);
        vm.prank(alice);
        (bool ok,) = address(wallet).call{ value: 5 ether }("");
        assertTrue(ok);

        assertEq(address(wallet).balance, FUNDING + 5 ether);
    }

    function test_DepositEmitsEvent() public {
        vm.deal(alice, 3 ether);

        vm.expectEmit(true, false, false, true, address(wallet));
        emit Deposit(alice, 3 ether, FUNDING + 3 ether);

        vm.prank(alice);
        (bool ok,) = address(wallet).call{ value: 3 ether }("");
        assertTrue(ok);
    }

    function test_RevertWhen_DepositCarriesCalldata() public {
        vm.deal(alice, 1 ether);

        // There is no fallback function, so a call with unknown calldata reverts.
        vm.prank(alice);
        (bool ok,) = address(wallet).call{ value: 1 ether }(abi.encodeWithSignature("unknown()"));
        assertFalse(ok);
        assertEq(address(wallet).balance, FUNDING);
    }

    /*//////////////////////////////////////////////////////////////
                          TRANSACTION SUBMISSION
    //////////////////////////////////////////////////////////////*/

    function test_SubmitTransactionStoresData() public {
        uint256 txId = _submitOneEther();

        assertEq(txId, 0);
        assertEq(wallet.getTransactionCount(), 1);

        MultiSigWallet.Transaction memory txn = wallet.getTransaction(txId);
        assertEq(txn.to, bob);
        assertEq(txn.value, 1 ether);
        assertEq(txn.data, bytes(""));
        assertFalse(txn.executed);
        assertEq(txn.approvalCount, 0);
        assertEq(wallet.getApprovalCount(txId), 0);
    }

    function test_SubmitTransactionWithCalldata() public {
        Counter counter = new Counter();
        bytes memory data = abi.encodeCall(Counter.setValue, (42));

        vm.prank(alice);
        uint256 txId = wallet.submitTransaction(address(counter), 0, data);

        MultiSigWallet.Transaction memory txn = wallet.getTransaction(txId);
        assertEq(txn.data, data);
        assertEq(txn.to, address(counter));
    }

    function test_SubmitIncrementsTransactionCount() public {
        for (uint256 i; i < 3; ++i) {
            uint256 txId = _submitOneEther();
            assertEq(txId, i);
        }

        assertEq(wallet.getTransactionCount(), 3);
    }

    function test_SubmitEmitsEvent() public {
        vm.expectEmit(true, true, true, true, address(wallet));
        emit TransactionSubmitted(0, alice, bob, 1 ether, "");

        _submitOneEther();
    }

    function test_RevertWhen_NonOwnerSubmits() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.NotOwner.selector, address(stranger)));
        wallet.submitTransaction(bob, 1 ether, "");
    }

    function test_RevertWhen_RecipientIsZeroAddress() public {
        vm.prank(alice);
        vm.expectRevert(MultiSigWallet.InvalidRecipient.selector);
        wallet.submitTransaction(address(0), 1 ether, "");
    }

    /*//////////////////////////////////////////////////////////////
                              APPROVALS
    //////////////////////////////////////////////////////////////*/

    function test_OwnerCanApprove() public {
        uint256 txId = _submitOneEther();

        vm.prank(bob);
        wallet.approveTransaction(txId);

        assertEq(wallet.getApprovalCount(txId), 1);
        assertTrue(wallet.hasApproved(txId, bob));
        assertFalse(wallet.hasApproved(txId, alice));
    }

    function test_ApprovalEmitsEvent() public {
        uint256 txId = _submitOneEther();

        vm.expectEmit(true, true, false, true, address(wallet));
        emit TransactionApproved(txId, bob, 1);

        vm.prank(bob);
        wallet.approveTransaction(txId);
    }

    function test_RevertWhen_OwnerApprovesTwice() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        wallet.approveTransaction(txId);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.AlreadyApproved.selector, txId, alice)
        );
        wallet.approveTransaction(txId);

        assertEq(wallet.getApprovalCount(txId), 1);
    }

    function test_RevertWhen_NonOwnerApproves() public {
        uint256 txId = _submitOneEther();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.NotOwner.selector, address(stranger)));
        wallet.approveTransaction(txId);
    }

    function test_RevertWhen_ApprovingUnknownTransaction() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionDoesNotExist.selector, uint256(7))
        );
        wallet.approveTransaction(7);
    }

    function test_RevokeApprovalDecrementsCount() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        wallet.approveTransaction(txId);
        vm.prank(bob);
        wallet.approveTransaction(txId);
        assertEq(wallet.getApprovalCount(txId), 2);

        vm.prank(alice);
        wallet.revokeApproval(txId);

        assertEq(wallet.getApprovalCount(txId), 1);
        assertFalse(wallet.hasApproved(txId, alice));
        assertTrue(wallet.hasApproved(txId, bob));
    }

    function test_RevokeEmitsEvent() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        wallet.approveTransaction(txId);

        vm.expectEmit(true, true, false, true, address(wallet));
        emit TransactionRevoked(txId, alice, 0);

        vm.prank(alice);
        wallet.revokeApproval(txId);
    }

    function test_RevertWhen_RevokingWithoutApproval() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.NotApproved.selector, txId, alice));
        wallet.revokeApproval(txId);
    }

    function test_RevertWhen_NonOwnerRevokes() public {
        uint256 txId = _submitOneEther();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.NotOwner.selector, address(stranger)));
        wallet.revokeApproval(txId);
    }

    /*//////////////////////////////////////////////////////////////
                              EXECUTION
    //////////////////////////////////////////////////////////////*/

    function test_ExecuteAfterThresholdTransfersFunds() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        uint256 balanceBefore = bob.balance;

        vm.prank(carol);
        wallet.executeTransaction(txId);

        assertEq(bob.balance, balanceBefore + 1 ether);
        assertEq(address(wallet).balance, FUNDING - 1 ether);
        assertTrue(wallet.getTransaction(txId).executed);
    }

    function test_ExecuteEmitsEvent() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.expectEmit(true, true, true, true, address(wallet));
        emit TransactionExecuted(txId, carol, bob, 1 ether);

        vm.prank(carol);
        wallet.executeTransaction(txId);
    }

    function test_ExecuteWithCalldata() public {
        Counter counter = new Counter();
        bytes memory data = abi.encodeCall(Counter.setValue, (1234));

        vm.prank(alice);
        uint256 txId = wallet.submitTransaction(address(counter), 0, data);
        _approveWithThreshold(txId);

        vm.prank(alice);
        wallet.executeTransaction(txId);

        assertEq(counter.value(), 1234);
        assertTrue(wallet.getTransaction(txId).executed);
    }

    function test_RevertWhen_ExecutingBeforeThreshold() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        wallet.approveTransaction(txId);

        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InsufficientApprovals.selector, txId, 1, 2)
        );
        wallet.executeTransaction(txId);

        assertEq(address(wallet).balance, FUNDING);
        assertFalse(wallet.getTransaction(txId).executed);
    }

    function test_RevertWhen_ExecutingWithNoApprovals() public {
        uint256 txId = _submitOneEther();

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InsufficientApprovals.selector, txId, 0, 2)
        );
        wallet.executeTransaction(txId);
    }

    function test_RevertWhen_ExecutingTwice() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.prank(alice);
        wallet.executeTransaction(txId);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionAlreadyExecuted.selector, txId)
        );
        wallet.executeTransaction(txId);

        assertEq(address(wallet).balance, FUNDING - 1 ether);
    }

    function test_RevertWhen_ApprovingExecutedTransaction() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.prank(alice);
        wallet.executeTransaction(txId);

        vm.prank(carol);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionAlreadyExecuted.selector, txId)
        );
        wallet.approveTransaction(txId);
    }

    function test_RevertWhen_RevokingExecutedTransaction() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.prank(alice);
        wallet.executeTransaction(txId);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionAlreadyExecuted.selector, txId)
        );
        wallet.revokeApproval(txId);
    }

    function test_RevokeCanDropApprovalsBelowThreshold() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.prank(bob);
        wallet.revokeApproval(txId);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InsufficientApprovals.selector, txId, 1, 2)
        );
        wallet.executeTransaction(txId);
    }

    function test_RevertWhen_NonOwnerExecutes() public {
        uint256 txId = _submitOneEther();
        _approveWithThreshold(txId);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(MultiSigWallet.NotOwner.selector, address(stranger)));
        wallet.executeTransaction(txId);
    }

    function test_RevertWhen_ExecutingUnknownTransaction() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionDoesNotExist.selector, uint256(3))
        );
        wallet.executeTransaction(3);
    }

    function test_FailedExternalCallRevertsAndKeepsState() public {
        FailingReceiver target = new FailingReceiver();

        vm.prank(alice);
        uint256 txId = wallet.submitTransaction(address(target), 1 ether, "");
        _approveWithThreshold(txId);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                MultiSigWallet.TransactionFailed.selector,
                address(target),
                1 ether,
                abi.encodeWithSignature("Error(string)", "transfer rejected")
            )
        );
        wallet.executeTransaction(txId);

        // State must be unchanged so the owners can retry later.
        MultiSigWallet.Transaction memory txn = wallet.getTransaction(txId);
        assertFalse(txn.executed);
        assertEq(txn.approvalCount, 2);
        assertTrue(wallet.hasApproved(txId, alice));
        assertEq(address(wallet).balance, FUNDING);
        assertEq(address(target).balance, 0);
    }

    function test_ExecutionFailsWithInsufficientBalance() public {
        // Submit more than the wallet holds.
        vm.prank(alice);
        uint256 txId = wallet.submitTransaction(bob, FUNDING + 1 ether, "");
        _approveWithThreshold(txId);

        vm.expectRevert(
            abi.encodeWithSelector(
                MultiSigWallet.TransactionFailed.selector, bob, FUNDING + 1 ether, bytes("")
            )
        );
        vm.prank(alice);
        wallet.executeTransaction(txId);

        assertFalse(wallet.getTransaction(txId).executed);
        assertEq(address(wallet).balance, FUNDING);
    }

    function test_TransactionStatusTracking() public {
        uint256 txId = _submitOneEther();

        MultiSigWallet.Transaction memory txn = wallet.getTransaction(txId);
        assertFalse(txn.executed);

        _approveWithThreshold(txId);
        txn = wallet.getTransaction(txId);
        assertFalse(txn.executed);
        assertEq(txn.approvalCount, 2);

        vm.prank(alice);
        wallet.executeTransaction(txId);
        txn = wallet.getTransaction(txId);
        assertTrue(txn.executed);
        assertEq(txn.approvalCount, 2);
    }

    /*//////////////////////////////////////////////////////////////
                            REENTRANCY
    //////////////////////////////////////////////////////////////*/

    function test_ReentrancyIsBlocked() public {
        ReentrantAttacker attacker = new ReentrantAttacker();

        address[] memory owners = new address[](2);
        owners[0] = address(attacker);
        owners[1] = bob;
        MultiSigWallet guardedWallet = new MultiSigWallet(owners, 2);
        attacker.setup(guardedWallet);

        vm.deal(address(this), 5 ether);
        (bool funded,) = address(guardedWallet).call{ value: 5 ether }("");
        assertTrue(funded);

        uint256 txId = attacker.submit(address(attacker), 1 ether, "");
        attacker.approve(txId);
        vm.prank(bob);
        guardedWallet.approveTransaction(txId);

        attacker.execute(txId);

        assertTrue(attacker.reentryBlocked(), "reentrant call was not blocked");
        assertEq(attacker.receiveCount(), 1);
        assertEq(address(attacker).balance, 1 ether);
        assertEq(address(guardedWallet).balance, 4 ether);
        assertTrue(guardedWallet.getTransaction(txId).executed);
    }

    /*//////////////////////////////////////////////////////////////
                              VIEWS
    //////////////////////////////////////////////////////////////*/

    function test_HasApprovedRevertsForUnknownTransaction() public {
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionDoesNotExist.selector, uint256(0))
        );
        wallet.hasApproved(0, alice);
    }

    function test_GetTransactionRevertsForUnknownTransaction() public {
        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.TransactionDoesNotExist.selector, uint256(0))
        );
        wallet.getTransaction(0);
    }

    /*//////////////////////////////////////////////////////////////
                              FUZZ TESTS
    //////////////////////////////////////////////////////////////*/

    function testFuzz_Deposit(uint96 amount) public {
        vm.assume(amount > 0);

        vm.deal(alice, amount);
        vm.prank(alice);
        (bool ok,) = address(wallet).call{ value: amount }("");
        assertTrue(ok);

        assertEq(address(wallet).balance, FUNDING + amount);
    }

    function testFuzz_ThresholdWithinRange(uint256 threshold) public {
        threshold = bound(threshold, 1, 3);

        MultiSigWallet fuzzWallet = _deployWallet(_defaultOwners(), threshold);
        assertEq(fuzzWallet.getRequiredApprovals(), threshold);
    }

    function testFuzz_ThresholdOutOfRangeReverts(uint256 threshold) public {
        vm.assume(threshold == 0 || threshold > 3);

        vm.expectRevert(
            abi.encodeWithSelector(MultiSigWallet.InvalidThreshold.selector, threshold, uint256(3))
        );
        _deployWallet(_defaultOwners(), threshold);
    }

    function testFuzz_ApprovalCountTracksApprovals(uint8 ownerMask) public {
        vm.assume(ownerMask > 0 && ownerMask < 8);

        uint256 txId = _submitOneEther();
        uint256 expected;

        if (ownerMask & 1 != 0) {
            vm.prank(alice);
            wallet.approveTransaction(txId);
            ++expected;
        }
        if (ownerMask & 2 != 0) {
            vm.prank(bob);
            wallet.approveTransaction(txId);
            ++expected;
        }
        if (ownerMask & 4 != 0) {
            vm.prank(carol);
            wallet.approveTransaction(txId);
            ++expected;
        }

        assertEq(wallet.getApprovalCount(txId), expected);
    }

    function testFuzz_RevokeRestoresApprovalCount(uint8 ownerMask) public {
        vm.assume(ownerMask > 0 && ownerMask < 8);

        uint256 txId = _submitOneEther();

        if (ownerMask & 1 != 0) {
            vm.prank(alice);
            wallet.approveTransaction(txId);
        }
        if (ownerMask & 2 != 0) {
            vm.prank(bob);
            wallet.approveTransaction(txId);
        }
        if (ownerMask & 4 != 0) {
            vm.prank(carol);
            wallet.approveTransaction(txId);
        }

        uint256 before = wallet.getApprovalCount(txId);
        bool aliceApproved = wallet.hasApproved(txId, alice);

        if (aliceApproved) {
            vm.prank(alice);
            wallet.revokeApproval(txId);
            assertEq(wallet.getApprovalCount(txId), before - 1);
        } else {
            vm.expectRevert(
                abi.encodeWithSelector(MultiSigWallet.NotApproved.selector, txId, alice)
            );
            vm.prank(alice);
            wallet.revokeApproval(txId);
        }
    }

    function testFuzz_SubmitManyTransactions(uint8 count) public {
        count = uint8(bound(count, 1, 32));

        for (uint256 i; i < count; ++i) {
            uint256 txId = _submitOneEther();
            assertEq(txId, i);
        }

        assertEq(wallet.getTransactionCount(), count);
    }

    function testFuzz_ExecutionTransfersExactValue(uint96 value) public {
        value = uint96(bound(value, 0, FUNDING));

        vm.prank(alice);
        uint256 txId = wallet.submitTransaction(bob, value, "");
        _approveWithThreshold(txId);

        uint256 bobBefore = bob.balance;

        vm.prank(alice);
        wallet.executeTransaction(txId);

        assertEq(bob.balance, bobBefore + value);
        assertEq(address(wallet).balance, FUNDING - value);
    }
}
